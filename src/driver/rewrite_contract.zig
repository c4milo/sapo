//! The dispatch of a function under a contract (decision 56). In the proof of a contract, the call
//! from `check` runs the body of the function, and each other call takes the contract's stub. The
//! rewrite gives each such function `f` a dispatcher, `sapo_dispatch_f`, under
//! `#ifdef SAPO_CONTRACT_f`. A macro sends each call of `f` to it:
//!
//! ```c
//! static uint32_t sapo_dispatch_f(uint32_t const a0);
//! #define f(...) sapo_dispatch_f(__VA_ARGS__)
//! ```
//!
//! The macro starts before the first function of the C, and stops for the first line of `f`'s
//! definition. The dispatcher runs the body on the first call, and calls the macro's value, the
//! contract's stub for inner calls, while the body runs. The proof of the contract gives
//! `-DSAPO_CONTRACT_f=<stub>`, and each other proof leaves the C as it was.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");
const manifest = @import("manifest.zig");
const stubs = @import("stubs.zig");
const contract_check = @import("contract_check.zig");

/// The prefix of the macro that names the stub of inner calls: `SAPO_CONTRACT_<function>`.
pub const macro_prefix = "SAPO_CONTRACT_";
/// The prefix of the dispatcher of a function under a contract.
pub const dispatch_prefix = "sapo_dispatch_";
/// The prefix of the static flag that is true while the body of the function runs.
pub const entered_prefix = "sapo_entered_";
/// The prefix of the exported pointer to the stub of inner calls: `sapo_contract_inner_<proof>`.
pub const inner_prefix = "sapo_contract_inner_";
/// The local that keeps the result of the body until the dispatcher clears the flag.
const result_local = "sapo_result";

/// A function under the contract of a proof: its C name and the first line of its definition.
pub const Contracted = struct {
    name: []const u8,
    definition: []const u8,
};

/// The functions under the contracts of `proofs`, each once. A proof whose C holds no pointer to
/// its function, or no definition of it, adds none: the check of its contract refuses it later.
pub fn resolve(arena: Allocator, text: []const u8, proofs: []const manifest.Proof) Allocator.Error![]const Contracted {
    var contracted: std.ArrayList(Contracted) = .empty;
    for (proofs) |proof| {
        if (proof.contract_places == null) continue;
        const name = try contract_check.function_of(arena, text, proof) orelse continue;
        if (contains(contracted.items, name)) continue;
        const function = try c_text.find(arena, text, name) orelse continue;
        try contracted.append(arena, .{ .name = name, .definition = function.definition });
    }
    return contracted.items;
}

fn contains(contracted: []const Contracted, name: []const u8) bool {
    for (contracted) |known| {
        if (std.mem.eql(u8, known.name, name)) return true;
    }
    return false;
}

/// The macro of the stub of inner calls, with the stub as its value: `-D` takes it.
pub fn define(arena: Allocator, function: []const u8, stub: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s}{s}={s}", .{ macro_prefix, function, stub });
}

/// The lines before the first function of the C: the declaration of each dispatcher, and the
/// macro that sends each call of its function to it.
pub fn declarations(arena: Allocator, contracted: []const Contracted) Allocator.Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (contracted) |function| {
        const header = try renamed(arena, function);
        try lines.appendSlice(arena, &.{
            try std.fmt.allocPrint(arena, "#ifdef {s}{s}", .{ macro_prefix, function.name }),
            try std.fmt.allocPrint(arena, "{s};", .{header[0 .. header.len - " {".len]}),
            try macro(arena, function.name),
            "#endif",
        });
    }
    return lines.items;
}

/// The lines before the first line of the definition of `function`: the macro stops there.
pub fn before_definition(arena: Allocator, function: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{
        try std.fmt.allocPrint(arena, "#ifdef {s}{s}", .{ macro_prefix, function }),
        try std.fmt.allocPrint(arena, "#undef {s}", .{function}),
        "#endif",
    });
}

