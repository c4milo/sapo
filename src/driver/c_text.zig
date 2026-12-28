//! Reads one C function, and the statements of its lines, from the C that the Zig compiler writes
//! (design §3). Loop invariants need it: the driver finds what a loop writes, and checks that the
//! `holds` of an invariant writes only its own locals (decision 21).

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text_marks = @import("c_text_marks.zig");
const c_text_alignment = @import("c_text_alignment.zig");

/// A C function: its definition line and the lines of its body.
pub const Function = struct {
    name: []const u8,
    /// The line that opens the definition: `static uint64_t f__341(uint32_t const a0) {`.
    definition: []const u8,
    /// The lines between the definition and the `}` that ends it.
    lines: []const []const u8,
};

/// A parameter or a local of a C function. The type has no top-level `const`.
pub const Variable = struct {
    name: []const u8,
    type_name: []const u8,
};

/// The definition of `name` in `c_text`. The C backend writes it at the left margin, with the
/// name, its parameters and `{` on one line, and ends the body with a line that holds `}`.
pub fn find(arena: Allocator, c_text: []const u8, name: []const u8) Allocator.Error!?Function {
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (!is_definition(line, name)) continue;
        var body: std.ArrayList([]const u8) = .empty;
        while (lines.next()) |inner| {
            if (std.mem.eql(u8, inner, "}")) return .{ .name = name, .definition = line, .lines = body.items };
            try body.append(arena, try c_text_marks.without_marks(arena, inner));
        }
        return null;
    }
    return null;
}

fn is_definition(line: []const u8, name: []const u8) bool {
    if (line.len == 0 or line[0] == ' ' or line[0] == '#') return false;
    if (!std.mem.endsWith(u8, line, ") {")) return false;
    var start: usize = 0;
    while (std.mem.indexOfPos(u8, line, start, name)) |at| : (start = at + 1) {
        const before_ok = at > 0 and (line[at - 1] == ' ' or line[at - 1] == '*');
        const after = at + name.len;
        if (before_ok and after < line.len and line[after] == '(') return true;
    }
    return false;
}

/// The parameters of a definition line, in order.
pub fn parameters(arena: Allocator, function: Function) Allocator.Error![]const Variable {
    const open = std.mem.indexOf(u8, function.definition, function.name).? + function.name.len;
    const close = std.mem.lastIndexOfScalar(u8, function.definition, ')').?;
    const list = function.definition[open + 1 .. close];
    if (list.len == 0 or std.mem.eql(u8, list, "void")) return &.{};
    var variables: std.ArrayList(Variable) = .empty;
    var parts = Splitter{ .text = list, .separator = ',' };
    while (parts.next()) |part| {
        if (variable_of(without_attributes(std.mem.trim(u8, part, " ")))) |variable| try variables.append(arena, variable);
    }
    return variables.items;
}

/// The locals that the body declares: lines of one statement, such as ` uint8_t *t10 zig_nonstring;`,
/// whose name is `t` and a number.
pub fn locals(arena: Allocator, function: Function) Allocator.Error![]const Variable {
    var variables: std.ArrayList(Variable) = .empty;
    for (function.lines) |line| {
        if (local_of_line(line)) |variable| try variables.append(arena, variable);
    }
    return variables.items;
}

/// The local that `line` declares, as ` uint8_t *t10 zig_nonstring;` and ` uint32_t zig_align(64) t0;`
/// do, or null. ` return t3;` declares no local.
pub fn local_of_line(line: []const u8) ?Variable {
    if (line.len < 2 or line[0] != ' ' or line[1] == ' ' or !std.mem.endsWith(u8, line, ";")) return null;
    if (std.mem.startsWith(u8, line, " return ")) return null;
    if (std.mem.indexOfAny(u8, line, "=\"") != null) return null;
    const variable = variable_of(without_attributes(std.mem.trim(u8, line[0 .. line.len - 1], " "))) orelse return null;
    return if (is_local_name(variable.name) and std.mem.indexOfScalar(u8, variable.type_name, '(') == null) variable else null;
}

/// Whether `type_name`, a type of `Variable`, is a pointer type.
pub fn is_pointer_type(type_name: []const u8) bool {
    return std.mem.endsWith(u8, type_name, "*");
}

