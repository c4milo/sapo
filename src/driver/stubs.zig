//! Stubs (decision 15). The proof root exports a pointer to each function of each stub, as
//! `sapo_stub_original_<proof>_<index>` and `sapo_stub_replacement_<proof>_<index>`. The driver
//! reads the C name of each function from the pointer's initializer, and the rewrite adds a jump
//! at the top of each original's body:
//!
//! ```c
//! #ifdef SAPO_STUB_lib_twice__346
//!  return SAPO_STUB_lib_twice__346(a0);
//! #endif
//! ```
//!
//! A proof with the stub passes CBMC `-D SAPO_STUB_lib_twice__346=<replacement>`, so the jump
//! calls the replacement in that proof alone.

const std = @import("std");
const Allocator = std.mem.Allocator;
const manifest = @import("manifest.zig");

pub const original_prefix = "sapo_stub_original_";
pub const replacement_prefix = "sapo_stub_replacement_";
/// The prefix of the macro that turns on the jump of one original.
pub const macro_prefix = "SAPO_STUB_";

/// One stub of a proof, by the C names of its two functions.
pub const Stub = struct {
    original: []const u8,
    replacement: []const u8,
};

pub const Error = error{StubMissing} || Allocator.Error;

/// The stubs of the proof `name`, which has `count` of them.
pub fn of_proof(arena: Allocator, c_text: []const u8, name: []const u8, count: u32) Error![]const Stub {
    const stubs = try arena.alloc(Stub, count);
    for (stubs, 0..) |*stub, index| {
        const original = try std.fmt.allocPrint(arena, "{s}{s}_{d}", .{ original_prefix, name, index });
        const replacement = try std.fmt.allocPrint(arena, "{s}{s}_{d}", .{ replacement_prefix, name, index });
        stub.* = .{
            .original = pointee(c_text, original) orelse return error.StubMissing,
            .replacement = pointee(c_text, replacement) orelse return error.StubMissing,
        };
    }
    return stubs;
}

/// The C name of the function or variable that the exported pointer `export_name` points at. The
/// C backend defines the pointer by its internal name, and `#define <internal> <export_name>`
/// gives that name. A pointer to an array has a cast before the `&`:
///
/// ```c
/// #define root_Pointers_original__285 sapo_stub_original_proof_a_0
/// void const *const root_Pointers_original__285 = ((void const *)&lib_twice__346);
/// void const *const root_Pointers_places__290 = ((void const *)((struct arr_2_Place_9 *)&p__4));
/// ```
pub fn pointee(c_text: []const u8, export_name: []const u8) ?[]const u8 {
    var internal: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "#define ")) continue;
        const rest = line["#define ".len..];
        const space = std.mem.indexOfScalar(u8, rest, ' ') orelse continue;
        if (std.mem.eql(u8, rest[space + 1 ..], export_name)) {
            internal = rest[0..space];
            break;
        }
    }
    const name = internal orelse return null;
    const marker = " = ((void const *)";
    lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, name) orelse continue;
        const rest = line[at + name.len ..];
        if (!std.mem.startsWith(u8, rest, marker)) continue;
        const address = std.mem.indexOfScalarPos(u8, rest, marker.len, '&') orelse return null;
        const target = rest[address + 1 ..];
        const end = std.mem.indexOfScalar(u8, target, ')') orelse return null;
        return target[0..end];
    }
    return null;
}

/// Reads the stubs of each proof from the C, gives each proof the `-D` macros of its stubs, and
/// returns the C name of each function that a proof stubs (decision 15).
pub fn resolve(arena: Allocator, c_text: []const u8, proofs: []manifest.Proof) Error![]const []const u8 {
    var originals: std.ArrayList([]const u8) = .empty;
    for (proofs) |*proof| {
        const proof_stubs = try of_proof(arena, c_text, proof.name, proof.stubs);
        const defines = try arena.alloc([]const u8, proof_stubs.len);
        for (proof_stubs, defines) |stub, *macro| {
            macro.* = try define(arena, stub);
            if (!contains(originals.items, stub.original)) try originals.append(arena, stub.original);
        }
        proof.defines = defines;
    }
    return originals.items;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

/// The macro of `original`'s jump, with the replacement as its value: `-D` takes it.
pub fn define(arena: Allocator, stub: Stub) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{s}{s}={s}", .{ macro_prefix, stub.original, stub.replacement });
}

/// The statement to write after `definition`, the first line of `original`'s definition, inside
/// `#ifdef <macro>`: a call to the macro with each parameter.
pub fn jump(arena: Allocator, definition: []const u8, original: []const u8) Allocator.Error![]const u8 {
    const name_at = std.mem.indexOf(u8, definition, original) orelse unreachable;
    const head = std.mem.trimEnd(u8, definition[0..name_at], " ");
    const returns_void = std.mem.endsWith(u8, head, "void");
    const parameters = definition[name_at + original.len ..];
    var arguments: std.ArrayList(u8) = .empty;
    var start: usize = 0;
    while (start < parameters.len) {
        const end = token_end(parameters, start);
        if (end == start) {
            start += 1;
            continue;
        }
        if (is_parameter_name(parameters[start..end])) {
            if (arguments.items.len > 0) try arguments.appendSlice(arena, ", ");
            try arguments.appendSlice(arena, parameters[start..end]);
        }
        start = end;
    }
    const call = try std.fmt.allocPrint(arena, "{s}{s}({s})", .{ macro_prefix, original, arguments.items });
    if (returns_void) return std.fmt.allocPrint(arena, " {s}; return;", .{call});
    return std.fmt.allocPrint(arena, " return {s};", .{call});
}