/// The lines after the first line of the definition of `function`: the macro starts again.
pub fn after_definition(arena: Allocator, function: []const u8) Allocator.Error![]const []const u8 {
    return arena.dupe([]const u8, &.{
        try std.fmt.allocPrint(arena, "#ifdef {s}{s}", .{ macro_prefix, function }),
        try macro(arena, function),
        "#endif",
    });
}

/// The lines of the dispatcher of `function`, after its definition. A name in parentheses calls
/// the function itself, past the macro.
pub fn dispatcher(arena: Allocator, function: Contracted) Allocator.Error![]const []const u8 {
    const name = function.name;
    const arguments = try stubs.arguments_of(arena, function.definition, name);
    const entered = try std.mem.concat(arena, u8, &.{ entered_prefix, name });
    const stub_call = try std.fmt.allocPrint(arena, "{s}{s}({s})", .{ macro_prefix, name, arguments });
    const body_call = try std.fmt.allocPrint(arena, "({s})({s})", .{ name, arguments });
    var lines: std.ArrayList([]const u8) = .empty;
    try lines.appendSlice(arena, &.{
        try std.fmt.allocPrint(arena, "#ifdef {s}{s}", .{ macro_prefix, name }),
        try std.fmt.allocPrint(arena, "static bool {s};", .{entered}),
        try renamed(arena, function),
    });
    if (stubs.returns_void(function.definition, name)) {
        try lines.appendSlice(arena, &.{
            try std.fmt.allocPrint(arena, " if ({s}) {{ {s}; return; }}", .{ entered, stub_call }),
            try std.fmt.allocPrint(arena, " {s} = true;", .{entered}),
            try std.fmt.allocPrint(arena, " {s};", .{body_call}),
            try std.fmt.allocPrint(arena, " {s} = false;", .{entered}),
        });
    } else {
        try lines.appendSlice(arena, &.{
            try std.fmt.allocPrint(arena, " if ({s}) return {s};", .{ entered, stub_call }),
            try std.fmt.allocPrint(arena, " {s} = true;", .{entered}),
            try std.fmt.allocPrint(arena, " __typeof__({s}) {s} = {s};", .{ body_call, result_local, body_call }),
            try std.fmt.allocPrint(arena, " {s} = false;", .{entered}),
            " return " ++ result_local ++ ";",
        });
    }
    try lines.appendSlice(arena, &.{ "}", "#endif" });
    return lines.items;
}

/// The C name of the function that a call of `c_name` runs: the function of a dispatcher, or
/// `c_name` itself. The report places a check of an automatic proof at that function.
pub fn dispatched(c_name: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, c_name, dispatch_prefix)) return c_name;
    return c_name[dispatch_prefix.len..];
}

/// The macro that sends each call of `function` to its dispatcher.
fn macro(arena: Allocator, function: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "#define {s}(...) {s}{s}(__VA_ARGS__)", .{ function, dispatch_prefix, function });
}

/// The first line of the definition of `function`, with the dispatcher's name in place of its own.
fn renamed(arena: Allocator, function: Contracted) Allocator.Error![]const u8 {
    const named = try std.mem.concat(arena, u8, &.{ function.name, "(" });
    const at = std.mem.indexOf(u8, function.definition, named) orelse unreachable;
    return std.mem.concat(arena, u8, &.{ function.definition[0..at], dispatch_prefix, function.definition[at..] });
}

/// The function of `contracted` whose C name is `name`, or null.
pub fn contracted_of(contracted: []const Contracted, name: []const u8) ?Contracted {
    for (contracted) |function| {
        if (std.mem.eql(u8, function.name, name)) return function;
    }
    return null;
}

// Tests.

const testing = std.testing;

const walk: Contracted = .{ .name = "p_walk__4", .definition = "static uint32_t p_walk__4(struct slice_u8_1 const a0, uint32_t const a1) {" };

