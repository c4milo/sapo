//! Proofs of `@rem` of a float (decision 45). Zig's C backend calls `fmodf`, `fmod`, `fmodq` or
//! `__fmodh`, and sapo gives each one a body that computes the remainder exactly, as IEEE 754
//! states. So a proof of `@rem` gets the value that Zig gives.

const std = @import("std");
const sapo = @import("sapo");

/// The angle in degrees, from 0 to 360. `@rem` keeps the sign of the angle, so a negative angle
/// takes one turn more. The slip: a small negative remainder plus 360 rounds to 360.
fn wrap_degrees(angle: f32) f32 {
    const turn = @rem(angle, 360.0);
    return if (turn < 0) turn + 360.0 else turn;
}

pub fn proof_wrap_degrees_bounds() void {
    const angle = sapo.any(f32);
    sapo.assume(std.math.isFinite(angle));
    const wrapped = wrap_degrees(angle);
    sapo.assert(wrapped >= 0 and wrapped <= 360, "the wrapped angle is from 0 to 360");
}

pub const proof_wrap_degrees_below_turn_options: sapo.Options = .{ .should_fail = true };
pub fn proof_wrap_degrees_below_turn() void {
    const angle = sapo.any(f32);
    sapo.assume(std.math.isFinite(angle));
    sapo.assert(wrap_degrees(angle) < 360, "the wrapped angle is less than 360");
}

/// 7 rem 3 is 1 in each float type. CBMC's own `fmod` and `fmodf` give 0, and CBMC has no body for
/// `__fmodh` and `fmodq`.
pub fn proof_seven_rem_three() void {
    inline for (.{ f16, f32, f64, f128 }) |Float| {
        const seven = sapo.any(Float);
        sapo.assume(seven == 7);
        sapo.assert(@rem(seven, 3) == 1, "7 rem 3 is 1");
    }
}

/// A proof with an `.unwind` of its own still runs each loop of the remainder to its end.
pub const proof_rem_under_unwind_options: sapo.Options = .{ .unwind = 2 };
pub fn proof_rem_under_unwind() void {
    const ten = sapo.any(f64);
    sapo.assume(ten == 10);
    sapo.assert(@rem(ten, 4) == 2, "10 rem 4 is 2");
}

test "replay proof_wrap_degrees_below_turn" {
    sapo.replay(proof_wrap_degrees_below_turn, &.{0xa000080c});
}
