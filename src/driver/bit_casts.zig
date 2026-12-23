//! Writes each `@bitCast` of a vector of bools, or of integers that do not fill their C type, as Zig
//! defines it (decision 70). Item `i` of such a vector has the bits after those of item `i - 1`, with no
//! bit between them. Zig 0.16's C gives each item a byte or more, and copies the bytes of the cast:
//!
//! ```c
//! struct vec_16_bool_4927 { bool array[16]; }; /* @Vector(16, bool) */
//!  memcpy(&t34, &t33, 2);
//! ```
//!
//! That takes the first two bools and no other one, so a wrong proof could pass. The driver writes
//! each item of the result from the bits of the operand in place of the copy. For a type that it does
//! not read, such as a float, a check takes that place, and the proof that reaches it is not decided.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");

/// The name of the check at a cast that the driver does not write.
pub const check_name = "bit_cast";
/// What stands before a cast that the driver does not write: the check, and the end of the path.
const refusal = "__CPROVER_assert(0, \"" ++ check_name ++ "|0|Sapo cannot write this @bitCast of a vector, which Zig's C gets wrong\"); __CPROVER_assume(0); ";

/// The widest integer of the C.
const word_bits_max = 128;

/// What starts the name of the C type of a packed struct or a packed union: a `typedef` of an integer.
const packed_prefix = "bitpack__";

/// The types that the C backend gives an integer of at most 128 bits.
const integer_types = [_][]const u8{
    "bool",               "char",          "uint8_t",          "int8_t",     "uint16_t",      "int16_t",     "uint32_t",
    "int32_t",            "uint64_t",      "int64_t",          "zig_u128",   "zig_i128",      "uintptr_t",   "intptr_t",
    "unsigned short",     "signed short",  "unsigned int",     "signed int", "unsigned long", "signed long", "signed char",
    "unsigned long long", "unsigned char", "signed long long",
};

/// The items of a vector or of an array: how many there are, and the integer that each one is.
const Items = struct {
    count: usize,
    bits: usize,
    signed: bool = false,

    /// The items of the Zig type that the C backend names after the struct, as `@Vector(16, bool)` or
    /// `[2]u8`. Null for items that are no integers and no bools, and for an array of narrow items:
    /// Zig gives each of those whole bytes.
    fn of(zig_type: []const u8) ?Items {
        const vector = "@Vector(";
        const is_vector = std.mem.startsWith(u8, zig_type, vector);
        const list = if (is_vector) std.mem.trimEnd(u8, zig_type[vector.len..], ")") else std.mem.trimStart(u8, zig_type, "[");
        const count, const item = std.mem.cut(u8, list, if (is_vector) ", " else "]") orelse return null;
        var items: Items = integer_of(item) orelse return null;
        items.count = std.fmt.parseInt(usize, count, 10) catch return null;
        return if (!is_vector and items.is_narrow()) null else items;
    }

    /// One item of the Zig type `name`: a bool, or an integer that the C has a type for.
    fn integer_of(name: []const u8) ?Items {
        if (std.mem.eql(u8, name, "bool")) return .{ .count = 1, .bits = 1 };
        if (name.len < 2 or (name[0] != 'u' and name[0] != 'i')) return null;
        const bits = std.fmt.parseInt(usize, name[1..], 10) catch return null;
        return if (bits == 0 or bits > word_bits_max) null else .{ .count = 1, .bits = bits, .signed = name[0] == 'i' };
    }

    /// Whether an item has bits in C that it does not have in Zig.
    fn is_narrow(items: Items) bool {
        return items.bits < 8 or !std.math.isPowerOfTwo(items.bits);
    }
};

/// The vectors and the arrays of the C whose items the driver reads, by the name of their C type.
const Types = std.StringHashMapUnmanaged(Items);

/// One side of a cast: how the C names it, its type, and its items when it is a vector or an array.
const Side = struct {
    text: []const u8,
    type_name: []const u8,
    items: ?Items,

    fn is_narrow(side: Side) bool {
        return if (side.items) |items| items.is_narrow() else false;
    }

    /// The items of the side, an integer of the C being one item of `bits` bits. Null for another type.
    fn as_items(side: Side, bits: usize) ?Items {
        if (side.items) |items| return if (items.count * items.bits == bits) items else null;
        if (bits > word_bits_max) return null;
        if (std.mem.startsWith(u8, side.type_name, packed_prefix)) return .{ .count = 1, .bits = bits };
        for (integer_types) |name| if (std.mem.eql(u8, side.type_name, name)) return .{ .count = 1, .bits = bits };
        return null;
    }
};

