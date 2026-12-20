//! The module of `examples/private_import.zig`: it counts the words of a text. Its helpers are
//! private, and the proofs read them with `sapo.private` (decision 51).

const word = @import("text/word.zig");

/// The count of the words of `bytes`: runs of bytes that are not spaces.
pub fn count_words(bytes: []const u8) usize {
    var count: usize = 0;
    var start: usize = 0;
    while (word.next(bytes, start)) |found| : (start = found.end) count += 1;
    return count;
}

/// The most words that a text of `len` bytes holds: a space follows each word but the last.
fn words_max(len: usize) usize {
    return len / 2 + len % 2;
}