/// `text` without the attributes of zig.h after the name, such as `zig_nonstring`.
fn without_attributes(text: []const u8) []const u8 {
    var rest = text;
    while (std.mem.lastIndexOfScalar(u8, rest, ' ')) |space| {
        if (!std.mem.startsWith(u8, rest[space + 1 ..], "zig_")) break;
        rest = rest[0..space];
    }
    return rest;
}

/// The name and the type of `uint8_t *const a0`: the last identifier, and the text before it
/// without its alignment and its top-level `const`.
fn variable_of(text: []const u8) ?Variable {
    var start = text.len;
    while (start > 0 and is_identifier_byte(text[start - 1])) start -= 1;
    if (start == text.len or start == 0) return null;
    var type_name = c_text_alignment.without_alignment(std.mem.trimEnd(u8, text[0..start], " "));
    if (std.mem.endsWith(u8, type_name, "const")) type_name = std.mem.trimEnd(u8, type_name[0 .. type_name.len - "const".len], " ");
    return .{ .name = text[start..], .type_name = type_name };
}

/// Whether `name` has the form of a local that the C backend declares: `t` and a number.
pub fn is_local_name(name: []const u8) bool {
    if (name.len < 2 or name[0] != 't') return false;
    for (name[1..]) |byte| {
        if (!std.ascii.isDigit(byte)) return false;
    }
    return true;
}

/// Whether `name` has the form of a parameter that the C backend names: `a` and a number.
pub fn is_parameter_name(name: []const u8) bool {
    if (name.len < 2 or name[0] != 'a') return false;
    for (name[1..]) |byte| {
        if (!std.ascii.isDigit(byte)) return false;
    }
    return true;
}

pub fn is_identifier_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

/// The variable of `variables` named `name`, or null.
pub fn variable_named(variables: []const Variable, name: []const u8) ?Variable {
    for (variables) |variable| {
        if (std.mem.eql(u8, variable.name, name)) return variable;
    }
    return null;
}

/// Whether a line holds no statement: a `#line`, a comment, a brace, or an empty line.
pub fn is_statement(line: []const u8) bool {
    const text = std.mem.trim(u8, line, " ");
    if (text.len == 0 or text[0] == '#') return false;
    if (std.mem.startsWith(u8, text, "/*") and std.mem.endsWith(u8, text, "*/")) return false;
    return !std.mem.eql(u8, text, "{") and !std.mem.eql(u8, text, "}");
}

/// Splits text at `separator` outside parentheses, brackets and string literals.
pub const Splitter = struct {
    text: []const u8,
    separator: u8,
    start: usize = 0,

    pub fn next(splitter: *Splitter) ?[]const u8 {
        if (splitter.start > splitter.text.len) return null;
        var nesting: Nesting = .{};
        var index = splitter.start;
        while (index < splitter.text.len) : (index += 1) {
            const byte = splitter.text[index];
            if (nesting.outside(byte) and byte == splitter.separator) break;
        }
        const part = splitter.text[splitter.start..index];
        splitter.start = index + 1;
        return part;
    }
};

/// Follows the brackets and the string literals of C text, one byte at a time.
pub const Nesting = struct {
    depth: usize = 0,
    in_string: bool = false,
    escaped: bool = false,

    /// Takes the next byte, and returns whether it is outside each string literal and bracket,
    /// and is no bracket or quote itself.
    pub fn outside(nesting: *Nesting, byte: u8) bool {
        if (nesting.in_string) {
            if (nesting.escaped) {
                nesting.escaped = false;
            } else if (byte == '\\') {
                nesting.escaped = true;
            } else if (byte == '"') {
                nesting.in_string = false;
            }
            return false;
        }
        switch (byte) {
            '"' => nesting.in_string = true,
            '(', '[' => nesting.depth += 1,
            ')', ']' => nesting.depth -|= 1,
            else => return nesting.depth == 0,
        }
        return false;
    }
};

/// The target of a statement's assignment, `t6.f0` in `t6.f0 = t4;`, or null when the statement
/// assigns nothing. `==`, `<=`, `>=` and `!=` are no assignment.
pub fn assignment_target(statement: []const u8) ?[]const u8 {
    var nesting: Nesting = .{};
    for (statement, 0..) |byte, index| {
        if (!nesting.outside(byte) or byte != '=') continue;
        if (is_assignment_at(statement, index)) return std.mem.trim(u8, statement[0..index], " ");
    }
    return null;
}

