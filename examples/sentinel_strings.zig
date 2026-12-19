//! A module of functions over C strings and other texts that end with a sentinel, which
//! `examples/sentinel.zig` proves. One function holds a slip.

const std = @import("std");

/// The count of bytes before the first 0 of `text`, as C's `strlen` counts them.
pub fn length(text: [*:0]const u8) usize {
    var count: usize = 0;
    while (text[count] != 0) count += 1;
    return count;
}

/// Copies `text` and its 0 to the start of `out`, and gives the count of bytes before the 0, or
/// 0 when `out` is too short. The slip: it checks the room for the bytes and not for the 0.
pub fn copy_terminated(out: []u8, text: [:0]const u8) usize {
    if (out.len < text.len) return 0;
    @memcpy(out[0..text.len], text);
    out[text.len] = 0;
    return text.len;
}

/// Writes each ASCII letter before the first 0 of `text` as an upper-case letter.
pub fn upper_in_place(text: [*:0]u8) void {
    var index: usize = 0;
    while (text[index] != 0) : (index += 1) text[index] = std.ascii.toUpper(text[index]);
}

/// The count of spaces in a UTF-16 text.
pub fn count_spaces(text: [:0]const u16) usize {
    var count: usize = 0;
    for (text) |unit| {
        if (unit == ' ') count += 1;
    }
    return count;
}
