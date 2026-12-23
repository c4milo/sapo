//! Vacuous proofs (decision 38). A proof whose assumes no input meets checks nothing, so Sapo
//! fails it as VACUOUS. Each `sapo.assert` takes a reach check, and so does the call of each
//! automatic proof.

const sapo = @import("sapo");

/// Clamps `value` to the range from `low` to `high`.
fn clamp(value: u8, low: u8, high: u8) u8 {
    return @max(low, @min(value, high));
}

/// The slip: the last assume is a copy of a line of a proof above the range. No value is below
/// `low` and above `high`, so no input reaches the assert, and the proof fails as VACUOUS.
pub fn proof_below_the_range_is_vacuous() void {
    const value = sapo.any(u8);
    const low = sapo.any(u8);
    const high = sapo.any(u8);
    sapo.assume(low <= high);
    sapo.assume(value < low);
    sapo.assume(value > high);
    sapo.assert(clamp(value, low, high) == low, "a value below the range gives its low end");
}

/// The proof without the slip.
pub fn proof_below_the_range() void {
    const value = sapo.any(u8);
    const low = sapo.any(u8);
    const high = sapo.any(u8);
    sapo.assume(low <= high);
    sapo.assume(value < low);
    sapo.assert(clamp(value, low, high) == low, "a value below the range gives its low end");
}

/// Checks the clamp of one value, for each place of the value. A proof that keeps the value in
/// one place reaches one branch alone.
fn check_clamp(value: u8, low: u8, high: u8) void {
    const result = clamp(value, low, high);
    if (value < low) {
        sapo.assert(result == low, "a value below the range gives its low end");
    } else if (value > high) {
        sapo.assert(result == high, "a value above the range gives its high end");
    } else {
        sapo.assert(result == value, "a value in the range stays");
    }
}

/// No input of this proof reaches the first two asserts of `check_clamp`, on purpose. The
/// option `.reach_checks = false` keeps those asserts from making the proof vacuous.
pub fn proof_inside_the_range() void {
    const value = sapo.any(u8);
    const low = sapo.any(u8);
    const high = sapo.any(u8);
    sapo.assume(low <= value and value <= high);
    check_clamp(value, low, high);
}

pub const proof_inside_the_range_options: sapo.Options = .{ .reach_checks = false };

/// An automatic proof of `raised`, whose argument no value of `Level.sapo_any` gives.
pub const levels = sapo.automatic(@import("vacuous_levels.zig"), .{});
