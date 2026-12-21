//! The places of a C statement that the marks of undefined bytes read and write (decision 58),
//! and their types. A place is a local or a parameter, the memory behind a pointer, or a part of
//! one of them, as the C backend writes them: `t3`, `t0.array[t2]`, `(*t6)`, `t5->len`,
//! `t25.ptr[t14]` and `(*(&(((T *)&g))->len))` (design §3).

const std = @import("std");
const c_reader = @import("c_text.zig");
const undefined_types = @import("undefined_types.zig");
const Types = undefined_types.Types;

/// The most places that one statement reads. A statement past it keeps the checks of its first
/// places.
pub const reads_max = 64;
/// The most nested parentheses and accessors that one place holds.
const depth_max = 32;

/// The names that a function's statements read and write places through.
pub const Scope = struct {
    types: *const Types,
    /// The parameters and the locals of the function.
    variables: []const c_reader.Variable,
    /// The scalar locals whose address the function takes. Only such a local can hold a mark:
    /// the marks of another one stay clear.
    tracked: []const []const u8,

    fn is_tracked(scope: Scope, name: []const u8) bool {
        for (scope.tracked) |candidate| {
            if (std.mem.eql(u8, candidate, name)) return true;
        }
        return false;
    }
};

/// A place of a statement.
pub const Place = struct {
    start: usize,
    end: usize,
    /// The C type of the place, or null when the reader cannot tell it.
    type_name: ?[]const u8,
    /// Whether the place is memory behind a pointer.
    memory: bool,
    /// Whether the place is a part of a local or a parameter: one of its fields or elements.
    part: bool,
    /// The local or the parameter that the place starts at, or null.
    base: ?[]const u8,
    /// Whether the place is another place in parentheses.
    wrapped: bool = false,

    pub fn text(place: Place, statement: []const u8) []const u8 {
        return statement[place.start..place.end];
    }
};

/// A place or a value that a parse gives, before it knows whether it reads the place.
const Parsed = struct {
    end: usize,
    type_name: ?[]const u8,
    /// Whether the type is the type of one element of an array field that no index chose yet.
    element: bool = false,
    /// Whether the text names storage, and not only a value such as a cast.
    storage: bool,
    memory: bool = false,
    part: bool = false,
    base: ?[]const u8 = null,
    /// Whether the value is the address of the place that the other fields describe: `&t0.a`.
    address: bool = false,
    /// Whether the text is a place in parentheses, `(t3)`, whose inner place the reader reads.
    wrapped: bool = false,
};

/// The places of `statement` that it reads as a scalar and that can hold a mark: each one that is
/// not after `&`, not called, not inside `sizeof`, and not `skip`, the place that the statement
/// writes. A read of a pointer is no read here: CBMC's pointer checks fail at a use of a pointer
/// that is undefined.
pub fn reads(scope: Scope, statement: []const u8, skip: ?Place, out: *[reads_max]Place) []const Place {
    var count: usize = 0;
    var index: usize = 0;
    while (index < statement.len and count < reads_max) {
        const at = index;
        index = skipped_end(statement, at) orelse at + 1;
        if (index != at + 1) continue;
        const found = place_at(scope, statement, at) orelse continue;
        if (!is_read(scope, statement, found, skip)) continue;
        out[count] = found;
        count += 1;
    }
    return out[0..count];
}

/// The end of the text at `at` that holds no read: a string literal, or `sizeof(...)`, or null.
fn skipped_end(statement: []const u8, at: usize) ?usize {
    if (statement[at] == '"') return string_end(statement, at);
    if (std.mem.startsWith(u8, statement[at..], "sizeof(")) return closing(statement, at + "sizeof".len, '(', ')') orelse statement.len;
    return null;
}

/// Whether `place` is a read of a scalar that can hold a mark, and not `skip`, the place that
/// the statement writes.
fn is_read(scope: Scope, statement: []const u8, place: Place, skip: ?Place) bool {
    if (place.wrapped or is_same(place, skip)) return false;
    if (place.start > 0 and statement[place.start - 1] == '&') return false;
    if (place.end < statement.len and statement[place.end] == '(') return false;
    const type_name = place.type_name orelse return false;
    if (is_pointer(type_name) or !scope.types.is_scalar(type_name)) return false;
    if (place.memory or place.part) return true;
    const base = place.base orelse return false;
    return c_reader.is_local_name(base) and scope.is_tracked(base);
}

