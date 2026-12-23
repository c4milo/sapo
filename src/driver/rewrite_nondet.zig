//! The bodies of the nondet functions that the prelude of the rewrite lacks (decision 44). The
//! library names a function for the signedness and the width of each integer, as `sapo_nondet_i7`,
//! and Zig's C backend declares each one that a proof calls, as `zig_extern uint8_t
//! sapo_nondet_i7(void);`. Each body returns a local of the declared type that the code never sets,
//! which CBMC takes as any value, as the prelude's own nondet functions do. Each mark of an input,
//! as `sapo_input_end`, gets an empty body, so that it is a call in the trace (decision 46).
//!
//! `sapo_nondet_fill_i16(storage, len)` gives each element of a storage any value in one write
//! (decision 67). Its body copies a local array that the code never sets over the storage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const report_place = @import("report_place.zig");
const undefined_bytes = @import("undefined.zig");
const region_check = @import("copies.zig").region_check;

/// The message of a fill of memory that the proof may not write, under the check of a copy's target.
const region_message = "the storage of any values is writeable";

/// The text before the type in the C backend's declaration of an extern function.
const declaration_prefix = "zig_extern ";

/// The prefix of the C name of each nondet function.
const nondet_prefix = "sapo_nondet_";

/// The prefix of the C name of each function that fills a storage. The name of the type follows.
pub const fill_prefix = nondet_prefix ++ "fill_";

/// The local of a fill that holds the values. CBMC's trace gives each of them (`cbmc_trace.zig`).
pub const filled_name = "sapo_filled";

/// The variable that CBMC assigns the value of a nondet function to. The name of the type follows.
pub const value_prefix = "goto_symex$$return_value$$" ++ nondet_prefix;

/// The text around the parameters of a fill in its declaration, after the element type and at the
/// end: `(uint8_t *a0 zig_nonstring, uintptr_t a1);`.
const fill_storage = " *a0";
const fill_suffix = ", uintptr_t a1);";

/// The text after the name in the declaration of a function that takes no argument.
const declaration_suffix = "(void);";

/// The text before the name in the declaration of a mark of an input.
const mark_declaration_prefix = "zig_extern void sapo_input_";

/// The index in a mark's declaration where its name starts, after `zig_extern void `.
const mark_name_start = "zig_extern void ".len;

/// A body for each nondet function that `c_text` declares and that `prelude` gives none, once each.
/// With `undefined_reads`, the rewrite writes the functions that follow an undefined byte too.
pub fn bodies(arena: Allocator, c_text: []const u8, prelude: []const u8, undefined_reads: bool) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        const body = try mark_body(arena, line) orelse try fill_body(arena, line, undefined_reads) orelse
            try value_body(arena, line) orelse continue;
        // From the space before the name to the brace: ` sapo_nondet_i7(void) {`.
        const head = body[std.mem.indexOfScalar(u8, body, ' ').? .. std.mem.indexOfScalar(u8, body, '{').? + 1];
        if (std.mem.indexOf(u8, prelude, head) != null or std.mem.indexOf(u8, text.items, head) != null) continue;
        try text.appendSlice(arena, body);
    }
    return text.items;
}

/// The empty body of the mark of an input that `line` declares, or null for another line.
fn mark_body(arena: Allocator, line: []const u8) Allocator.Error!?[]const u8 {
    if (!std.mem.startsWith(u8, line, mark_declaration_prefix) or !std.mem.endsWith(u8, line, declaration_suffix)) return null;
    return try std.fmt.allocPrint(arena, "void {s}(void) {{ }}\n", .{line[mark_name_start .. line.len - declaration_suffix.len]});
}

/// The body of the nondet function that `line` declares, which returns a local that it never sets.
fn value_body(arena: Allocator, line: []const u8) Allocator.Error!?[]const u8 {
    const declared = declaration(line) orelse return null;
    return try std.fmt.allocPrint(arena, "{s} {s}(void) {{ {s} value; return value; }}\n", .{ declared.type_name, declared.name, declared.type_name });
}

/// The C type and the name of a nondet function that `line` declares.
const Declaration = struct {
    type_name: []const u8,
    name: []const u8,
};

/// The nondet function that `line` declares, or null for another line.
fn declaration(line: []const u8) ?Declaration {
    if (!std.mem.startsWith(u8, line, declaration_prefix) or !std.mem.endsWith(u8, line, declaration_suffix)) return null;
    const signature = line[declaration_prefix.len .. line.len - declaration_suffix.len];
    const name_start = std.mem.indexOf(u8, signature, " " ++ nondet_prefix) orelse return null;
    return .{ .type_name = signature[0..name_start], .name = signature[name_start + 1 ..] };
}

/// Whether the C function `function` fills a storage. The report puts its check at the line of the
/// call in the proof (`report_place.zig`).
pub fn is_fill(function: []const u8) bool {
    return std.mem.startsWith(u8, function, fill_prefix);
}

/// The element type and the name of the fill that `line` declares, or null for another line.
fn fill_declaration(line: []const u8) ?Declaration {
    const prefix = declaration_prefix ++ "void " ++ fill_prefix;
    if (!std.mem.startsWith(u8, line, prefix) or !std.mem.endsWith(u8, line, fill_suffix)) return null;
    const name_end = std.mem.indexOfScalar(u8, line, '(') orelse return null;
    const type_end = std.mem.indexOfPos(u8, line, name_end, fill_storage) orelse return null;
    return .{
        .type_name = line[name_end + 1 .. type_end],
        .name = line[declaration_prefix.len + "void ".len .. name_end],
    };
}

