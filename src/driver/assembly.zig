//! Inline assembly in the C of a proof build (decision 9). CBMC runs no assembly: it gives each
//! output of an `__asm` statement any value, and reports nothing. So the driver writes C in place
//! of the one form it can model, and a failed property in place of each other form. A proof that
//! reaches assembly Sapo cannot model then fails, and the report names the Zig line of the `asm`.
//!
//! The form Sapo models is a barrier: an empty template, and each output tied to an input, as in
//! `__asm("": [ret]"=x"(t39): [block]"0"(t9));`. Code writes it to keep the optimizer from moving
//! a value across it. It copies each input to the output it is tied to, so the driver writes the
//! copies. An empty template with no output changes no value, and stays as it is.
//!
//! Zig's C backend writes each `asm` on one line: `__asm`, ` volatile` when it is volatile, then
//! `(<template>: <outputs>: <inputs>: <clobbers>);`. An operand is `[name]"constraint"(value)`,
//! with the name left out when Zig's is `_`, and an output's constraint starts with `=`.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The check name of a failed property at assembly that Sapo cannot model.
pub const assembly_check = "assembly";
/// The message of that property.
pub const assembly_message = "inline assembly that Sapo cannot model";

/// The most sections of an `asm` statement: the template, the outputs, the inputs and the
/// clobbers. A statement may end after any of them.
const sections_max = 4;

const Operand = struct {
    name: ?[]const u8,
    constraint: []const u8,
    value: []const u8,
};

/// The C that replaces `statement`, with leading spaces removed, when it is an `asm` statement
/// that changes a value; null for any other statement. `column` is the Zig column of the `asm`, or
/// 0 when unknown.
pub fn rewrite(arena: Allocator, statement: []const u8, column: u32) !?[]const u8 {
    const body = asm_body(statement) orelse return null;
    const sections = try split_top_level(arena, body, ':');
    if (sections.len > sections_max) return try unmodeled(arena, column);
    if (!std.mem.eql(u8, trim(sections[0]), "\"\"")) return try unmodeled(arena, column);
    const outputs = try section_operands(arena, sections, 1) orelse return try unmodeled(arena, column);
    if (outputs.len == 0) return null;
    const inputs = try section_operands(arena, sections, 2) orelse return try unmodeled(arena, column);
    var copies: std.ArrayList(u8) = .empty;
    for (outputs, 0..) |output, index| {
        const input = tied_input(inputs, output, index) orelse return try unmodeled(arena, column);
        if (copies.items.len > 0) try copies.append(arena, ' ');
        try copies.print(arena, "{s} = {s};", .{ output.value, input.value });
    }
    return copies.items;
}

fn unmodeled(arena: Allocator, column: u32) ![]const u8 {
    return std.fmt.allocPrint(arena, "__CPROVER_assert(0, \"{s}|{d}|{s}\"); __CPROVER_assume(0);", .{ assembly_check, column, assembly_message });
}

/// The text between `__asm(` or `__asm volatile(` and the `);` that ends `statement`.
fn asm_body(statement: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, statement, ");")) return null;
    inline for (.{ "__asm(", "__asm volatile(" }) |prefix| {
        if (std.mem.startsWith(u8, statement, prefix)) return statement[prefix.len .. statement.len - ");".len];
    }
    return null;
}

/// The operands of section `index`, none when the statement ends before it, or null when one of
/// them has another form.
fn section_operands(arena: Allocator, sections: []const []const u8, index: usize) !?[]const Operand {
    if (index >= sections.len or trim(sections[index]).len == 0) return &.{};
    const pieces = try split_top_level(arena, sections[index], ',');
    const result = try arena.alloc(Operand, pieces.len);
    for (pieces, result) |piece, *operand| operand.* = parse_operand(trim(piece)) orelse return null;
    return result;
}

/// `[name]"constraint"(value)`, the name optional. A constraint holds no quote and no backslash.
fn parse_operand(text: []const u8) ?Operand {
    var rest = text;
    var name: ?[]const u8 = null;
    if (std.mem.startsWith(u8, rest, "[")) {
        const close = std.mem.indexOfScalar(u8, rest, ']') orelse return null;
        name = rest[1..close];
        rest = rest[close + 1 ..];
    }
    if (!std.mem.startsWith(u8, rest, "\"")) return null;
    const close = std.mem.indexOfScalarPos(u8, rest, 1, '"') orelse return null;
    const constraint = rest[1..close];
    rest = rest[close + 1 ..];
    if (rest.len < 2 or rest[0] != '(' or rest[rest.len - 1] != ')') return null;
    return .{ .name = name, .constraint = constraint, .value = rest[1 .. rest.len - 1] };
}

