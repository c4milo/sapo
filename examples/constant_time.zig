//! A comparison of two secrets, such as two message authentication codes or two session tokens.
//! A comparison that returns at the first byte that differs takes less time for a wrong guess
//! that starts wrong, and an attacker can measure that. So the comparison reads every byte, and
//! keeps the differences in one value with `|=`.
//!
//! Sapo proves the answer of such a function, not its time. The technique: compare it with the
//! plain comparison of the standard library, over each pair of inputs up to a length. A slip
//! that keeps the answer right for most inputs, such as `=` in place of `|=`, shows up as a
//! pair of inputs and the line of the failed assertion.

const std = @import("std");
const sapo = @import("sapo");

/// The longest secret that the proofs compare.
const secret_len_max = 8;

/// True when `a` and `b` hold the same bytes. The loop reads every byte, and no branch reads
/// the value of a byte.
fn equal_constant_time(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var difference: u8 = 0;
    for (a, b) |left, right| difference |= left ^ right;
    return difference == 0;
}

/// A slip: `=` in place of `|=` keeps the difference of the last byte alone.
fn equal_last_byte(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var difference: u8 = 0;
    for (a, b) |left, right| difference = left ^ right;
    return difference == 0;
}

/// The comparison agrees with `std.mem.eql` on each pair of inputs. `for (a, b)` is a Zig safety
/// check that the lengths are equal, and the proof shows that the check of `a.len` before it
/// keeps it from failing.
pub fn proof_equal_matches_std_mem_eql() void {
    var left: [secret_len_max]u8 = undefined;
    var right: [secret_len_max]u8 = undefined;
    const a = sapo.any_slice(u8, &left);
    const b = sapo.any_slice(u8, &right);
    const equal = equal_constant_time(a, b);
    sapo.assert(equal == std.mem.eql(u8, a, b), "the comparison agrees with std.mem.eql");
    sapo.cover(equal and a.len == secret_len_max, "two secrets of the longest length can be equal");
}

pub const proof_equal_matches_std_mem_eql_options: sapo.Options = .{ .unwind = secret_len_max + 1 };

/// The slip accepts a wrong secret whose last byte is right.
pub fn proof_equal_last_byte_accepts_a_wrong_secret() void {
    var left: [secret_len_max]u8 = undefined;
    var right: [secret_len_max]u8 = undefined;
    const a = sapo.any_slice(u8, &left);
    const b = sapo.any_slice(u8, &right);
    sapo.assert(equal_last_byte(a, b) == std.mem.eql(u8, a, b), "the comparison agrees with std.mem.eql");
}

pub const proof_equal_last_byte_accepts_a_wrong_secret_options: sapo.Options = .{
    .unwind = secret_len_max + 1,
    .should_fail = true,
};
