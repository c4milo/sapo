//! A binary search over sorted values, as an index, a table of ranges or a sorted list of keys
//! uses it. A binary search is short, and an off-by-one in it is common: the search can miss a
//! value, give a wrong index, or loop forever.
//!
//! The technique: compare the fast code with a slow one that is easy to read. Here a linear scan
//! gives each answer that the binary search must give. A proof takes any sorted values up to a
//! length: `sapo.assume` keeps only the inputs that meet the precondition of the search.

const sapo = @import("sapo");

/// The most values that the proofs give a search.
const values_max = 6;

/// The index of the first value that is at least `wanted`, or `values.len` when no value is.
/// `values` must ascend.
fn lower_bound(values: []const u32, wanted: u32) usize {
    var low: usize = 0;
    var high: usize = values.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (values[middle] < wanted) low = middle + 1 else high = middle;
    }
    return low;
}

/// A slip: `low = middle` in place of `low = middle + 1`. When `high` is `low + 1`, `middle` is
/// `low`, and the loop does not end.
fn lower_bound_stuck(values: []const u32, wanted: u32) usize {
    var low: usize = 0;
    var high: usize = values.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (values[middle] < wanted) low = middle else high = middle;
    }
    return low;
}

/// The same answer, from a scan of each value in turn.
fn lower_bound_linear(values: []const u32, wanted: u32) usize {
    for (values, 0..) |value, index| {
        if (value >= wanted) return index;
    }
    return values.len;
}

/// True when each value is at most the next one.
fn ascending(values: []const u32) bool {
    if (values.len < 2) return true;
    for (values[0 .. values.len - 1], values[1..]) |before, after| {
        if (before > after) return false;
    }
    return true;
}

/// The binary search gives the index that the scan gives, for each sorted input of up to six
/// values, each value and each wanted value.
pub fn proof_lower_bound_matches_a_linear_scan() void {
    var storage: [values_max]u32 = undefined;
    const values = sapo.any_slice(u32, &storage);
    sapo.assume(ascending(values));
    const wanted = sapo.any(u32);
    const index = lower_bound(values, wanted);
    sapo.assert(index == lower_bound_linear(values, wanted), "the search agrees with the scan");
    sapo.cover(index < values.len and values[index] == wanted, "the search can find the wanted value");
    sapo.cover(values.len == values_max and index == values.len, "each value can be below the wanted one");
}

pub const proof_lower_bound_matches_a_linear_scan_options: sapo.Options = .{ .unwind = values_max + 1 };

/// The loop of the slip can run more passes than `.unwind` allows, so the proof fails at the
/// loop with `[unwind]`. CBMC shows the values that keep it running.
pub fn proof_lower_bound_stuck_does_not_end() void {
    var storage: [values_max]u32 = undefined;
    const values = sapo.any_slice(u32, &storage);
    sapo.assume(ascending(values));
    _ = lower_bound_stuck(values, sapo.any(u32));
}

pub const proof_lower_bound_stuck_does_not_end_options: sapo.Options = .{
    .unwind = values_max + 1,
    .should_fail = true,
};
