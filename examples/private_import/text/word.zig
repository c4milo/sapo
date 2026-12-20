//! The words of a text, for `text.zig`. No proof can name a private declaration of this file in
//! Zig, so the proofs read each one with `sapo.private` by its path, `text.word.<name>`.

const std = @import("std");

/// The longest word that `short_len` measures.
const word_len_max = 32;

/// A place in a text: the index of a byte.
const Place = usize;

/// A word: the place of its first byte, and of the byte after its last.
pub const Word = struct { start: Place, end: Place };

fn is_space(byte: u8) bool {
    return byte == ' ' or byte == '\n' or byte == '\t';
}

/// The first word of `bytes` at or after `start`, or null when no word is left.
pub fn next(bytes: []const u8, start: Place) ?Word {
    std.debug.assert(start <= bytes.len);
    var cursor: Cursor = .{ .bytes = bytes, .place = start };
    cursor.skip_spaces();
    if (cursor.place == bytes.len) return null;
    const first = cursor.place;
    cursor.skip_word();
    return .{ .start = first, .end = cursor.place };
}

/// A place in a text, which moves over spaces and over words.
const Cursor = struct {
    bytes: []const u8,
    place: Place,

    fn skip_spaces(cursor: *Cursor) void {
        while (cursor.place < cursor.bytes.len and is_space(cursor.bytes[cursor.place])) cursor.place += 1;
    }

    fn skip_word(cursor: *Cursor) void {
        while (cursor.place < cursor.bytes.len and !is_space(cursor.bytes[cursor.place])) cursor.place += 1;
    }
};

/// The length of `found`, at most `word_len_max`.
fn short_len(found: Word) u8 {
    return @intCast(@min(found.end - found.start, word_len_max));
}

/// `short_len` with a slip: it narrows the length to a byte before it limits it.
fn short_len_slip(found: Word) u8 {
    return @min(@as(u8, @intCast(found.end - found.start)), word_len_max);
}