/// The end of the C identifier or number that starts at `start`, or `start` when none does.
fn token_end(text: []const u8, start: usize) usize {
    var end = start;
    while (end < text.len and (std.ascii.isAlphanumeric(text[end]) or text[end] == '_')) end += 1;
    return end;
}

/// True for the name the C backend gives a parameter: `a` and its index. No C type that the
/// backend writes has such a name, so a parameter of a function pointer type works too.
fn is_parameter_name(token: []const u8) bool {
    if (token.len < 2 or token[0] != 'a') return false;
    for (token[1..]) |byte| {
        if (!std.ascii.isDigit(byte)) return false;
    }
    return true;
}

// Tests.

const testing = std.testing;

test "pointee reads the function that an exported pointer points at" {
    const c_text =
        \\#define root_Pointers_original__285 sapo_stub_original_proof_a_0
        \\zig_extern void const *const sapo_stub_original_proof_a_0;
        \\void const *const root_Pointers_original__285 = ((void const *)&lib_twice__346);
    ;
    try testing.expectEqualStrings("lib_twice__346", pointee(c_text, "sapo_stub_original_proof_a_0").?);
    try testing.expectEqual(null, pointee(c_text, "sapo_stub_original_proof_a_1"));
}

test "jump passes each parameter, and returns nothing for a void function" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings(" return SAPO_STUB_lib_twice__346(a0, a1);", try jump(arena, "static uint32_t lib_twice__346(uint32_t const a0, struct slice_u8_50 const a1) {", "lib_twice__346"));
    try testing.expectEqualStrings(" SAPO_STUB_lib_clear__12(); return;", try jump(arena, "static void lib_clear__12(void) {", "lib_clear__12"));
    try testing.expectEqualStrings(" return SAPO_STUB_lib_map__7(a0, a1);", try jump(arena, "static uint8_t lib_map__7(uint8_t (*const a0)(uint8_t), uint8_t const a1) {", "lib_map__7"));
    // A token of another letter and digits is not a parameter, even in a type.
    try testing.expectEqualStrings(" return SAPO_STUB_lib_f__8(a0);", try jump(arena, "static uint8_t lib_f__8(struct b2 const a0) {", "lib_f__8"));
}

test "of_proof refuses a stub when the C holds one of its two pointers alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const replacement_alone =
        \\#define p_Pointers_replacement__2 sapo_stub_replacement_proof_a_0
        \\void const *const p_Pointers_replacement__2 = ((void const *)&f_fake__11);
    ;
    try testing.expectError(error.StubMissing, of_proof(arena, replacement_alone, "proof_a", 1));
    const original_alone =
        \\#define p_Pointers_original__1 sapo_stub_original_proof_a_0
        \\void const *const p_Pointers_original__1 = ((void const *)&f_twice__10);
    ;
    try testing.expectError(error.StubMissing, of_proof(arena, original_alone, "proof_a", 1));
    const both = original_alone ++ "\n" ++ replacement_alone;
    const stubs = try of_proof(arena, both, "proof_a", 1);
    try testing.expectEqualStrings("f_twice__10", stubs[0].original);
    try testing.expectEqualStrings("f_fake__11", stubs[0].replacement);
}

test "define names the macro of the original, with the replacement as its value" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings("SAPO_STUB_lib_twice__346=root_fake__212", try define(arena_state.allocator(), .{ .original = "lib_twice__346", .replacement = "root_fake__212" }));
}

test "resolve gives each proof the macros of its stubs, and lists each original once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const c_text =
        \\#define p_Pointers_original__1 sapo_stub_original_proof_a_0
        \\#define p_Pointers_replacement__2 sapo_stub_replacement_proof_a_0
        \\#define p_Pointers_original__3 sapo_stub_original_proof_b_0
        \\#define p_Pointers_replacement__4 sapo_stub_replacement_proof_b_0
        \\void const *const p_Pointers_original__1 = ((void const *)&f_twice__10);
        \\void const *const p_Pointers_replacement__2 = ((void const *)&f_fake__11);
        \\void const *const p_Pointers_original__3 = ((void const *)&f_twice__10);
        \\void const *const p_Pointers_replacement__4 = ((void const *)&f_other__12);
    ;
    var proofs = [_]manifest.Proof{
        .{ .name = "proof_a", .unwind = null, .should_fail = false, .stubs = 1 },
        .{ .name = "proof_b", .unwind = null, .should_fail = false, .stubs = 1 },
        .{ .name = "proof_c", .unwind = null, .should_fail = false },
    };
    const originals = try resolve(arena_state.allocator(), c_text, &proofs);
    try testing.expectEqual(1, originals.len);
    try testing.expectEqualStrings("f_twice__10", originals[0]);
    try testing.expectEqualStrings("SAPO_STUB_f_twice__10=f_fake__11", proofs[0].defines[0]);
    try testing.expectEqualStrings("SAPO_STUB_f_twice__10=f_other__12", proofs[1].defines[0]);
    try testing.expectEqual(0, proofs[2].defines.len);
    proofs[2].stubs = 1;
    try testing.expectError(error.StubMissing, resolve(arena_state.allocator(), c_text, &proofs));
}