fn is_same(place: Place, other: ?Place) bool {
    const known = other orelse return false;
    return known.start == place.start and known.end == place.end;
}

/// Whether a value of `type_name` is a pointer, a function's address among them.
pub fn is_pointer(type_name: []const u8) bool {
    return std.mem.endsWith(u8, std.mem.trimEnd(u8, type_name, " "), "*") or std.mem.indexOfScalar(u8, type_name, '(') != null or
        std.mem.endsWith(u8, type_name, "*const");
}

/// The place that starts at `start` of `text`, or null when no place starts there.
pub fn place_at(scope: Scope, text: []const u8, start: usize) ?Place {
    if (!is_token_start(text, start)) return null;
    const parsed = parse_place(scope, text, start, 0) orelse return null;
    if (!parsed.storage or parsed.element) return null;
    return .{
        .start = start,
        .end = parsed.end,
        .type_name = parsed.type_name,
        .memory = parsed.memory,
        .part = parsed.part,
        .base = parsed.base,
        .wrapped = parsed.wrapped,
    };
}

/// Whether a place can start at `start`: an identifier that is not the end of a longer one nor a
/// field name, or a `(`.
fn is_token_start(text: []const u8, start: usize) bool {
    const byte = text[start];
    if (byte == '(') return true;
    if (!c_reader.is_identifier_byte(byte) or std.ascii.isDigit(byte)) return false;
    if (start == 0) return true;
    const before = text[start - 1];
    if (c_reader.is_identifier_byte(before) or before == '.') return false;
    return !(before == '>' and start >= 2 and text[start - 2] == '-');
}

/// A primary of `text` at `start`, then each accessor after it.
fn parse_place(scope: Scope, text: []const u8, start: usize, depth: usize) ?Parsed {
    if (depth == depth_max) return null;
    var parsed = primary(scope, text, start, depth) orelse return null;
    while (parsed.end < text.len) {
        parsed = accessor(scope, text, parsed) orelse break;
    }
    return parsed;
}

/// A local or a parameter, a `(*operand)`, or an operand in parentheses.
fn primary(scope: Scope, text: []const u8, start: usize, depth: usize) ?Parsed {
    if (text[start] != '(') {
        const end = identifier_end(text, start);
        const name = text[start..end];
        if (!c_reader.is_local_name(name) and !c_reader.is_parameter_name(name)) return null;
        const variable = c_reader.variable_named(scope.variables, name) orelse return null;
        return .{ .end = end, .type_name = variable.type_name, .storage = true, .base = name };
    }
    const deref = start + 1 < text.len and text[start + 1] == '*';
    const operand_start: usize = if (deref) start + 2 else start + 1;
    const inner = operand(scope, text, operand_start, depth + 1) orelse return null;
    if (inner.end >= text.len or text[inner.end] != ')') return null;
    var parsed = inner;
    parsed.end = inner.end + 1;
    if (!deref) {
        parsed.wrapped = inner.storage;
        return parsed;
    }
    // `(*&place)` is the place itself.
    if (inner.address) {
        parsed.address = false;
        parsed.storage = true;
        return parsed;
    }
    const pointed = if (inner.type_name) |name| undefined_types.pointee(name) else null;
    return .{ .end = inner.end + 1, .type_name = pointed, .storage = true, .memory = true };
}

/// An operand: `&place`, the address of a global `&g__214`, a cast `(T *)operand`, or a place.
fn operand(scope: Scope, text: []const u8, start: usize, depth: usize) ?Parsed {
    if (start >= text.len or depth == depth_max) return null;
    if (text[start] == '&') {
        if (parse_place(scope, text, start + 1, depth + 1)) |target| {
            if (!target.storage or target.address) return null;
            var address = target;
            address.address = true;
            address.storage = false;
            address.wrapped = false;
            return address;
        }
        const end = identifier_end(text, start + 1);
        if (end == start + 1) return null;
        return .{ .end = end, .type_name = null, .storage = false };
    }
    if (cast_type(scope, text, start)) |cast| {
        const inner = operand(scope, text, cast.end, depth + 1) orelse return null;
        return .{ .end = inner.end, .type_name = cast.type_name, .storage = false };
    }
    return parse_place(scope, text, start, depth + 1);
}

