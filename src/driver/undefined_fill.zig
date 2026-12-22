//! The marks of undefined bytes in a `@memset` of items wider than a byte, or of volatile bytes
//! (decision 58). The C backend writes one as a loop on one line, and no `memset`:
//!
//!     for (t2 = (uintptr_t)0ul; t2 != t0.len; ++t2) t0.ptr[t2] = UINT32_C(7);
//!
//! The marks of the store go into the loop, so each item that it writes gets its own. The loop stays
//! one loop, and keeps its number and its bound in CBMC. The braces around the store and its marks
//! are pieces of `SAPO_UNDEFINED(...)` too. So a proof that follows no undefined byte, and each reader
//! that leaves the marks out, gets the line as the C backend wrote it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text_marks = @import("c_text_marks.zig");
const undefined_program = @import("undefined.zig");
const undefined_statement = @import("undefined_statement.zig");
const Function = undefined_statement.Function;
const Instrumented = undefined_statement.Instrumented;

const Fill = struct {
    /// The loop through the space after its `)`.
    head: []const u8,
    /// The condition of the loop, with its `;`.
    condition: []const u8,
    /// The store into one item.
    store: []const u8,
};

/// The parts of `statement` when it is a loop whose body is one store on the same line. Null for
/// another statement, such as the loop of a Zig `for`, whose line ends in `{`.
fn fill_of(statement: []const u8) ?Fill {
    if (!std.mem.startsWith(u8, statement, "for (") or !std.mem.endsWith(u8, statement, ";")) return null;
    const first = std.mem.indexOfScalar(u8, statement, ';') orelse return null;
    const second = std.mem.indexOfScalarPos(u8, statement, first + 1, ';') orelse return null;
    const close = std.mem.indexOfPos(u8, statement, second, ") ") orelse return null;
    const store_start = close + ") ".len;
    return .{
        .head = statement[0..store_start],
        .condition = std.mem.trimStart(u8, statement[first + 1 .. second + 1], " "),
        .store = statement[store_start..],
    };
}

const open_brace = undefined_program.macro ++ "({) ";
const close_brace = undefined_program.macro ++ "(})";

/// The marks of `statement`, as `undefined_statement.instrument` gives them. Those of the store of
/// a fill are the item's.
pub fn instrument(arena: Allocator, function: *const Function, statement: []const u8, column: u32) Allocator.Error!Instrumented {
    const fill = fill_of(statement) orelse return undefined_statement.instrument(arena, function, statement, column);
    const condition = try undefined_statement.instrument(arena, function, fill.condition, column);
    const store = try undefined_statement.instrument(arena, function, fill.store, column);
    if (store.before.len == 0 and store.after.len == 0) return .{ .before = condition.before };
    return .{ .before = condition.before, .item = .{ .before = store.before, .after = store.after } };
}

/// `statement` with the marks of `added` for an item in its loop.
pub fn with_item(arena: Allocator, statement: []const u8, added: Instrumented) Allocator.Error![]const u8 {
    const item = added.item orelse return statement;
    // `instrument` gave the item's marks, so it read `statement` as a fill.
    const fill = fill_of(statement).?;
    return std.mem.concat(arena, u8, &.{ fill.head, open_brace, item.before, fill.store, " ", item.after, close_brace });
}

// Tests.

const testing = std.testing;
const Locator = @import("locate.zig").Locator;
const rewrite = @import("rewrite.zig");

const sample =
    \\struct slice_u32_51 { /* []u32 */
    \\ uint32_t *ptr;
    \\ size_t len;
    \\};
    \\struct arr_3_Pair_60 { /* [3]Pair */
    \\ struct Pair_1491 array[3];
    \\};
    \\struct Pair_1491 { /* Pair */
    \\ uint32_t a;
    \\ uint16_t b;
    \\};
    \\static void fill__3(struct slice_u32_51 const a0, uint32_t const a1) {
    \\ struct Pair_1491 t3;
    \\ struct arr_3_Pair_60 t4;
    \\ uint32_t t5;
    \\ t2 = (uint32_t *)&t5;
    \\}
;

/// Expects `statement`, a statement of `fill__3`, to be `expected` after the marks before it.
fn expect_filled(statement: []const u8, before: []const u8, expected: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var program = try undefined_program.read(arena, sample);
    var function, _ = try Function.begin(arena, &program, "fill__3", "static void fill__3(struct slice_u32_51 const a0, uint32_t const a1) {");
    try function.add_local(arena, .{ .name = "t1", .type_name = "uintptr_t" });
    try function.add_local(arena, .{ .name = "t3", .type_name = "struct Pair_1491" });
    try function.add_local(arena, .{ .name = "t4", .type_name = "struct arr_3_Pair_60" });
    try function.add_local(arena, .{ .name = "t5", .type_name = "uint32_t" });
    try function.add_local(arena, .{ .name = "t6", .type_name = "uint8_t **" });
    const added = try instrument(arena, &function, statement, 7);
    try testing.expectEqualStrings(before, added.before);
    try testing.expectEqualStrings("", added.after);
    const filled = try with_item(arena, statement, added);
    try testing.expectEqualStrings(expected, filled);
    try testing.expectEqualStrings(statement, try c_text_marks.without_marks(arena, filled));
}

