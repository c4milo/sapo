//! The undefined parts of a constant that the C backend writes (decision 58). Zig writes each byte
//! of an undefined value as 0xaa. In a constant, the C backend writes an undefined integer, bool,
//! enum, pointer or float in hexadecimal whose bytes are all 0xaa, as `UINT32_C(0xaaaaaaaa)` or
//! `-INT32_C(0x55555556)`, and an undefined array of bytes as a string of `\252`. It writes a
//! defined integer in decimal, and a defined float's bits in hexadecimal whose bytes are not all
//! 0xaa. A defined array of bytes that are all 0xaa is a string of `\252` too, so it reads as
//! undefined (design §3).
//!
//! The mask of a constant is the constant with each defined part written as 0. Each undefined part
//! keeps its 0xaa bytes, so a byte of the mask is not 0 where the constant's byte is undefined.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");

/// The most braces that one constant nests: an array of arrays of structs.
const nesting_max = 32;

/// The mask of a constant, and the count of its undefined and defined parts.
pub const Mask = struct {
    text: []const u8,
    undefined_parts: u32 = 0,
    defined_parts: u32 = 0,
};

/// A compound literal, `(struct slice_u8_50){...}`: its type and its list of values.
pub const Compound = struct {
    type_name: []const u8,
    initializer: []const u8,
};

/// The compound literal that `expression` is, whole, or null.
pub fn compound(expression: []const u8) ?Compound {
    const text = std.mem.trim(u8, expression, " ");
    if (!std.mem.startsWith(u8, text, "(") or !std.mem.endsWith(u8, text, "}")) return null;
    const close = std.mem.indexOfScalar(u8, text, ')') orelse return null;
    if (close + 1 >= text.len or text[close + 1] != '{') return null;
    if (matching_brace(text, close + 1) != text.len - 1) return null;
    return .{ .type_name = text[1..close], .initializer = text[close + 1 ..] };
}

/// An element that a statement reads from a compound literal, `(struct arr_3_u16_7){...}.array[t0]`:
/// the literal, and the accessors after it.
pub const Element = struct {
    literal: Compound,
    accessors: []const u8,
};

/// The element of a compound literal that `expression` is, whole, or null.
pub fn element_of(expression: []const u8) ?Element {
    if (!std.mem.startsWith(u8, expression, "(")) return null;
    const close = std.mem.indexOfScalar(u8, expression, ')') orelse return null;
    if (close + 1 >= expression.len or expression[close + 1] != '{') return null;
    const end = (matching_brace(expression, close + 1) orelse return null) + 1;
    const accessors = expression[end..];
    if (!std.mem.startsWith(u8, accessors, ".")) return null;
    var nesting: c_reader.Nesting = .{};
    for (accessors) |byte| {
        if (nesting.outside(byte) and !c_reader.is_identifier_byte(byte) and byte != '.' and byte != '[' and byte != ']') return null;
    }
    return .{ .literal = compound(expression[0..end]) orelse return null, .accessors = accessors };
}

/// The mask of `initializer`: a list in braces, or the value of one scalar. Null when the
/// initializer holds a brace that does not close.
pub fn mask(arena: Allocator, initializer: []const u8) Allocator.Error!?Mask {
    var result: Mask = .{ .text = "" };
    var text: std.ArrayList(u8) = .empty;
    if (!try write_value(arena, &text, std.mem.trim(u8, initializer, " "), &result, 0)) return null;
    result.text = text.items;
    return result;
}

/// Writes the mask of `value`, an element of a list or the value of one scalar, and returns false
/// when a brace does not close.
fn write_value(arena: Allocator, text: *std.ArrayList(u8), value: []const u8, result: *Mask, depth: usize) Allocator.Error!bool {
    if (value.len > 0 and value[0] == '{') return write_list(arena, text, value, result, depth);
    if (is_undefined(value)) {
        result.undefined_parts += 1;
        try text.appendSlice(arena, value);
    } else {
        result.defined_parts += 1;
        try text.append(arena, '0');
    }
    return true;
}