/// `c_text` with each such cast written item by item. A line stays one line.
pub fn written(arena: Allocator, c_text: []const u8) Allocator.Error![]const u8 {
    var types: Types = .empty;
    if (!try read_types(arena, c_text, &types)) return c_text;
    var text: std.ArrayList(u8) = try .initCapacity(arena, c_text.len);
    var variables: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    var first = true;
    while (lines.next()) |line| : (first = false) {
        if (!first) try text.append(arena, '\n');
        if (c_reader.function_name(line)) |name| {
            variables.clearRetainingCapacity();
            const parameters = try c_reader.parameters(arena, .{ .name = name, .definition = line, .lines = &.{} });
            for (parameters) |parameter| try variables.put(arena, parameter.name, parameter.type_name);
        }
        if (c_reader.local_of_line(line)) |local| try variables.put(arena, local.name, local.type_name);
        try text.appendSlice(arena, try line_of(arena, line, &variables, &types) orelse line);
    }
    return text.items;
}

/// Reads the types of `c_text` into `types`. Whether one is a vector of narrow items.
fn read_types(arena: Allocator, c_text: []const u8, types: *Types) Allocator.Error!bool {
    var narrow = false;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "struct ")) continue;
        const name_end = std.mem.indexOf(u8, line, " { ") orelse continue;
        const comment = std.mem.indexOf(u8, line, "}; /* ") orelse continue;
        const zig_type = line[comment + "}; /* ".len ..];
        const items = Items.of(zig_type[0 .. std.mem.indexOf(u8, zig_type, " */") orelse continue]) orelse continue;
        try types.put(arena, line[0..name_end], items);
        if (items.is_narrow()) narrow = true;
    }
    return narrow;
}

/// The line that takes the place of `line`, or null when it holds no cast of narrow items.
fn line_of(arena: Allocator, line: []const u8, variables: *const std.StringHashMapUnmanaged([]const u8), types: *const Types) Allocator.Error!?[]const u8 {
    const start = "memcpy(&";
    const statement = std.mem.trimStart(u8, line, " ");
    if (!std.mem.startsWith(u8, statement, start) or !std.mem.endsWith(u8, statement, ");")) return null;
    const comma = std.mem.indexOf(u8, statement, ", &") orelse return null;
    const last = std.mem.lastIndexOf(u8, statement, ", ").?;
    const target = side_of(statement[start.len..comma], variables, types);
    const source = side_of(statement[comma + ", &".len .. last], variables, types);
    if (!target.is_narrow() and !source.is_narrow()) return null;
    const indent = line[0 .. line.len - statement.len];
    const cast = try cast_of(arena, target, source) orelse return try std.mem.concat(arena, u8, &.{ indent, refusal, statement });
    return try std.mem.concat(arena, u8, &.{ indent, cast });
}

/// The side that `text` names: a local, a parameter, or a constant that the C writes in the statement,
/// as `(struct vec_4_bool_1){{true}}`. Its type is empty when the driver does not find it.
fn side_of(text: []const u8, variables: *const std.StringHashMapUnmanaged([]const u8), types: *const Types) Side {
    const constant = std.mem.startsWith(u8, text, "(") and std.mem.endsWith(u8, text, "}");
    const type_name = if (constant) text[1 .. std.mem.indexOfScalar(u8, text, ')') orelse 1] else variables.get(text) orelse "";
    return .{ .text = text, .type_name = type_name, .items = types.get(type_name) };
}

/// The assignment to `target` of the bits of `source`, or null when the driver does not read a side.
fn cast_of(arena: Allocator, target: Side, source: Side) Allocator.Error!?[]const u8 {
    const narrow = if (target.is_narrow()) target.items.? else source.items.?;
    const bits = narrow.count * narrow.bits;
    const to = target.as_items(bits) orelse return null;
    const from = source.as_items(bits) orelse return null;
    var text: std.ArrayList(u8) = .empty;
    const is_struct = target.items != null;
    try text.print(arena, "{s} = ({s}){s}", .{ target.text, target.type_name, if (is_struct) "{{" else "(" });
    for (0..to.count) |index| {
        if (index > 0) try text.appendSlice(arena, ", ");
        try add_item(arena, &text, to, index, source, from);
    }
    try text.appendSlice(arena, if (is_struct) "}};" else ");");
    return text.items;
}