/// The body of the fill that `line` declares, or null for another line. C has no array of length 0, so
/// an empty storage takes none. The followed undefined byte leaves the storage, as a store over it
/// drops it (decision 58).
fn fill_body(arena: Allocator, line: []const u8, undefined_reads: bool) Allocator.Error!?[]const u8 {
    const declared = fill_declaration(line) orelse return null;
    const defined = undefined_bytes.macro ++ "(sapo_undefined_set_range(storage, len * sizeof(*storage), 0);) ";
    const writable = "__CPROVER_w_ok(storage, len * sizeof(*storage))";
    return try std.fmt.allocPrint(arena, "void {s}({s} *storage, uintptr_t len) {{ if (len == 0) return; " ++
        "__CPROVER_assert(" ++ writable ++ ", \"{s}|0|{s}\"); __CPROVER_assume(" ++ writable ++ "); {s}{s} {s}[len]; " ++
        "__CPROVER_array_replace(storage, {s}); }}\n", .{
        declared.name,                        declared.type_name, region_check, region_message,
        if (undefined_reads) defined else "", declared.type_name, filled_name,  filled_name,
    });
}

const testing = std.testing;

test "a failed check of a fill names the line of the call outside sapo's fills" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var locator: @import("locate.zig").Locator = try .init(arena_state.allocator(), testing.io, &.{});
    const property: cbmc.Property = .{
        .id = "sapo_nondet_fill_u8.assertion.1",
        .check = region_check,
        .column = 0,
        .message = region_message,
        .path = "/w/proofs.sapo.c",
        .line = 6474,
        .function = "sapo_nondet_fill_u8",
        .status = .failure,
        .trace = &.{
            .{ .kind = .call, .function = "p_proof_a__4", .path = "/w/proofs.sapo.c", .line = 9 },
            .{ .kind = .call, .function = "sapo_composite_fill__anon_1__7", .path = "/w/proofs.zig", .line = 46 },
            .{ .kind = .call, .function = "sapo_nondet_fill_u8", .path = "/s/src/sapo_composite.zig", .line = 161 },
        },
    };
    const place = try report_place.place_of(&locator, property);
    try testing.expectEqualStrings("/w/proofs.zig", place.path);
    try testing.expectEqual(46, place.line);
}

test "bodies gives each mark of an input an empty body, once" {
    // Zig 0.16.0's C backend declares an extern that returns nothing this way (design §3).
    const c_text =
        \\zig_extern void sapo_input_struct_702e51(void);
        \\zig_extern void sapo_input_end(void);
        \\zig_extern void sapo_input_struct_702e51(void);
        \\zig_extern void sapo_input_note(uint8_t);
        \\zig_extern void sapo_assume(bool);
    ;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        \\void sapo_input_struct_702e51(void) { }
        \\void sapo_input_end(void) { }
        \\
    , try bodies(arena_state.allocator(), c_text, "", false));
}

test "bodies gives each fill of a storage a body for its element type, once" {
    // Zig 0.16.0's C backend declares an extern that takes a pointer this way (design §3).
    const c_text =
        \\zig_extern void sapo_nondet_fill_u8(uint8_t *a0 zig_nonstring, uintptr_t a1);
        \\zig_extern void sapo_nondet_fill_i16(int16_t *a0, uintptr_t a1);
        \\zig_extern void sapo_nondet_fill_i16(int16_t *a0, uintptr_t a1);
        \\zig_extern void sapo_nondet_fill_i32(int32_t);
        \\ sapo_nondet_fill_i64(t0, t1);
    ;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text = try bodies(arena_state.allocator(), c_text, "", true);
    try testing.expectEqual(2, std.mem.count(u8, text, "\n"));
    try testing.expectEqualStrings(
        \\void sapo_nondet_fill_i16(int16_t *storage, uintptr_t len) { if (len == 0) return; __CPROVER_assert(__CPROVER_w_ok(storage, len * sizeof(*storage)), "precondition_instance|0|the storage of any values is writeable"); __CPROVER_assume(__CPROVER_w_ok(storage, len * sizeof(*storage))); SAPO_UNDEFINED(sapo_undefined_set_range(storage, len * sizeof(*storage), 0);) int16_t sapo_filled[len]; __CPROVER_array_replace(storage, sapo_filled); }
        \\
    , text[std.mem.indexOfScalar(u8, text, '\n').? + 1 ..]);
    try testing.expect(std.mem.startsWith(u8, text, "void sapo_nondet_fill_u8(uint8_t *storage, uintptr_t len) {"));
    // The C has no function that follows an undefined byte, so the body calls none.
    const plain = try bodies(arena_state.allocator(), c_text, "", false);
    try testing.expectEqual(2, std.mem.count(u8, plain, "__CPROVER_array_replace"));
    try testing.expect(std.mem.indexOf(u8, plain, undefined_bytes.macro) == null);
}

test "bodies gives each nondet function that the prelude lacks a body of its declared type, once" {
    // Zig 0.16.0's C backend declares an extern of a name built at compile time this way (design §3).
    const c_text =
        \\zig_extern uint8_t sapo_nondet_u8(void);
        \\zig_extern uint8_t sapo_nondet_i7(void);
        \\zig_extern uint64_t sapo_nondet_u128(void);
        \\zig_extern uint8_t sapo_nondet_i7(void);
        \\zig_extern void sapo_assume(bool);
        \\zig_extern void sapo_nondet_note(uint8_t);
        \\static uint8_t sapo_nondet_u3(void);
        \\ t0 = sapo_nondet_i7();
    ;
    const prelude = "uint8_t sapo_nondet_u8(void) { uint8_t value; return value; }\n";
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        \\uint8_t sapo_nondet_i7(void) { uint8_t value; return value; }
        \\uint64_t sapo_nondet_u128(void) { uint64_t value; return value; }
        \\
    , try bodies(arena_state.allocator(), c_text, prelude, false));
}