/// Writes the mask of the list in braces `value`, each element with its designator.
fn write_list(arena: Allocator, text: *std.ArrayList(u8), value: []const u8, result: *Mask, depth: usize) Allocator.Error!bool {
    if (depth == nesting_max or matching_brace(value, 0) != value.len - 1) return false;
    try text.append(arena, '{');
    var elements: Elements = .{ .text = value[1 .. value.len - 1] };
    var first = true;
    while (elements.next()) |element| {
        const trimmed = std.mem.trim(u8, element, " ");
        if (trimmed.len == 0) continue;
        if (!first) try text.append(arena, ',');
        first = false;
        const designator_len = designator_end(trimmed);
        try text.appendSlice(arena, trimmed[0..designator_len]);
        if (!try write_value(arena, text, std.mem.trim(u8, trimmed[designator_len..], " "), result, depth + 1)) return false;
    }
    try text.append(arena, '}');
    return true;
}

/// The elements of a list in braces, split at each comma outside brackets, braces and strings.
pub const Elements = struct {
    text: []const u8,
    start: usize = 0,

    pub fn next(elements: *Elements) ?[]const u8 {
        if (elements.start > elements.text.len) return null;
        var nesting: c_reader.Nesting = .{};
        var braces: usize = 0;
        var index = elements.start;
        while (index < elements.text.len) : (index += 1) {
            const byte = elements.text[index];
            if (!nesting.outside(byte)) continue;
            switch (byte) {
                '{' => braces += 1,
                '}' => braces -|= 1,
                ',' => if (braces == 0) break,
                else => {},
            }
        }
        const element = elements.text[elements.start..index];
        elements.start = index + 1;
        return element;
    }
};

/// The length of the designator that starts `element`, `.payload = `, or 0.
fn designator_end(element: []const u8) usize {
    if (element.len == 0 or element[0] != '.') return 0;
    const equals = std.mem.indexOf(u8, element, "= ") orelse return 0;
    for (element[1..equals]) |byte| {
        if (!c_reader.is_identifier_byte(byte) and byte != ' ') return 0;
    }
    return equals + 2;
}

/// The index of the `}` that closes the `{` at `open` in `text`, outside string literals, or
/// null.
fn matching_brace(text: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    var in_string = false;
    var escaped = false;
    for (text[open..], open..) |byte, index| {
        if (in_string) {
            if (escaped) escaped = false else if (byte == '\\') escaped = true else if (byte == '"') in_string = false;
            continue;
        }
        switch (byte) {
            '"' => in_string = true,
            '{' => depth += 1,
            '}' => {
                depth -= 1;
                if (depth == 0) return index;
            },
            else => {},
        }
    }
    return null;
}

/// Whether the scalar or the string `value` is undefined: a string whose bytes are all `\252`, or
/// a value that holds integers, each in hexadecimal with bytes that are all 0xaa. A float in
/// hexadecimal, `-0x1.aaap-341`, is not judged: its bits follow it as an integer.
pub fn is_undefined(value: []const u8) bool {
    if (value.len > 0 and value[0] == '"') return is_undefined_string(value);
    var found = false;
    var index: usize = 0;
    while (index < value.len) {
        const at = index;
        index += 1;
        if (!is_number_start(value, at)) continue;
        const number = judge_number(value, at);
        if (number.verdict == .defined) return false;
        if (number.verdict == .undefined) found = true;
        index = number.end;
    }
    return found;
}

/// Whether a number starts at `at`, and not inside a name or after a `.`.
fn is_number_start(value: []const u8, at: usize) bool {
    if (!std.ascii.isDigit(value[at])) return false;
    return at == 0 or !(c_reader.is_identifier_byte(value[at - 1]) or value[at - 1] == '.');
}

const Number = struct {
    end: usize,
    /// A float in hexadecimal is not judged.
    verdict: enum { undefined, defined, not_judged },
};

