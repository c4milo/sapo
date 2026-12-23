//! Rewrites a comparison of two pointers by their order into a comparison of their addresses
//! (decision 28). Zig orders two pointers by their addresses, and its check that the two slices
//! of a `@memcpy` do not overlap compares them so. C orders only two pointers into one object, and
//! CBMC compares the offsets of two pointers alone. So CBMC reports `same object violation`, and
//! the check fails for two arrays, which cannot overlap. CBMC gives each object an address of its
//! own, so a comparison of two addresses orders two objects and orders the offsets of one object.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");

/// The operators that order two values, each with the spaces that the C backend writes around
/// it. The spaces tell ` < ` from ` <= ` and from ` << `.
const operators = [_][]const u8{ " <= ", " >= ", " < ", " > " };

/// The text between the target of an assignment and its value.
const assignment = " = ";

/// The cast that gives the address of a pointer as an integer.
const address_cast = "(uintptr_t)";

/// Rewrites `statement` when it assigns a comparison of two pointers by their order, such as
/// `t8 = t13 >= t14;`, and returns null for each other statement. `pointers` names the locals and
/// the parameters of the function whose type is a pointer. An operand is a pointer when
/// `pointers` names it, or when it starts with a cast to a pointer type (design §3).
pub fn rewrite(arena: Allocator, statement: []const u8, pointers: []const []const u8) Allocator.Error!?[]const u8 {
    const comparison = read(statement) orelse return null;
    if (!is_pointer(comparison.left, pointers) and !is_pointer(comparison.right, pointers)) return null;
    return try std.mem.concat(arena, u8, &.{
        comparison.target,                    assignment,
        address_cast,                         try operand(arena, comparison.left),
        comparison.operator,                  address_cast,
        try operand(arena, comparison.right), ";",
    });
}

/// The name of the local that `statement` declares as a pointer to a function, or as a pointer to
/// such pointers, as `t8` for `uint32_t (**t8)(uint32_t);`. C writes the name inside the type there,
/// so `c_text.local_of_line` reads no local. A copy of a slice of function pointers compares two.
pub fn function_pointer(statement: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, statement, ");")) return null;
    const start = std.mem.indexOf(u8, statement, " (*") orelse return null;
    const end = std.mem.indexOfPos(u8, statement, start, ")(") orelse return null;
    if (std.mem.indexOfScalar(u8, statement[0..start], '=') != null) return null;
    const declarator = statement[start + " (*".len .. end];
    const name = declarator[if (std.mem.lastIndexOfScalar(u8, declarator, '*')) |last| last + 1 else 0..];
    return if (c_text.is_local_name(name)) name else null;
}

const Comparison = struct {
    target: []const u8,
    left: []const u8,
    operator: []const u8,
    right: []const u8,
};

/// Splits `<target> = <left> <operator> <right>;`, where the value holds one ordering operator
/// outside brackets and string literals, or returns null.
fn read(statement: []const u8) ?Comparison {
    if (!std.mem.endsWith(u8, statement, ";")) return null;
    const equals = std.mem.indexOf(u8, statement, assignment) orelse return null;
    const target = statement[0..equals];
    if (c_text.local_of_place(target) == null) return null;
    const value = statement[equals + assignment.len .. statement.len - 1];
    var found: ?Comparison = null;
    var nesting: c_text.Nesting = .{};
    for (value, 0..) |byte, index| {
        if (!nesting.outside(byte) or byte != ' ') continue;
        const operator = operator_at(value[index..]) orelse continue;
        if (found != null) return null;
        found = .{ .target = target, .left = value[0..index], .operator = operator, .right = value[index + operator.len ..] };
    }
    return found;
}

fn operator_at(text: []const u8) ?[]const u8 {
    for (operators) |operator| {
        if (std.mem.startsWith(u8, text, operator)) return operator;
    }
    return null;
}

/// Whether `text`, an operand, is a pointer: a name of `pointers`, or a cast to a pointer type,
/// as in `(void*)t11` and `((uint8_t const *)(t2 + 1))`. The brackets that start a cast hold its
/// type alone, so `((int8_t *)t3)[0]` is no pointer.
fn is_pointer(text: []const u8, pointers: []const []const u8) bool {
    const inner = without_brackets(text);
    for (pointers) |pointer| {
        if (std.mem.eql(u8, inner, pointer)) return true;
    }
    if (inner.len == 0 or inner[0] != '(') return false;
    const close = close_of_first(inner) orelse return false;
    return c_text.is_pointer_type(std.mem.trimEnd(u8, inner[1..close], " "));
}

/// `text` without the brackets that hold all of it, as `t2` for `((t2))`.
fn without_brackets(text: []const u8) []const u8 {
    var rest = text;
    while (rest.len >= 2 and rest[0] == '(' and close_of_first(rest) == rest.len - 1) rest = rest[1 .. rest.len - 1];
    return rest;
}