const Cast = struct { type_name: []const u8, end: usize };

/// The type of the cast `(uint8_t *)` that starts at `start`, or null when the parentheses hold
/// no type: a local, a parameter, an expression, or a type of a function.
fn cast_type(scope: Scope, text: []const u8, start: usize) ?Cast {
    if (text[start] != '(') return null;
    const close = closing(text, start, '(', ')') orelse return null;
    const inner = std.mem.trim(u8, text[start + 1 .. close - 1], " ");
    if (inner.len == 0 or !std.ascii.isAlphabetic(inner[0]) and inner[0] != '_') return null;
    for (inner) |byte| {
        if (!c_reader.is_identifier_byte(byte) and byte != ' ' and byte != '*') return null;
    }
    const first = inner[0..identifier_end(inner, 0)];
    if (c_reader.variable_named(scope.variables, first) != null) return null;
    if (close >= text.len) return null;
    return .{ .type_name = inner, .end = close };
}

/// The place after `parsed` with the accessor at `parsed.end`: `.f`, `->f` or `[index]`, or null.
fn accessor(scope: Scope, text: []const u8, parsed: Parsed) ?Parsed {
    const rest = text[parsed.end..];
    var next = (if (std.mem.startsWith(u8, rest, "->"))
        arrow(scope, text, parsed)
    else if (rest[0] == '.')
        dot(scope, text, parsed)
    else if (rest[0] == '[')
        index_of(text, parsed)
    else
        null) orelse return null;
    next.wrapped = false;
    return next;
}

/// The field after `->`, in the memory that `parsed` points at.
fn arrow(scope: Scope, text: []const u8, parsed: Parsed) ?Parsed {
    const end = identifier_end(text, parsed.end + 2);
    if (end == parsed.end + 2 or parsed.element) return null;
    const pointed = if (parsed.address) parsed.type_name else if (parsed.type_name) |name| undefined_types.pointee(name) else null;
    var next = field(scope, parsed, pointed, text[parsed.end + 2 .. end]);
    next.end = end;
    next.address = false;
    next.memory = true;
    next.storage = true;
    return next;
}

/// The field after `.`, a part of the storage that `parsed` names.
fn dot(scope: Scope, text: []const u8, parsed: Parsed) ?Parsed {
    const end = identifier_end(text, parsed.end + 1);
    if (end == parsed.end + 1 or parsed.element or !parsed.storage or parsed.address) return null;
    var next = field(scope, parsed, parsed.type_name, text[parsed.end + 1 .. end]);
    next.end = end;
    next.part = parsed.part or parsed.base != null;
    return next;
}

/// The element after `[index]`: of the array field that `parsed` names, or behind its pointer.
fn index_of(text: []const u8, parsed: Parsed) ?Parsed {
    if (parsed.address) return null;
    var next = parsed;
    next.end = closing(text, parsed.end, '[', ']') orelse return null;
    next.storage = true;
    if (parsed.element) {
        next.element = false;
        return next;
    }
    next.type_name = if (parsed.type_name) |name| undefined_types.pointee(name) else null;
    next.memory = true;
    return next;
}

/// `parsed` moved to its field `name` of the struct or union `type_name`.
fn field(scope: Scope, parsed: Parsed, type_name: ?[]const u8, name: []const u8) Parsed {
    var next = parsed;
    const found = if (type_name) |aggregate| scope.types.field(aggregate, name) else null;
    next.type_name = if (found) |known| known.type_name else null;
    next.element = if (found) |known| known.array else false;
    return next;
}

fn identifier_end(text: []const u8, start: usize) usize {
    var end = start;
    while (end < text.len and c_reader.is_identifier_byte(text[end])) end += 1;
    return end;
}

/// The index after the `close` that matches the `open` at `start`, outside string literals.
fn closing(text: []const u8, start: usize, open: u8, close: u8) ?usize {
    var depth: usize = 0;
    var index = start;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '"') {
            index = string_end(text, index);
            continue;
        }
        if (byte == open) depth += 1;
        if (byte == close) {
            depth -= 1;
            if (depth == 0) return index + 1;
        }
        index += 1;
    }
    return null;
}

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

// Tests.

const testing = std.testing;