/// The verdict of the number at `at`: undefined for an integer in hexadecimal whose bits are
/// those of 0xaa bytes, defined for each other integer.
fn judge_number(value: []const u8, at: usize) Number {
    if (!std.mem.startsWith(u8, value[at..], "0x")) return .{ .end = at + 1, .verdict = .defined };
    var end = at + 2;
    while (end < value.len and std.ascii.isHex(value[end])) end += 1;
    if (end < value.len and (value[end] == '.' or value[end] == 'p')) return .{ .end = hex_float_end(value, end), .verdict = .not_judged };
    const undefined_value = is_undefined_hex(value[at + 2 .. end], is_negated(value, at));
    return .{ .end = end, .verdict = if (undefined_value) .undefined else .defined };
}

/// The index after the fraction and the exponent of a float in hexadecimal whose digits end at
/// `start`.
fn hex_float_end(value: []const u8, start: usize) usize {
    var end = start;
    while (end < value.len and (std.ascii.isHex(value[end]) or value[end] == '.')) end += 1;
    if (end < value.len and value[end] == 'p') end += 1;
    if (end < value.len and (value[end] == '-' or value[end] == '+')) end += 1;
    while (end < value.len and std.ascii.isDigit(value[end])) end += 1;
    return end;
}

/// The fewest bits of an integer whose undefined value the reader judges. An integer of fewer bits
/// holds 0x2 or less when it is undefined, which a defined value holds too.
const undefined_bits_min = 4;

/// Whether the hexadecimal digits `digits`, after a `-` when `negated`, give the value that Zig
/// gives an undefined integer of some width: the low bits of 0xaa bytes. A `u31` holds
/// 0x2aaaaaaa, an `i32` -0x55555556 and a `u4` 0xa.
fn is_undefined_hex(digits: []const u8, negated: bool) bool {
    const value = std.fmt.parseInt(u128, digits, 16) catch return false;
    for (undefined_bits_min..max_bits + 1) |bits| {
        const undefined_value = low_bits(undefined_pattern, bits);
        if (!negated and value == undefined_value) return true;
        // An undefined signed integer whose sign bit is set: the C backend writes its negation.
        const sign_set = undefined_value >> @intCast(bits - 1) == 1;
        if (negated and sign_set and value == low_bits(0 -% undefined_value, bits)) return true;
    }
    return false;
}

/// The widest integer that the C backend writes as one literal.
const max_bits = 128;
/// The bytes of an undefined integer of 128 bits.
const undefined_pattern: u128 = 0xaaaa_aaaa_aaaa_aaaa_aaaa_aaaa_aaaa_aaaa;

/// The low `bits` bits of `value`.
fn low_bits(value: u128, bits: usize) u128 {
    if (bits == max_bits) return value;
    return value & ((@as(u128, 1) << @intCast(bits)) - 1);
}

/// Whether the integer at `at` in `value` follows a `-`, as in `-INT32_C(0x55555556)` or `-0x56`.
fn is_negated(value: []const u8, at: usize) bool {
    var index = at;
    while (index > 0) {
        index -= 1;
        const byte = value[index];
        if (byte == '-') return true;
        if (byte != '(' and !c_reader.is_identifier_byte(byte)) return false;
    }
    return false;
}

/// Whether the string literal `value` holds bytes, all `\252`, and nothing else.
fn is_undefined_string(value: []const u8) bool {
    if (value.len < 2 or value[value.len - 1] != '"') return false;
    const body = value[1 .. value.len - 1];
    if (body.len == 0 or body.len % 4 != 0) return false;
    var index: usize = 0;
    while (index < body.len) : (index += 4) {
        if (!std.mem.eql(u8, body[index .. index + 4], "\\252")) return false;
    }
    return true;
}

// Tests.

const testing = std.testing;

