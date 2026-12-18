//! Two proofs for `tools/bundle_check.sh`: one under MiniSat, which CBMC links, and one under
//! Kissat, which CBMC runs as a program of its own.

const sapo = @import("sapo");

fn midpoint(low: u16, high: u16) u16 {
    return low + (high - low) / 2;
}

pub fn proof_midpoint_stays_between() void {
    const low = sapo.any(u16);
    const high = sapo.any(u16);
    sapo.assume(low <= high);
    const middle = midpoint(low, high);
    sapo.assert(low <= middle and middle <= high, "the midpoint lies between the bounds");
}

pub fn proof_midpoint_stays_between_under_kissat() void {
    proof_midpoint_stays_between();
}

pub const proof_midpoint_stays_between_under_kissat_options: sapo.Options = .{ .solver = .kissat };
