//! Proofs of conversions between integers and floats (decision 42). Zig's C backend calls a
//! function of compiler-rt for each conversion, and sapo gives each one the C cast as its body.
//! CBMC computes the cast as IEEE 754 does, so a proof gets the value that Zig gives.

const sapo = @import("sapo");

/// The byte of a percent from 0 to 100. A NaN is not at least 0, so it gives 0: Zig 0.16.0's check
/// of `@intFromFloat` does not catch a NaN. The slip: 100 times 2.56 is 256, which no `u8` holds.
fn percent_byte(percent: f64) u8 {
    if (!(percent >= 0)) return 0;
    if (percent > 100) return 255;
    return @intFromFloat(percent * 2.56);
}

/// The same function with the factor 2.55. In an `f64`, 100 times 2.55 is 254.99999999999997,
/// which a `u8` holds.
fn percent_byte_checked(percent: f64) u8 {
    if (!(percent >= 0)) return 0;
    if (percent > 100) return 255;
    return @intFromFloat(percent * 2.55);
}

pub fn proof_percent_byte_checked() void {
    _ = percent_byte_checked(sapo.any(f64));
}

pub fn proof_percent_byte() void {
    _ = percent_byte(sapo.any(f64));
}

/// An `f64` holds each `u32`, so each one comes back.
pub fn proof_u32_comes_back_through_f64() void {
    const value = sapo.any(u32);
    const wide: f64 = @floatFromInt(value);
    sapo.assert(@as(u32, @intFromFloat(wide)) == value, "a u32 comes back through an f64");
}

/// An `f32` holds 24 bits of significand, so a larger `u32` can round to another value.
pub const proof_u32_comes_back_through_f32_options: sapo.Options = .{ .should_fail = true };
pub fn proof_u32_comes_back_through_f32() void {
    const value = sapo.any(u32);
    const narrow: f32 = @floatFromInt(value);
    sapo.assert(@as(u64, @intFromFloat(narrow)) == value, "a u32 comes back through an f32");
}

/// CBMC has no model of `tan`, so sapo gives it bounds: NaN for NaN and the infinities, 0 for 0,
/// and a finite value for each other input (decision 42).
pub fn proof_tan_keeps_zero() void {
    const angle = sapo.any(f64);
    sapo.assume(angle == 0);
    sapo.assert(@tan(angle) == 0, "the tangent of 0 is 0");
}

test "replay proof_percent_byte" {
    sapo.replay(proof_percent_byte, &.{0x4059000000000000});
}
