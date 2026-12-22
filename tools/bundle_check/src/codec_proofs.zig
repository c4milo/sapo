//! Three proofs for `tools/bundle_check.sh`: one under MiniSat, which CBMC links, and one each
//! under Kissat and Z3, which CBMC runs as programs of their own. Each proves `midpoint` of the
//! module `codec`. The replay tests of the file hold one test, which the names of the command line
//! filter.

const std = @import("std");
const codec = @import("codec");
const sapo = @import("sapo");

pub fn proof_midpoint_stays_between() void {
    const low = sapo.any(u16);
    const high = sapo.any(u16);
    sapo.assume(low <= high);
    const middle = codec.midpoint(low, high);
    sapo.assert(low <= middle and middle <= high, "the midpoint lies between the bounds");
}

pub fn proof_midpoint_stays_between_under_kissat() void {
    proof_midpoint_stays_between();
}

pub const proof_midpoint_stays_between_under_kissat_options: sapo.Options = .{ .solver = .kissat };

pub fn proof_midpoint_stays_between_under_z3() void {
    proof_midpoint_stays_between();
}

pub const proof_midpoint_stays_between_under_z3_options: sapo.Options = .{ .solver = .z3 };

test "midpoint of two equal bounds is the bound" {
    try std.testing.expectEqual(7, codec.midpoint(7, 7));
}
