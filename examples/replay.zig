//! Proofs that fail, each with the test that its report prints. `zig build examples` proves the
//! proofs, then runs each test natively and expects the same failure: an integer overflow, and a
//! failed `sapo.assert`.

const sapo = @import("sapo");

fn midpoint_naive(low: u32, high: u32) u32 {
    return (low + high) / 2;
}

pub fn proof_midpoint_naive_overflows() void {
    _ = midpoint_naive(sapo.any(u32), sapo.any(u32));
}

pub const proof_midpoint_naive_overflows_options: sapo.Options = .{ .should_fail = true };

test "replay proof_midpoint_naive_overflows" {
    sapo.replay(proof_midpoint_naive_overflows, &.{ 0x80000000, 0x80000001 });
}

pub fn proof_value_is_not_seven() void {
    const value = sapo.any(u8);
    sapo.assert(value != 7, "the value is not 7");
}

pub const proof_value_is_not_seven_options: sapo.Options = .{ .should_fail = true };

test "replay proof_value_is_not_seven" {
    sapo.replay(proof_value_is_not_seven, &.{0x7});
}