/// Adds the value of item `index` of `to`: the parts of it that the items of `source` hold, joined
/// by `|`. A signed item that does not fill its C type takes its sign into the bits above it.
fn add_item(arena: Allocator, text: *std.ArrayList(u8), to: Items, index: usize, source: Side, from: Items) Allocator.Error!void {
    const word: usize = if (to.bits > 64 or from.bits > 64) 128 else 64;
    const word_type = if (word == 64) "uint64_t" else "zig_u128";
    const extends = to.signed and to.is_narrow();
    const low = index * to.bits;
    const high = low + to.bits;
    if (extends) try text.appendSlice(arena, "((");
    var at = low;
    while (at < high) {
        const item = at / from.bits;
        const end = @min(high, (item + 1) * from.bits);
        if (at > low) try text.appendSlice(arena, " | ");
        try text.print(arena, "((({s}){s}", .{ word_type, source.text });
        if (source.items != null) try text.print(arena, ".array[{d}]", .{item});
        try text.print(arena, " >> {d})", .{at - item * from.bits});
        if (end - at < word) try text.print(arena, " & ((({s})1 << {d}) - 1)", .{ word_type, end - at });
        try text.print(arena, ") << {d}", .{at - low});
        at = end;
    }
    if (extends) try text.print(arena, ") ^ (({s})1 << {d})) - (({s})1 << {d})", .{ word_type, to.bits - 1, word_type, to.bits - 1 });
}

// Tests.

const testing = std.testing;

const test_types =
    \\struct vec_4_bool_1 { bool array[4]; }; /* @Vector(4, bool) */
    \\struct vec_2_u4_2 { uint8_t array[2] zig_nonstring; }; /* @Vector(2, u4) */
    \\struct vec_2_i4_3 { int8_t array[2] zig_nonstring; }; /* @Vector(2, i4) */
    \\struct vec_3_u24_4 { uint32_t array[3]; }; /* @Vector(3, u24) */
    \\struct vec_2_u8_5 { uint8_t array[2] zig_nonstring; }; /* @Vector(2, u8) */
    \\struct arr_9_u8_6 { uint8_t array[9] zig_nonstring; }; /* [9]u8 */
    \\struct arr_2_u4_7 { uint8_t array[2] zig_nonstring; }; /* [2]u4 */
    \\struct vec_8_bool_8 { bool array[8]; }; /* @Vector(8, bool) */
    \\struct vec_2_f16_9 { zig_f16 array[2]; }; /* @Vector(2, f16) */
    \\struct vec_32_bool_11 { bool array[32]; }; /* @Vector(32, bool) */
;

