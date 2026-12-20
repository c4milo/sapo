//! Proofs of the private declarations of a module (decision 51). The module `text` keeps its
//! helpers private. `add_proofs` names it in `.private_imports`, so the proofs build it from a
//! copy that lets `sapo.private` read each declaration by its path: the path of its file inside
//! the module, with dots, then its containers and its name.

const sapo = @import("sapo");
const text = @import("text");

const words_max = sapo.private(text, "text.words_max");
const Word = sapo.private(text, "text.word.Word");
const is_space = sapo.private(text, "text.word.is_space");
const Cursor = sapo.private(text, "text.word.Cursor");
const skip_spaces = sapo.private(text, "text.word.Cursor.skip_spaces");
const word_len_max = sapo.private(text, "text.word.word_len_max");
const short_len = sapo.private(text, "text.word.short_len");
const short_len_slip = sapo.private(text, "text.word.short_len_slip");

/// The longest text of the proofs.
const text_len_max = 6;

/// Each loop takes one pass for each byte of a text, and CBMC unwinds one pass more, to check that
/// none is left.
const unwind = text_len_max + 2;

/// A text never holds more words than the private bound `words_max` gives for its length.
pub fn proof_count_stays_under_words_max() void {
    var storage: [text_len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    sapo.assert(text.count_words(bytes) <= words_max(bytes.len), "the count stays under the bound");
}

pub const proof_count_stays_under_words_max_options: sapo.Options = .{ .unwind = unwind };

/// The private method `Cursor.skip_spaces` stops at the end of the text or at a byte that is not
/// a space, and passes over spaces alone.
pub fn proof_skip_spaces_stops_at_a_word() void {
    var storage: [text_len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    const start = sapo.any(usize);
    sapo.assume(start <= bytes.len);
    var cursor: Cursor = .{ .bytes = bytes, .place = start };
    skip_spaces(&cursor);
    sapo.assert(cursor.place == bytes.len or !is_space(bytes[cursor.place]), "the cursor stops at a word");
    for (bytes[start..cursor.place]) |byte| sapo.assert(is_space(byte), "the cursor passes over spaces alone");
}

pub const proof_skip_spaces_stops_at_a_word_options: sapo.Options = .{ .unwind = unwind };

/// The private `short_len` fits each word in a byte, and never passes the private `word_len_max`.
pub fn proof_short_len_stays_under_the_limit() void {
    const start = sapo.any(usize);
    const end = sapo.any(usize);
    sapo.assume(start <= end);
    sapo.assert(short_len(.{ .start = start, .end = end }) <= word_len_max, "the length stays under the limit");
}

/// `short_len_slip` narrows a word of 256 bytes or more to a byte, which fails.
pub fn proof_short_len_slip_overflows() void {
    const start = sapo.any(usize);
    const end = sapo.any(usize);
    sapo.assume(start <= end);
    _ = short_len_slip(Word{ .start = start, .end = end });
}

pub const proof_short_len_slip_overflows_options: sapo.Options = .{ .should_fail = true };

/// The automatic proofs of the opened module are those of the module: the names that the copy adds
/// take none, so the set proves `count_words` alone.
pub const automatic_text = sapo.automatic(text, .{ .slice_len_max = text_len_max, .unwind = unwind });

// The replay of `proof_short_len_slip_overflows`, with a word of 256 bytes. `add_replays` builds
// the module from the same copy, so the test reads the private declarations too.
test "replay proof_short_len_slip_overflows" {
    sapo.replay(proof_short_len_slip_overflows, &.{ 0, 256 });
}
