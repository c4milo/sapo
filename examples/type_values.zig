//! Types that state how sapo makes their values (decision 32). `sapo.any` keeps the rule of each
//! type. An automatic proof checks the rule of each value that a call changes, and finds the
//! slips of `narrow` and `skip`.

const sapo = @import("sapo");
const ranges = @import("type_values_ranges.zig");

/// A proof of each public function of `type_values_ranges.zig`.
pub const ranges_proofs = sapo.automatic(ranges, .{});

/// `between` gives each range back, whichever end comes first. `sapo.any` gives only ranges whose
/// low end is at most their high end.
pub fn proof_between_gives_the_range_back() void {
    const range = sapo.any(ranges.Range);
    const again = ranges.between(range.high, range.low);
    sapo.assert(again.low == range.low and again.high == range.high, "between gives the range back");
}

/// Two readers have memory of their own, so their first bytes can differ.
pub fn proof_two_readers_hold_their_own_bytes() void {
    const first = sapo.any(ranges.Reader);
    const second = sapo.any(ranges.Reader);
    sapo.assume(first.bytes.len > 0 and second.bytes.len > 0);
    sapo.cover(first.bytes[0] != second.bytes[0], "two readers can start with different bytes");
}

test "replay automatic_narrow" {
    sapo.replay(ranges_proofs.proof("narrow"), &.{ 1, 1, 1 });
}
