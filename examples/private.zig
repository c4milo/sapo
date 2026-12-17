//! A source file that holds proofs of its own private functions, in `pub const proofs` (decision
//! 18). A proof file outside this file could call only `average`, its public function.

const sapo = @import("sapo");

/// The average of two bytes, rounded down. It cannot overflow.
pub fn average(a: u8, b: u8) u8 {
    return @intCast(sum(a, b) / 2);
}

fn sum(a: u8, b: u8) u16 {
    return @as(u16, a) + b;
}

/// The sum of two bytes in one byte, which overflows above 255.
fn sum_narrow(a: u8, b: u8) u8 {
    return a + b;
}

pub const proofs = struct {
    pub fn proof_sum_fits_in_nine_bits() void {
        const total = sum(sapo.any(u8), sapo.any(u8));
        sapo.assert(total <= 510, "the sum of two bytes is at most 510");
    }

    pub fn proof_sum_narrow_overflows() void {
        _ = sum_narrow(sapo.any(u8), sapo.any(u8));
    }
    pub const proof_sum_narrow_overflows_options: sapo.Options = .{ .should_fail = true };
};

test "replay proof_sum_narrow_overflows" {
    sapo.replay(proofs.proof_sum_narrow_overflows, &.{ 0x80, 0x80 });
}