test "declarations declare the dispatcher and send each call to it, under the macro alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const lines = try std.mem.join(arena, "\n", try declarations(arena, &.{walk}));
    try testing.expectEqualStrings(
        \\#ifdef SAPO_CONTRACT_p_walk__4
        \\static uint32_t sapo_dispatch_p_walk__4(struct slice_u8_1 const a0, uint32_t const a1);
        \\#define p_walk__4(...) sapo_dispatch_p_walk__4(__VA_ARGS__)
        \\#endif
    , lines);
    try testing.expectEqualStrings("#undef p_walk__4", (try before_definition(arena, walk.name))[1]);
    try testing.expectEqualStrings("#define p_walk__4(...) sapo_dispatch_p_walk__4(__VA_ARGS__)", (try after_definition(arena, walk.name))[1]);
    try testing.expectEqualStrings("SAPO_CONTRACT_p_walk__4=p_inner__9", try define(arena, walk.name, "p_inner__9"));
}

test "dispatcher runs the body on the first call, and the stub while the body runs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings(
        \\#ifdef SAPO_CONTRACT_p_walk__4
        \\static bool sapo_entered_p_walk__4;
        \\static uint32_t sapo_dispatch_p_walk__4(struct slice_u8_1 const a0, uint32_t const a1) {
        \\ if (sapo_entered_p_walk__4) return SAPO_CONTRACT_p_walk__4(a0, a1);
        \\ sapo_entered_p_walk__4 = true;
        \\ __typeof__((p_walk__4)(a0, a1)) sapo_result = (p_walk__4)(a0, a1);
        \\ sapo_entered_p_walk__4 = false;
        \\ return sapo_result;
        \\}
        \\#endif
    , try std.mem.join(arena, "\n", try dispatcher(arena, walk)));
    const clear: Contracted = .{ .name = "p_clear__2", .definition = "static void p_clear__2(uint8_t *const a0) {" };
    try testing.expectEqualStrings(
        \\#ifdef SAPO_CONTRACT_p_clear__2
        \\static bool sapo_entered_p_clear__2;
        \\static void sapo_dispatch_p_clear__2(uint8_t *const a0) {
        \\ if (sapo_entered_p_clear__2) { SAPO_CONTRACT_p_clear__2(a0); return; }
        \\ sapo_entered_p_clear__2 = true;
        \\ (p_clear__2)(a0);
        \\ sapo_entered_p_clear__2 = false;
        \\}
        \\#endif
    , try std.mem.join(arena, "\n", try dispatcher(arena, clear)));
}

test "resolve finds each function under a contract once, and passes over a proof with none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\#define p_Pointers_function__1 sapo_contract_function_proof_a
        \\#define p_Pointers_function__2 sapo_contract_function_proof_b
        \\#define p_Pointers_function__3 sapo_contract_function_proof_c
        \\void const *const p_Pointers_function__1 = ((void const *)&p_walk__4);
        \\void const *const p_Pointers_function__2 = ((void const *)&p_walk__4);
        \\void const *const p_Pointers_function__3 = ((void const *)&p_gone__5);
        \\static uint32_t p_walk__4(struct slice_u8_1 const a0, uint32_t const a1) {
        \\}
    ;
    const proofs = [_]manifest.Proof{
        .{ .name = "proof_a", .unwind = null, .should_fail = false, .contract_places = 0 },
        .{ .name = "proof_b", .unwind = null, .should_fail = false, .contract_places = 1 },
        .{ .name = "proof_c", .unwind = null, .should_fail = false, .contract_places = 0 },
        .{ .name = "proof_d", .unwind = null, .should_fail = false },
    };
    const contracted = try resolve(arena, text, &proofs);
    try testing.expectEqual(1, contracted.len);
    try testing.expectEqualStrings(walk.name, contracted[0].name);
    try testing.expectEqualStrings(walk.definition, contracted[0].definition);
    // The proof root points at a placeholder, and the path names the function (decision 65).
    var by_path = proofs[2..3].*;
    by_path[0].contract_function = walk.name;
    const named = try resolve(arena, text, &by_path);
    try testing.expectEqual(1, named.len);
    try testing.expectEqualStrings(walk.name, named[0].name);
}

test "dispatched gives the function of a dispatcher, and keeps another name" {
    try testing.expectEqualStrings("buffers_last__5", dispatched("sapo_dispatch_buffers_last__5"));
    try testing.expectEqualStrings("buffers_last__5", dispatched("buffers_last__5"));
    try testing.expectEqualStrings("sapo_dispatcher", dispatched("sapo_dispatcher"));
}