const sample_types =
    \\struct slice_u8_51 { /* []u8 */
    \\ uint8_t *ptr zig_nonstring;
    \\ size_t len;
    \\};
    \\struct arr_8_u8_4189 { uint8_t array[8]; }; /* [8]u8 */
    \\struct Pair_1491 { /* Pair */
    \\ uint32_t a;
    \\ uint16_t b;
    \\};
    \\struct State_177 { /* State */
    \\ struct arr_8_u8_4189 bytes;
    \\ uint8_t len;
    \\};
;

const sample_variables = [_]c_reader.Variable{
    .{ .name = "t0", .type_name = "struct arr_8_u8_4189" },
    .{ .name = "t1", .type_name = "uint8_t *" },
    .{ .name = "t2", .type_name = "uintptr_t" },
    .{ .name = "t3", .type_name = "uint32_t" },
    .{ .name = "t4", .type_name = "uint32_t" },
    .{ .name = "t5", .type_name = "struct Pair_1491 const *" },
    .{ .name = "t6", .type_name = "struct slice_u8_51" },
    .{ .name = "a0", .type_name = "struct slice_u8_51" },
    .{ .name = "a1", .type_name = "uintptr_t" },
};

fn expect_reads(scope: Scope, statement: []const u8, skip: ?Place, expected: []const []const u8) !void {
    var buffer: [reads_max]Place = undefined;
    const found = reads(scope, statement, skip, &buffer);
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |text, place| try testing.expectEqualStrings(text, place.text(statement));
}

test "reads gives each scalar read that can hold a mark, and no address, pointer, call or untracked local" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const types = try undefined_types.read(arena_state.allocator(), sample_types);
    const scope: Scope = .{ .types = &types, .variables = &sample_variables, .tracked = &.{"t3"} };
    try expect_reads(scope, "t4 = (*t1);", null, &.{"(*t1)"});
    try expect_reads(scope, "t4 = t0.array[t2] + t3 + t4 + a1;", null, &.{ "t0.array[t2]", "t3" });
    try expect_reads(scope, "t1 = &t0.array[t2];", null, &.{});
    try expect_reads(scope, "t4 = t5->a + (uint32_t)a0.ptr[a1] + (uint32_t)a0.len;", null, &.{ "t5->a", "a0.ptr[a1]", "a0.len" });
    try expect_reads(scope, "t2 = sizeof(t0.array[t2]) + t6.len;", null, &.{"t6.len"});
    try expect_reads(scope, "t4 = f__3(t3, t6, \"t3\");", null, &.{"t3"});
}

test "reads leaves out the place that the statement writes, and keeps the reads of its index" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const types = try undefined_types.read(arena_state.allocator(), sample_types);
    const scope: Scope = .{ .types = &types, .variables = &sample_variables, .tracked = &.{"t3"} };
    const statement = "t0.array[t3] = (*t1);";
    const target = place_at(scope, statement, 0).?;
    try testing.expectEqualStrings("t0.array[t3]", target.text(statement));
    try testing.expect(target.part and !target.memory);
    try expect_reads(scope, statement, target, &.{ "t3", "(*t1)" });
}

test "place_at reads a global through a cast of its address, and a place in parentheses" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const types = try undefined_types.read(arena_state.allocator(), sample_types);
    const scope: Scope = .{ .types = &types, .variables = &sample_variables, .tracked = &.{} };
    const global = "t3 = (*(&(((struct State_177 *)&g__214))->len));";
    const read = place_at(scope, global, 5).?;
    try testing.expectEqualStrings("(*(&(((struct State_177 *)&g__214))->len))", read.text(global));
    try testing.expectEqualStrings("uint8_t", read.type_name.?);
    try testing.expect(read.memory);
    try expect_reads(scope, global, null, &.{"(*(&(((struct State_177 *)&g__214))->len))"});
    const flag = "t3 = (*(((bool *)&flag__9)));";
    try expect_reads(scope, flag, null, &.{"(*(((bool *)&flag__9)))"});
    try testing.expectEqualStrings("bool", place_at(scope, flag, 5).?.type_name.?);
    const element = "(*t1) = (t0).array[(uintptr_t)0ul];";
    try expect_reads(scope, element, place_at(scope, element, 0), &.{"(t0).array[(uintptr_t)0ul]"});
    try testing.expectEqual(null, place_at(scope, "t0.array = t6;", 0));
}