/// The line that `written` makes of `statement`, in a function with a local of each type.
fn line_after(arena: Allocator, statement: []const u8) ![]const u8 {
    const before = test_types ++
        \\
        \\static void f__1(struct vec_4_bool_1 const a0, uint8_t const a1) {
        \\ struct vec_4_bool_1 t1;
        \\ struct vec_2_u4_2 t2 zig_nonstring;
        \\ struct vec_2_i4_3 t3;
        \\ struct vec_3_u24_4 t4;
        \\ struct vec_2_u8_5 t5;
        \\ struct arr_9_u8_6 t6;
        \\ struct arr_2_u4_7 t7;
        \\ struct vec_8_bool_8 t8;
        \\ float t9;
        \\ uint8_t t10;
        \\ zig_u128 t11;
        \\ uint16_t t12;
        \\ struct vec_2_f16_9 t13;
        \\ bitpack__p_Flags_10 t14;
        \\ struct vec_32_bool_11 t15;
        \\
    ;
    const text = try std.mem.concat(arena, u8, &.{ before, statement, "\n}\n" });
    const after = try written(arena, text);
    try testing.expect(std.mem.startsWith(u8, after, before));
    try testing.expect(std.mem.endsWith(u8, after, "\n}\n"));
    return after[before.len .. after.len - "\n}\n".len];
}

fn expect_line(expected: []const u8, statement: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(expected, try line_after(arena_state.allocator(), statement));
}

test "written gives an integer the bits of each lane, the first lane lowest" {
    try expect_line("  t10 = (uint8_t)((((uint64_t)a0.array[0] >> 0) & (((uint64_t)1 << 1) - 1)) << 0" ++
        " | (((uint64_t)a0.array[1] >> 0) & (((uint64_t)1 << 1) - 1)) << 1" ++
        " | (((uint64_t)a0.array[2] >> 0) & (((uint64_t)1 << 1) - 1)) << 2" ++
        " | (((uint64_t)a0.array[3] >> 0) & (((uint64_t)1 << 1) - 1)) << 3);", "  memcpy(&t10, &a0, 1);");
}

test "written gives a packed struct the bits of the lanes, in its own type" {
    try expect_line(" t14 = (bitpack__p_Flags_10)((((uint64_t)t2.array[0] >> 0) & (((uint64_t)1 << 4) - 1)) << 0" ++
        " | (((uint64_t)t2.array[1] >> 0) & (((uint64_t)1 << 4) - 1)) << 4);", " memcpy(&t14, &t2, 1);");
}

test "written gives each lane its bits of an integer, and a signed lane its sign" {
    try expect_line(" t2 = (struct vec_2_u4_2){{(((uint64_t)a1 >> 0) & (((uint64_t)1 << 4) - 1)) << 0," ++
        " (((uint64_t)a1 >> 4) & (((uint64_t)1 << 4) - 1)) << 0}};", " memcpy(&t2, &a1, 1);");
    try expect_line(" t3 = (struct vec_2_i4_3){{(((((uint64_t)a1 >> 0) & (((uint64_t)1 << 4) - 1)) << 0) ^ ((uint64_t)1 << 3)) - ((uint64_t)1 << 3)," ++
        " (((((uint64_t)a1 >> 4) & (((uint64_t)1 << 4) - 1)) << 0) ^ ((uint64_t)1 << 3)) - ((uint64_t)1 << 3)}};", " memcpy(&t3, &a1, 1);");
}

test "written joins the parts of an item that two items of the operand hold" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const to_bytes = try line_after(arena_state.allocator(), " memcpy(&t6, &t4, 9);");
    try testing.expect(std.mem.startsWith(u8, to_bytes, " t6 = (struct arr_9_u8_6){{(((uint64_t)t4.array[0] >> 0) & (((uint64_t)1 << 8) - 1)) << 0, "));
    const to_items = try line_after(arena_state.allocator(), " memcpy(&t4, &t6, 9);");
    try testing.expect(std.mem.endsWith(u8, to_items, ", (((uint64_t)t6.array[6] >> 0) & (((uint64_t)1 << 8) - 1)) << 0" ++
        " | (((uint64_t)t6.array[7] >> 0) & (((uint64_t)1 << 8) - 1)) << 8 | (((uint64_t)t6.array[8] >> 0) & (((uint64_t)1 << 8) - 1)) << 16}};"));
    const to_word = try line_after(arena_state.allocator(), " memcpy(&t11, &t4, 16);");
    try testing.expect(std.mem.endsWith(u8, to_word, " | (((zig_u128)t4.array[2] >> 0) & (((zig_u128)1 << 24) - 1)) << 48);"));
}

test "written reads the type of a constant in the statement" {
    const constant = "(struct vec_2_u4_2){{UINT8_C(1), UINT8_C(2)}}";
    try expect_line(" t10 = (uint8_t)((((uint64_t)" ++ constant ++ ".array[0] >> 0) & (((uint64_t)1 << 4) - 1)) << 0" ++
        " | (((uint64_t)" ++ constant ++ ".array[1] >> 0) & (((uint64_t)1 << 4) - 1)) << 4);", " memcpy(&t10, &" ++ constant ++ ", 1);");
}

test "written puts a check before a cast that it cannot write" {
    for ([_][]const u8{ "memcpy(&t9, &t8, 1);", "memcpy(&t8, &t9, 1);", "memcpy(&t7, &t8, 1);", "memcpy(&t13, &t15, 4);", "memcpy(&t8, &__anon_5, 1);", "memcpy(&t6, &t8, 1);" }) |cast| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        try testing.expectEqualStrings(try std.mem.concat(arena, u8, &.{ "  ", refusal, cast }), try line_after(arena, try std.mem.concat(arena, u8, &.{ "  ", cast })));
    }
}

test "written leaves each other statement, and a file with no vector of narrow items" {
    for ([_][]const u8{
        " memcpy(&t12, &t5, 2);",
        " memcpy(&t5, &t12, 2);",
        " memcpy(&t9, &t11, 4);",
        " memcpy(&t7, &t10, 1);",
        " memcpy(&t12, (const char *)t8, sizeof(uint16_t));",
        " if (t1.len != 0) memcpy(t1.ptr, &t8, t1.len);",
        " t10 = f__2(&t8, &t1);",
    }) |statement| try expect_line(statement, statement);
    const plain = "\nstruct vec_2_u8_5 { uint8_t array[2]; }; /* @Vector(2, u8) */\nstatic void f(void) {\n memcpy(&t8, &t1, 1);\n}\n";
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(plain.ptr, (try written(arena_state.allocator(), plain)).ptr);
}
