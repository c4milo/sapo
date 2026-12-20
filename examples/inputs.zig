//! Proofs whose failures show how the report gives each input: its value in its own type, then
//! its bits in hexadecimal (decisions 43 and 44). A signed input shows its sign, and an input of
//! an odd width or of more than 64 bits shows the bits of its width alone. The report names a
//! type by its signedness and its width, so a `c_int` shows as an `i32`.

const sapo = @import("sapo");

/// The magnitude of a value, as C's `abs` gives it. The slip: the least `c_int` has no negation in
/// a `c_int`.
fn magnitude(value: c_int) c_int {
    return if (value < 0) -value else value;
}

/// The same magnitude as a `c_uint`, which holds the negation of each `c_int`.
fn magnitude_unsigned(value: c_int) c_uint {
    return @abs(value);
}

pub fn proof_magnitude_unsigned() void {
    const value = sapo.any(c_int);
    sapo.assert(magnitude_unsigned(value) >= @as(c_uint, @intCast(@max(value, 0))), "the magnitude holds the value");
}

pub const proof_magnitude_options: sapo.Options = .{ .should_fail = true };
pub fn proof_magnitude() void {
    _ = magnitude(sapo.any(c_int));
}

/// The velocity of a note one step louder. A velocity of MIDI has 7 bits, so the loudest note,
/// 127, has no louder step.
fn louder(velocity: u7) u7 {
    return velocity + 1;
}

pub const proof_louder_options: sapo.Options = .{ .should_fail = true };
pub fn proof_louder() void {
    _ = louder(sapo.any(u7));
}

/// The offset of the instruction before a jump. An offset of 5 bits runs from -16 to 15, so the
/// least offset has no instruction before it.
fn previous(offset: i5) i5 {
    return offset - 1;
}

pub const proof_previous_options: sapo.Options = .{ .should_fail = true };
pub fn proof_previous() void {
    _ = previous(sapo.any(i5));
}

/// The identifier after an identifier of 128 bits. The largest identifier has none after it.
fn next(identifier: u128) u128 {
    return identifier + 1;
}

pub const proof_next_options: sapo.Options = .{ .should_fail = true };
pub fn proof_next() void {
    _ = next(sapo.any(u128));
}

/// The refund of a change to a balance of 100 bits. The least change has no negation in 100 bits.
fn refund(change: i100) i100 {
    return -change;
}

pub const proof_refund_options: sapo.Options = .{ .should_fail = true };
pub fn proof_refund() void {
    _ = refund(sapo.any(i100));
}

test "replay proof_magnitude" {
    sapo.replay(proof_magnitude, &.{0x80000000});
}

test "replay proof_refund" {
    sapo.replay(proof_refund, &.{ 0x800000000, 0 });
}