fn is_assignment_at(statement: []const u8, index: usize) bool {
    if (index + 1 < statement.len and statement[index + 1] == '=') return false;
    if (index == 0) return true;
    return std.mem.indexOfScalar(u8, "=<>!", statement[index - 1]) == null;
}

/// The local that `place` names, when `place` is the local or a part of it: `t6`, `t6.f0` or
/// `t2.array[t4]`. A place through a pointer, such as `t1->len` or `(*t2)`, names no local.
pub fn local_of_place(place: []const u8) ?[]const u8 {
    var end: usize = 0;
    while (end < place.len and is_identifier_byte(place[end])) end += 1;
    const name = place[0..end];
    if (!is_local_name(name)) return null;
    var rest = place[end..];
    while (rest.len > 0) rest = rest[accessor_len(rest) orelse return null ..];
    return name;
}

/// The local pointer that `place` writes through, when `place` is the memory behind it or a part
/// of that memory: `t1` for `(*t1)`, `(*t1).f0` or `t1->len`.
pub fn pointer_of_place(place: []const u8) ?[]const u8 {
    const star = std.mem.startsWith(u8, place, "(*");
    const start: usize = if (star) 2 else 0;
    const end = identifier_end(place, start);
    if (!is_local_name(place[start..end])) return null;
    const after = if (star) after_parenthesis(place[end..]) else after_field(place[end..]);
    var rest = after orelse return null;
    while (rest.len > 0) rest = rest[accessor_len(rest) orelse return null ..];
    return place[start..end];
}

fn identifier_end(text: []const u8, start: usize) usize {
    var end = start;
    while (end < text.len and is_identifier_byte(text[end])) end += 1;
    return end;
}

/// The text after the `)` that starts `text`, or null.
fn after_parenthesis(text: []const u8) ?[]const u8 {
    return if (std.mem.startsWith(u8, text, ")")) text[1..] else null;
}

/// The text after the `->len` that starts `text`, or null.
fn after_field(text: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, "->")) return null;
    const end = identifier_end(text, 2);
    return if (end == 2) null else text[end..];
}

/// The length of the accessor that starts `rest`, `.f0` or `.array[t4]`, or null for another
/// one, such as `->len` or `[0]`.
fn accessor_len(rest: []const u8) ?usize {
    if (std.mem.startsWith(u8, rest, ".array[")) {
        const close = std.mem.indexOfScalar(u8, rest, ']') orelse return null;
        return close + 1;
    }
    if (rest[0] != '.') return null;
    var field_end: usize = 1;
    while (field_end < rest.len and is_identifier_byte(rest[field_end])) field_end += 1;
    return if (field_end == 1) null else field_end;
}

/// The places whose address `statement` takes, `t6.f0` for `&t6.f0`, each up to the next `,`,
/// `)` or `;` outside brackets.
pub const AddressIterator = struct {
    statement: []const u8,
    index: usize = 0,

    pub fn next(iterator: *AddressIterator) ?[]const u8 {
        const text = iterator.statement;
        while (std.mem.indexOfScalarPos(u8, text, iterator.index, '&')) |at| {
            iterator.index = at + 1;
            if (at + 1 < text.len and text[at + 1] == '&') {
                iterator.index = at + 2;
                continue;
            }
            var end = at + 1;
            var depth: usize = 0;
            while (end < text.len) : (end += 1) {
                const byte = text[end];
                if (byte == '[') depth += 1 else if (byte == ']') depth -|= 1;
                if (depth == 0 and (byte == ',' or byte == ')' or byte == ';' or byte == ' ')) break;
            }
            return text[at + 1 .. end];
        }
        return null;
    }
};

/// A call in a statement: the name before `(`, and the text of its arguments.
pub const Call = struct { name: []const u8, arguments: []const u8 };

/// The calls of a statement, in order, with the casts and the keywords left out.
pub const CallIterator = struct {
    statement: []const u8,
    index: usize = 0,

    pub fn next(iterator: *CallIterator) ?Call {
        const text = iterator.statement;
        while (iterator.index < text.len) {
            const open = iterator.index;
            iterator.index += 1;
            if (text[open] == '"') {
                iterator.index = string_end(text, open);
                continue;
            }
            if (text[open] != '(') continue;
            var start = open;
            while (start > 0 and is_identifier_byte(text[start - 1])) start -= 1;
            const name = text[start..open];
            if (name.len == 0 or is_keyword(name)) continue;
            const close = closing_parenthesis(text, open) orelse return null;
            return .{ .name = name, .arguments = text[open + 1 .. close] };
        }
        return null;
    }
};

