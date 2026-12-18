//! Writes the C of a proof so that CBMC 6.11.0 reads each string literal as C does.
//!
//! C11 §6.4.4.4 gives an octal escape at most three octal digits, so `"\0034"` is the two bytes
//! 3 and '4'. CBMC 6.11.0 takes each digit after the backslash, 8 and 9 too, into the escape, and
//! reads `"\0034"` as one byte. Each later byte of the literal moves one place, and the last one
//! reads as 0. Zig's C backend writes such literals for tables of bytes, such as the table of
//! `std.unicode.utf8ValidateSlice`. So the driver writes each digit after an octal escape as an
//! octal escape of its own: `"\003\064"` holds the same bytes, and CBMC reads them (design §7).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The most octal digits of one octal escape (C11 §6.4.4.4).
const octal_digits_max = 3;

const State = enum { code, string, character, line_comment, block_comment };

/// `text` with each decimal digit that follows an octal escape, in a string or character
/// literal, written as an octal escape. `text` itself when it holds no such digit.
pub fn escape_digits(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (!needs_escape(text)) return text;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(arena, text.len + text.len / 8);
    var state: State = .code;
    var index: usize = 0;
    while (index < text.len) {
        switch (state) {
            .code => index = try copy_code(arena, &out, text, index, &state),
            .string, .character => index = try copy_literal(arena, &out, text, index, &state),
            .line_comment => index = try copy_until(arena, &out, text, index, "\n", &state),
            .block_comment => index = try copy_until(arena, &out, text, index, "*/", &state),
        }
    }
    return out.items;
}

/// Whether `text` holds a backslash, an octal digit, and later a decimal digit after at most
/// three octal digits. A text with no such run needs no change.
fn needs_escape(text: []const u8) bool {
    var index: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, index, '\\')) |at| {
        const end = octal_end(text, at + 1);
        if (end > at + 1 and end < text.len and std.ascii.isDigit(text[end])) return true;
        index = at + 1;
    }
    return false;
}

/// The index after the octal digits of an escape whose first digit is at `start`: at most
/// `octal_digits_max` of them.
fn octal_end(text: []const u8, start: usize) usize {
    var end = start;
    while (end < text.len and end - start < octal_digits_max and is_octal(text[end])) end += 1;
    return end;
}

fn is_octal(byte: u8) bool {
    return byte >= '0' and byte <= '7';
}

/// Copies one byte of code, or the two bytes that open a comment, and sets the state that follows.
fn copy_code(arena: Allocator, out: *std.ArrayList(u8), text: []const u8, index: usize, state: *State) Allocator.Error!usize {
    const byte = text[index];
    const next: u8 = if (index + 1 < text.len) text[index + 1] else 0;
    if (byte == '/' and (next == '/' or next == '*')) {
        try out.appendSlice(arena, text[index .. index + 2]);
        state.* = if (next == '/') .line_comment else .block_comment;
        return index + 2;
    }
    if (byte == '"') state.* = .string;
    if (byte == '\'') state.* = .character;
    try out.append(arena, byte);
    return index + 1;
}

/// Copies one byte or one escape of a literal, and returns to code at its closing quote.
fn copy_literal(arena: Allocator, out: *std.ArrayList(u8), text: []const u8, index: usize, state: *State) Allocator.Error!usize {
    const byte = text[index];
    const quote: u8 = if (state.* == .string) '"' else '\'';
    if (byte == quote) {
        state.* = .code;
        try out.append(arena, byte);
        return index + 1;
    }
    if (byte != '\\' or index + 1 == text.len) {
        try out.append(arena, byte);
        return index + 1;
    }
    const end = octal_end(text, index + 1);
    if (end == index + 1) {
        try out.appendSlice(arena, text[index .. index + 2]);
        return index + 2;
    }
    try out.appendSlice(arena, text[index..end]);
    var after = end;
    while (after < text.len and std.ascii.isDigit(text[after])) : (after += 1) {
        try out.print(arena, "\\{o:0>3}", .{text[after]});
    }
    return after;
}

/// Copies up to and with `terminator`, and returns to code after it.
fn copy_until(arena: Allocator, out: *std.ArrayList(u8), text: []const u8, index: usize, terminator: []const u8, state: *State) Allocator.Error!usize {
    const at = std.mem.indexOfPos(u8, text, index, terminator) orelse {
        try out.appendSlice(arena, text[index..]);
        return text.len;
    };
    try out.appendSlice(arena, text[index .. at + terminator.len]);
    state.* = .code;
    return at + terminator.len;
}

const testing = std.testing;

fn expect_escaped(expected: []const u8, text: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(expected, try escape_digits(arena_state.allocator(), text));
}

test "escape_digits writes each digit after an octal escape as an escape" {
    try expect_escaped("x = {\"\\003\\064\\004\"};", "x = {\"\\0034\\004\"};");
    try expect_escaped("\"\\003#\\003\\064\\004D\"", "\"\\003#\\0034\\004D\"");
    try expect_escaped("\"\\0\\070\\071\"", "\"\\089\"");
    try expect_escaped("\"\\34\\070\"", "\"\\348\"");
    try expect_escaped("\"\\345\\066\"", "\"\\3456\"");
    try expect_escaped("'\\0\\070'", "'\\08'");
}

test "escape_digits leaves each other escape, and the text outside literals" {
    const unchanged = [_][]const u8{
        "\"\\345\"",
        "\"\\3a\\x41\\n\\\\0\"",
        "int a = 10034; /* \"\\0034\" */ // \"\\0034\"\n",
        "\"\\\\0034\"",
        "\"abc\" x = 1;",
    };
    for (unchanged) |text| try expect_escaped(text, text);
}

test "escape_digits ends a literal at its quote and a comment at its end" {
    try expect_escaped("\"a\" /* \\0034 */ \"\\1\\071\"", "\"a\" /* \\0034 */ \"\\19\"");
    try expect_escaped("// \"\n\"\\1\\071\"", "// \"\n\"\\19\"");
    try expect_escaped("'\"' \"\\1\\071\"", "'\"' \"\\19\"");
}