test "a fill marks each item in its loop, and checks the length and the value that it reads" {
    const length_check = "SAPO_UNDEFINED(sapo_undefined_check(a0.len, \"undefined|7|a read of undefined memory\");) ";
    try expect_filled("for (t1 = (uintptr_t)0ul; t1 != a0.len; ++t1) a0.ptr[t1] = UINT32_C(7);", length_check, "for (t1 = (uintptr_t)0ul; t1 != a0.len; ++t1) " ++
        "SAPO_UNDEFINED({) a0.ptr[t1] = UINT32_C(7); SAPO_UNDEFINED(sapo_undefined_set(a0.ptr[t1], 0);) SAPO_UNDEFINED(})");
    try expect_filled("for (t1 = (uintptr_t)0ul; t1 != a0.len; ++t1) a0.ptr[t1] = t5;", length_check, "for (t1 = (uintptr_t)0ul; t1 != a0.len; ++t1) " ++
        "SAPO_UNDEFINED({) SAPO_UNDEFINED(sapo_undefined_check(t5, \"undefined|7|a read of undefined memory\");) a0.ptr[t1] = t5; SAPO_UNDEFINED(sapo_undefined_set(a0.ptr[t1], 0);) SAPO_UNDEFINED(})");
}

test "a fill of structs copies the marks of its value to each item" {
    try expect_filled("for (t1 = (uintptr_t)0ul; t1 != 3; ++t1) t4.array[t1] = t3;", "", "for (t1 = (uintptr_t)0ul; t1 != 3; ++t1) " ++
        "SAPO_UNDEFINED({) t4.array[t1] = t3; SAPO_UNDEFINED(sapo_undefined_copy(t4.array[t1], t3);) SAPO_UNDEFINED(})");
    try expect_filled("for (t1 = (uintptr_t)0ul; t1 != 3; ++t1) t4.array[t1] = (struct Pair_1491){UINT32_C(1),UINT16_C(0xaaaa)};", "", "for (t1 = (uintptr_t)0ul; t1 != 3; ++t1) " ++
        "SAPO_UNDEFINED({) t4.array[t1] = (struct Pair_1491){UINT32_C(1),UINT16_C(0xaaaa)}; SAPO_UNDEFINED({ struct Pair_1491 const sapo_mask = {0,UINT16_C(0xaaaa)}; " ++
        "sapo_undefined_from_mask(&(t4.array[t1]), &sapo_mask, sizeof(t4.array[t1])); }) SAPO_UNDEFINED(})");
}

test "a fill of pointers takes no marks, since a read of a pointer takes no check" {
    const length_check = "SAPO_UNDEFINED(sapo_undefined_check(a0.len, \"undefined|7|a read of undefined memory\");) ";
    const statement = "for (t1 = (uintptr_t)0ul; t1 != a0.len; ++t1) t6[t1] = NULL;";
    try expect_filled(statement, length_check, statement);
}

test "another statement and the loop of a Zig for take the marks of undefined_statement" {
    try testing.expectEqual(null, fill_of("for (t3 = (uintptr_t)0ul; t3 < (uintptr_t)32ul; t3 += (uintptr_t)1ul) {"));
    try testing.expectEqual(null, fill_of("t1 = t5;"));
    try expect_filled("for (t3 = (uintptr_t)0ul; t3 < (uintptr_t)32ul; t3 += (uintptr_t)1ul) {", "", "for (t3 = (uintptr_t)0ul; t3 < (uintptr_t)32ul; t3 += (uintptr_t)1ul) {");
}

test "the rewrite writes the marks of a fill with no mark before it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const c_text =
        \\static void fill__3(uint32_t const a0) {
        \\ struct arr_3_u32_60 t0;
        \\ for (t1 = (uintptr_t)0ul; t1 != 3; ++t1) t0.array[t1] = a0;
        \\}
    ;
    const head = " for (t1 = (uintptr_t)0ul; t1 != 3; ++t1) ";
    const checked = try rewrite.rewrite(arena, &locator, c_text, "out.c", .{ .undefined_reads = true });
    try testing.expect(std.mem.indexOf(u8, checked.text, "\n" ++ head ++ "SAPO_UNDEFINED({) t0.array[t1] = a0; SAPO_UNDEFINED(sapo_undefined_set(t0.array[t1], 0);) SAPO_UNDEFINED(})\n") != null);
    const plain = try rewrite.rewrite(arena, &locator, c_text, "out.c", .{});
    try testing.expect(std.mem.indexOf(u8, plain.text, "\n" ++ head ++ "t0.array[t1] = a0;\n") != null);
}