/// The index after the string literal that starts at `open`.
fn string_end(text: []const u8, open: usize) usize {
    var index = open + 1;
    while (index < text.len) : (index += 1) {
        if (text[index] == '\\') {
            index += 1;
        } else if (text[index] == '"') {
            return index + 1;
        }
    }
    return text.len;
}

fn is_keyword(name: []const u8) bool {
    const keywords = [_][]const u8{ "if", "while", "for", "switch", "return", "sizeof" };
    for (keywords) |keyword| {
        if (std.mem.eql(u8, name, keyword)) return true;
    }
    return false;
}

fn closing_parenthesis(text: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    var index = open;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '"') {
            index = string_end(text, index);
            continue;
        }
        if (byte == '(') depth += 1;
        if (byte == ')') {
            depth -= 1;
            if (depth == 0) return index;
        }
        index += 1;
    }
    return null;
}

/// The name of the C function that `line` starts to define, or null. The C backend writes a
/// definition at the start of a line, and ends the line with `) {`.
pub fn function_name(line: []const u8) ?[]const u8 {
    if (line.len == 0 or !std.mem.endsWith(u8, line, ") {")) return null;
    switch (line[0]) {
        ' ', '\t', '#', '/', '}', '{' => return null,
        else => {},
    }
    const open = std.mem.indexOfScalar(u8, line, '(') orelse return null;
    var start = open;
    while (start > 0 and (std.ascii.isAlphanumeric(line[start - 1]) or line[start - 1] == '_')) start -= 1;
    if (start == open) return null;
    return line[start..open];
}

// Tests.

const testing = std.testing;

const sample =
    \\static uint64_t f__34(uint32_t a0);
    \\static uint64_t f__341(uint32_t const a0, struct slice_u8_1 const *const a1, uint8_t *const a2 zig_nonstring) {
    \\ uint64_t t0;
    \\ uint8_t *t10 zig_nonstring;
    \\ struct tuple_2_u64_u1_2 zig_align(64) t6;
    \\#line 4 "/w/p.zig"
    \\ t0 = UINT64_C(0);
    \\ /* dbg_var_ptr:total */
    \\ t6.f1 = zig_addo_u64(&t6.f0, t0, (uint64_t)a0, UINT8_C(64));
    \\}
    \\static uint64_t f__3410(void) {
    \\ return 0;
    \\}
;

test "find reads a definition and its body, not a declaration or a longer name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const function = (try find(arena, sample, "f__341")).?;
    try testing.expectEqual(7, function.lines.len);
    try testing.expectEqualStrings(" uint64_t t0;", function.lines[0]);
    const empty = (try find(arena, sample, "f__3410")).?;
    try testing.expectEqual(1, empty.lines.len);
    try testing.expectEqual(null, try find(arena, sample, "f__34"));
}

test "parameters and locals give each name with its type, without the top-level const" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const function = (try find(arena, sample, "f__341")).?;
    const found = try parameters(arena, function);
    try testing.expectEqual(3, found.len);
    try testing.expectEqualStrings("a0", found[0].name);
    try testing.expectEqualStrings("uint32_t", found[0].type_name);
    try testing.expectEqualStrings("struct slice_u8_1 const *", found[1].type_name);
    try testing.expectEqualStrings("a2", found[2].name);
    try testing.expectEqualStrings("uint8_t *", found[2].type_name);
    const declared = try locals(arena, function);
    try testing.expectEqual(3, declared.len);
    try testing.expectEqualStrings("t10", declared[1].name);
    try testing.expectEqualStrings("uint8_t *", declared[1].type_name);
    try testing.expectEqualStrings("struct tuple_2_u64_u1_2", declared[2].type_name);
    for (found, [_]bool{ false, true, true }) |parameter, pointer| try testing.expectEqual(pointer, is_pointer_type(parameter.type_name));
    try testing.expect(!is_pointer_type(declared[0].type_name));
    for ([_][]const u8{ " return t3;", " (void)t3;" }) |line| try testing.expectEqual(null, local_of_line(line));
    try testing.expectEqual(0, (try parameters(arena, (try find(arena, sample, "f__3410")).?)).len);
}