test "is_undefined reads the undefined value of each kind as the C backend writes it" {
    for ([_][]const u8{
        "UINT32_C(0xaaaaaaaa)",                                                "0xaa",
        "-INT64_C(0x5555555555555556)",                                        "-INT8_C(0x56)",
        "((uint8_t *)0xaaaaaaaaaaaaaaaaul)",                                   "(uintptr_t)0xaaaaaaaaaaaaaaaaul",
        "zig_make_f64(-0x1.aaaaaaaaaaaaap-341, UINT64_C(0xaaaaaaaaaaaaaaaa))", "zig_init_u128(UINT64_C(0xaaaaaaaaaaaaaaaa), UINT64_C(0xaaaaaaaaaaaaaaaa))",
        "\"\\252\\252\\252\"",                                                 "0xaaaaaaaaU",
        "UINT8_C(0xa)",                                                        "UINT32_C(0x2aaaaaaa)",
        "-INT8_C(0x6)",                                                        "-INT16_C(0x156)",
    }) |value| {
        try testing.expect(is_undefined(value));
    }
}

test "is_undefined reads each defined value as defined" {
    for ([_][]const u8{
        "UINT32_C(2863311530)",                        "-INT64_C(6148914691236517206)",
        "zig_make_f32(0x1.8p0, UINT32_C(0x3fc00000))", "zig_init_u128(UINT64_C(12297641736783462400), UINT64_C(0xaaaaaaaaaaaaaaaa))",
        "\"\\001\\252\\003\"",                         "NULL",
        "true",                                        "((uint8_t const *)&__anon_611)",
        "zig_error_Truncated",                         "UINT8_C(0x7f)",
        "-INT32_C(0x55555555)",                        "\"\"",
        "UINT8_C(0x2)",                                "UINT8_C(0x0)",
    }) |value| {
        try testing.expect(!is_undefined(value));
    }
}

test "mask writes each defined part as 0 and keeps each undefined part, through designators and nested lists" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const found = (try mask(arena, "{(uintptr_t)0ul,{\"\\252\\252\"}, { .is_null = 0xaa, .payload = UINT32_C(7) },{{UINT16_C(0xaaaa), UINT16_C(3)}}}")).?;
    try testing.expectEqualStrings("{0,{\"\\252\\252\"},{.is_null = 0xaa,.payload = 0},{{UINT16_C(0xaaaa),0}}}", found.text);
    try testing.expectEqual(3, found.undefined_parts);
    try testing.expectEqual(3, found.defined_parts);
    const scalar = (try mask(arena, "UINT32_C(0xaaaaaaaa)")).?;
    try testing.expectEqualStrings("UINT32_C(0xaaaaaaaa)", scalar.text);
    try testing.expectEqual(1, scalar.undefined_parts);
    try testing.expectEqual(null, try mask(arena, "{1, {2}"));
}

test "compound reads a compound literal whole, and nothing else" {
    const found = compound("(struct errunion_u64_10){ .error = zig_error_Truncated, .payload = 0xaaaaaaaaaaaaaaaaUL }").?;
    try testing.expectEqualStrings("struct errunion_u64_10", found.type_name);
    try testing.expectEqualStrings("{ .error = zig_error_Truncated, .payload = 0xaaaaaaaaaaaaaaaaUL }", found.initializer);
    try testing.expectEqual(null, compound("(uint32_t)t5"));
    try testing.expectEqual(null, compound("(struct a){1} + (struct b){2}"));
    try testing.expectEqual(null, compound("t5"));
}

test "element_of gives the literal and the accessors of an element that a statement reads" {
    const found = element_of("(struct arr_3_u16_7){{UINT16_C(7),UINT16_C(0xaaaa)}}.array[t0]").?;
    try testing.expectEqualStrings("struct arr_3_u16_7", found.literal.type_name);
    try testing.expectEqualStrings("{{UINT16_C(7),UINT16_C(0xaaaa)}}", found.literal.initializer);
    try testing.expectEqualStrings(".array[t0]", found.accessors);
    try testing.expectEqual(null, element_of("(struct arr_3_u16_7){{UINT16_C(7)}}"));
    try testing.expectEqual(null, element_of("(struct arr_3_u16_7){{UINT16_C(7)}}.array[t0] + t1"));
    try testing.expectEqual(null, element_of("(t0).a"));
}
