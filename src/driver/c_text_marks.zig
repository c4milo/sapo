//! The C that the rewrite adds to a statement's line under a macro of some proofs, which a reader
//! of a function's statements leaves out: the marks of undefined bytes (decision 58), and a copy
//! that runs in place of a `memcpy` (decision 65). It is a piece of `c_text.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The macro around the C of the marks of undefined bytes (decision 58).
pub const marks_macro = "SAPO_UNDEFINED";
/// The macro around the C that copies in place of the statement after it (decision 65).
pub const copy_macro = "SAPO_COPY";

/// `line` without the C that the rewrite writes inside `SAPO_UNDEFINED(...)` or `SAPO_COPY(...)`
/// on the line of a statement. A check of a loop or a contract reads the statement alone.
pub fn without_marks(arena: Allocator, line: []const u8) Allocator.Error![]const u8 {
    return without(arena, try without(arena, line, marks_macro), copy_macro);
}

/// `line` without each piece that is an argument of `macro`.
fn without(arena: Allocator, line: []const u8, comptime macro: []const u8) Allocator.Error![]const u8 {
    const opening = macro ++ "(";
    if (std.mem.indexOf(u8, line, opening) == null) return line;
    var text: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (std.mem.indexOfPos(u8, line, index, opening)) |at| {
        try text.appendSlice(arena, line[index..at]);
        const close = closing_parenthesis(line, at + macro.len) orelse return line;
        index = close + 1;
        if (index < line.len and line[index] == ' ') index += 1;
    }
    try text.appendSlice(arena, line[index..]);
    return std.mem.trimEnd(u8, text.items, " ");
}

/// The index of the `)` that closes the `(` at `open`, outside string literals, or null.
fn closing_parenthesis(text: []const u8, open: usize) ?usize {
    var depth: usize = 0;
    var index = open;
    while (index < text.len) : (index += 1) {
        switch (text[index]) {
            '"' => index = string_end(text, index),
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

/// The index of the `"` that ends the string literal that starts at `open`.
fn string_end(text: []const u8, open: usize) usize {
    var index = open + 1;
    while (index < text.len) : (index += 1) {
        if (text[index] == '\\') {
            index += 1;
        } else if (text[index] == '"') {
            return index;
        }
    }
    return text.len;
}

// Tests.

const testing = std.testing;

test "without_marks leaves the statement of a line that holds the C of the marks of undefined bytes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings(" t1 = (*t0);", try without_marks(arena, " SAPO_UNDEFINED(sapo_undefined_check((*t0), \"undefined|3|a (read)\");) t1 = (*t0); SAPO_UNDEFINED(sapo_undefined_set(t1, 0);)"));
    try testing.expectEqualStrings(" t1 = t2;", try without_marks(arena, " t1 = t2;"));
    try testing.expectEqualStrings("", try without_marks(arena, " SAPO_UNDEFINED(sapo_undefined_begin();)"));
}