/// The input tied to `output`, the output at `index`: its constraint is the index in digits, or
/// the output's name in brackets.
fn tied_input(inputs: []const Operand, output: Operand, index: usize) ?Operand {
    for (inputs) |input| {
        const tied_by_index = if (std.fmt.parseInt(usize, input.constraint, 10)) |tied| tied == index else |_| false;
        const tied_by_name = if (output.name) |name|
            input.constraint.len == name.len + 2 and input.constraint[0] == '[' and
                std.mem.eql(u8, input.constraint[1 .. name.len + 1], name) and input.constraint[name.len + 1] == ']'
        else
            false;
        if (tied_by_index or tied_by_name) return input;
    }
    return null;
}

/// The pieces of `text` between each `separator` outside a string literal and outside brackets.
fn split_top_level(arena: Allocator, text: []const u8, separator: u8) ![]const []const u8 {
    var pieces: std.ArrayList([]const u8) = .empty;
    var depth: usize = 0;
    var in_string = false;
    var start: usize = 0;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        const byte = text[index];
        if (in_string) {
            if (byte == '\\') index += 1 else if (byte == '"') in_string = false;
            continue;
        }
        switch (byte) {
            '"' => in_string = true,
            '(', '[' => depth += 1,
            ')', ']' => depth -|= 1,
            else => if (byte == separator and depth == 0) {
                try pieces.append(arena, text[start..index]);
                start = index + 1;
            },
        }
    }
    try pieces.append(arena, text[start..]);
    return pieces.items;
}

fn trim(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, " ");
}

// Tests.

const testing = std.testing;

fn rewrite_for_test(arena_state: *std.heap.ArenaAllocator, statement: []const u8) !?[]const u8 {
    return rewrite(arena_state.allocator(), statement, 9);
}

test "a barrier with its output tied by index becomes a copy" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings("t39 = t9;", (try rewrite_for_test(&arena_state, "__asm(\"\": [ret]\"=x\"(t39): [block]\"0\"(t9));")).?);
    try testing.expectEqualStrings("t4 = t2;", (try rewrite_for_test(&arena_state, "__asm volatile(\"\": \"=w\"(t4): \"0\"(t2):);")).?);
}

test "a barrier with its outputs tied by name becomes copies, in the order of the outputs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "t1 = t5; t2 = f(t6, t7);",
        (try rewrite_for_test(&arena_state, "__asm(\"\": [a]\"=r\"(t1), [b]\"=r\"(t2): [y]\"[b]\"(f(t6, t7)), [x]\"[a]\"(t5): \"memory\");")).?,
    );
}

test "an empty template with no output stays as it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "__asm volatile(\"\": : : \"memory\");"));
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "__asm(\"\");"));
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "t2 = t1;"));
}

test "an instruction, or an output tied to no input, becomes a failed property" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const failed = "__CPROVER_assert(0, \"assembly|9|inline assembly that Sapo cannot model\"); __CPROVER_assume(0);";
    try testing.expectEqualStrings(failed, (try rewrite_for_test(&arena_state, "__asm(\"vpshufb %[i], %[t], %[r]\": [r]\"=v\"(t3): [t]\"v\"(t1), [i]\"v\"(t2):);")).?);
    try testing.expectEqualStrings(failed, (try rewrite_for_test(&arena_state, "__asm(\"\": [ret]\"=x\"(t3): [block]\"x\"(t1):);")).?);
    try testing.expectEqualStrings(failed, (try rewrite_for_test(&arena_state, "__asm volatile(\"rdtsc\":::);")).?);
    try testing.expectEqualStrings(failed, (try rewrite_for_test(&arena_state, "__asm(\"nop\");")).?);
}

test "a separator inside a template or a value does not split a section" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const pieces = try split_top_level(arena_state.allocator(), "\"a:b\\\":c\": \"=r\"(t[1]): \"0\"(g(1, 2))", ':');
    try testing.expectEqual(3, pieces.len);
    try testing.expectEqualStrings("\"a:b\\\":c\"", pieces[0]);
}