test "assignment_target finds the place an assignment writes, and no comparison" {
    try testing.expectEqualStrings("t6.f1", assignment_target("t6.f1 = zig_addo_u64(&t6.f0, t4, t5)").?);
    try testing.expectEqualStrings("(*t2)", assignment_target(" (*t2) = t3").?);
    try testing.expectEqual(null, assignment_target("t3 == t4"));
    try testing.expectEqual(null, assignment_target("__CPROVER_assert(t3 <= t4, \"a = b\")"));
    try testing.expectEqual(null, assignment_target("zig_f(t3 != t4, t5 >= t6)"));
}

test "local_of_place names a local and its parts, and not memory behind a pointer" {
    try testing.expectEqualStrings("t6", local_of_place("t6").?);
    try testing.expectEqualStrings("t6", local_of_place("t6.f0").?);
    try testing.expectEqualStrings("t2", local_of_place("t2.array[t4].f1").?);
    try testing.expectEqual(null, local_of_place("t1->len"));
    try testing.expectEqual(null, local_of_place("t1[0]"));
    try testing.expectEqual(null, local_of_place("(*t2)"));
    try testing.expectEqual(null, local_of_place("a0"));
    try testing.expectEqual(null, local_of_place("lib_count__12"));
}

test "pointer_of_place names the local pointer of memory behind it, and nothing else" {
    try testing.expectEqualStrings("t1", pointer_of_place("(*t1)").?);
    try testing.expectEqualStrings("t1", pointer_of_place("(*t1).f0.array[t4]").?);
    try testing.expectEqualStrings("t1", pointer_of_place("t1->len").?);
    try testing.expectEqualStrings("t1", pointer_of_place("t1->ptr.f1").?);
    try testing.expectEqual(null, pointer_of_place("t1"));
    try testing.expectEqual(null, pointer_of_place("t1->"));
    try testing.expectEqual(null, pointer_of_place("t1[0]"));
    try testing.expectEqual(null, pointer_of_place("(*t1)[0]"));
    try testing.expectEqual(null, pointer_of_place("(*a0)"));
    try testing.expectEqual(null, pointer_of_place("(*t1.f0)"));
    try testing.expectEqual(null, pointer_of_place("lib_count__12->len"));
}

test "the iterators give each address, each call, and each statement outside strings" {
    var addresses: AddressIterator = .{ .statement = "t1 = zig_f(&t6.f0, &t2.array[t4, t5], t3 && t4, &t1->len)" };
    try testing.expectEqualStrings("t6.f0", addresses.next().?);
    try testing.expectEqualStrings("t2.array[t4, t5]", addresses.next().?);
    try testing.expectEqualStrings("t1->len", addresses.next().?);
    try testing.expectEqual(null, addresses.next());
    var calls: CallIterator = .{ .statement = "if (t3) t5 = zig_f(g__1(t2), (uint8_t)t4, sizeof(t5))" };
    const first = calls.next().?;
    try testing.expectEqualStrings("zig_f", first.name);
    try testing.expectEqualStrings("g__1(t2), (uint8_t)t4, sizeof(t5)", first.arguments);
    try testing.expectEqualStrings("g__1", calls.next().?.name);
    try testing.expectEqual(null, calls.next());
    var quoted: CallIterator = .{ .statement = "__CPROVER_assert(t7, \"x(c) \\\" y(d)\")" };
    try testing.expectEqualStrings("__CPROVER_assert", quoted.next().?.name);
    try testing.expectEqual(null, quoted.next());
    var statements: Splitter = .{ .text = "__CPROVER_assert(0, \"a; b\"); __CPROVER_assume(0);", .separator = ';' };
    try testing.expectEqualStrings("__CPROVER_assert(0, \"a; b\")", statements.next().?);
    try testing.expectEqualStrings(" __CPROVER_assume(0)", statements.next().?);
    try testing.expectEqualStrings("", statements.next().?);
    try testing.expectEqual(null, statements.next());
}

test "function_name reads a definition and nothing else" {
    try testing.expectEqualStrings("basic_twice__932", function_name("static uint32_t basic_twice__932(uint32_t const a0) {").?);
    try testing.expectEqualStrings("lines_entry__214", function_name("uint32_t lines_entry__214(uint32_t const a0) {").?);
    try testing.expectEqual(null, function_name("zig_extern void sapo_proof_a(void);"));
    try testing.expectEqual(null, function_name(" if (t2) {"));
    try testing.expectEqual(null, function_name("struct slice_u8_51 {"));
}
