//! Pointers with a sentinel in automatic proofs and in hand proofs (decision 40). An automatic
//! proof gives a `[:s]T` or a `[*:s]T` its elements, then the sentinel after them.

const sapo = @import("sapo");
const strings = @import("sentinel_strings.zig");

/// A proof of each function of `sentinel_strings.zig`. The proof of `copy_terminated` finds its
/// slip.
pub const set = sapo.automatic(strings, .{});

/// An element before the sentinel may hold the sentinel's value. `length` stops at the first 0,
/// so the proof keeps only the texts with no 0 before their end.
pub fn proof_length_counts_each_byte() void {
    const text = sapo.any_new_sentinel_slice(u8, 0, 4);
    for (text) |byte| sapo.assume(byte != 0);
    sapo.assert(strings.length(text.ptr) == text.len, "the length counts each byte of the text");
}

/// CBMC cannot see that a loop over a text stops at its sentinel, so each proof bounds its loops.
pub const proof_length_counts_each_byte_options: sapo.Options = .{ .unwind = 6 };

/// The storage of `any_sentinel_slice` holds one element more than the text, for its 0.
pub fn proof_upper_keeps_the_length() void {
    var storage: [5]u8 = undefined;
    const text = sapo.any_sentinel_slice(u8, 0, &storage);
    for (text) |byte| sapo.assume(byte != 0);
    strings.upper_in_place(text.ptr);
    sapo.assert(strings.length(text.ptr) == text.len, "the upper-case text keeps its length");
}

pub const proof_upper_keeps_the_length_options: sapo.Options = .{ .unwind = 6 };

test "replay automatic_copy_terminated" {
    sapo.replay(set.proof("copy_terminated"), &.{ 0, 0, 0, 0, 4, 'a', 'b', 'c', 'd', 4 });
}