/// The index of the bracket that closes the bracket at index 0 of `text`, or null.
fn close_of_first(text: []const u8) ?usize {
    var depth: usize = 0;
    for (text, 0..) |byte, index| {
        switch (byte) {
            '(' => depth += 1,
            ')' => {
                depth -= 1;
                if (depth == 0) return index;
            },
            else => {},
        }
    }
    return null;
}

/// `text` as the operand of a cast: a name as it is, and each other operand in brackets.
fn operand(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    for (text) |byte| {
        if (!c_text.is_identifier_byte(byte)) return std.mem.concat(arena, u8, &.{ "(", text, ")" });
    }
    return text;
}

const testing = std.testing;

test "function_pointer reads the name inside the type of a pointer to a function" {
    try testing.expectEqualStrings("t8", function_pointer("uint32_t (**t8)(uint32_t);").?);
    try testing.expectEqualStrings("t12", function_pointer("uint32_t (*const *t12)(uint32_t, uint8_t *);").?);
    try testing.expectEqualStrings("t17", function_pointer("void (*t17)(void);").?);
    // A call through a pointer, a call of a function, a cast and another name declare no local.
    for ([_][]const u8{ "t9 = (*t17)(t4);", "(*t17)(t4);", "f_run__4((*t2), t3);", "t1 = t2 (*t3)(t4);", "uint32_t (*handler)(uint32_t);", "uint8_t *t5;" }) |other| {
        try testing.expectEqual(null, function_pointer(other));
    }
}

test "rewrite compares the addresses of two pointer locals or parameters" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pointers: []const []const u8 = &.{ "t13", "t14", "a0", "a1" };
    try testing.expectEqualStrings("t8 = (uintptr_t)t13 >= (uintptr_t)t14;", (try rewrite(arena, "t8 = t13 >= t14;", pointers)).?);
    try testing.expectEqualStrings("t0 = (uintptr_t)a0 > (uintptr_t)a1;", (try rewrite(arena, "t0 = a0 > a1;", pointers)).?);
    try testing.expectEqualStrings("t0 = (uintptr_t)a0 <= (uintptr_t)t13;", (try rewrite(arena, "t0 = a0 <= t13;", pointers)).?);
    try testing.expectEqualStrings("t0 = (uintptr_t)t14 < (uintptr_t)a1;", (try rewrite(arena, "t0 = t14 < a1;", pointers)).?);
    // An operator inside brackets is part of an operand.
    try testing.expectEqualStrings(
        "t8 = (uintptr_t)t13 >= (uintptr_t)((void*)(t5 > t6 ? t13 : t14));",
        (try rewrite(arena, "t8 = t13 >= (void*)(t5 > t6 ? t13 : t14);", pointers)).?,
    );
}

test "rewrite compares the address of a cast to a pointer type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The check of a `@memcpy` from a string literal, as debug.panicExtra writes it.
    const anon = "((struct arr_15s116_u8_929 const *)&__anon_4230)";
    try testing.expectEqualStrings(
        "t7 = (uintptr_t)t2 >= (uintptr_t)(((uint8_t const *)((uint8_t const *)" ++ anon ++ " + (uintptr_t)15ul)));",
        (try rewrite(arena, "t7 = t2 >= ((uint8_t const *)((uint8_t const *)" ++ anon ++ " + (uintptr_t)15ul));", &.{})).?,
    );
    try testing.expectEqualStrings(
        "t12 = (uintptr_t)((void*)((" ++ anon ++ "))) >= (uintptr_t)((void*)t11);",
        (try rewrite(arena, "t12 = (void*)((" ++ anon ++ ")) >= (void*)t11;", &.{})).?,
    );
}

test "rewrite leaves each other statement" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pointers: []const []const u8 = &.{ "t13", "t14" };
    // Integers, an equality, an assignment, a shift, a field through a pointer, two operators, a
    // target that is no local, and an element through a cast.
    for ([_][]const u8{
        "t8 = t5 <= t9;",               "t5 = t4 < (uintptr_t)1ul;",
        "t3 = t6 > UINT64_C(255);",     "t8 = t13 == t14;",
        "t13 = t14;",                   "t3 = t6 << t7;",
        "t3 = t1->len > t2->len;",      "t8 = t13 >= t14 >= t15;",
        "(*t1) = t13 >= t14;",          "t8 = t13 >= t14",
        "t8 = (uintptr_t)t13 >= t5;",   "t8 = \"t13 >= t14\";",
        "if (t8) {",                    "zig_block_4:;",
        "t8 = ((int8_t *)t3)[0] < t5;",
    }) |statement| try testing.expectEqual(null, try rewrite(arena, statement, pointers));
}
