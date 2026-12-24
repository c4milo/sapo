//! The code that `codec_proofs.zig` proves, in a module of its own, as the README's Install
//! step has it.

/// The point halfway between `low` and `high`. `high` must not be less than `low`.
pub fn midpoint(low: u16, high: u16) u16 {
    return low + (high - low) / 2;
}

/// The bytes of a frame: three of data, and one that brings their sum to 0.
pub const frame_len = 4;

/// Moves `place` past one frame by its address, or gives false for the last frame and leaves it.
pub fn next_frame(place: *[*]u8, last: bool) bool {
    if (last) return false;
    place.* = @ptrFromInt(@intFromPtr(place.*) + frame_len);
    return true;
}

/// The sum of the bytes of `frame`, modulo 256.
fn sum_of(frame: *const [frame_len]u8) u8 {
    var sum: u8 = 0;
    for (frame) |byte| sum +%= byte;
    return sum;
}

/// The count of the frames whose sum is 0. Its loop calls a function that holds a loop.
pub fn count_whole(frames: []const [frame_len]u8) usize {
    var whole: usize = 0;
    var index: usize = 0;
    while (index < frames.len) : (index += 1) {
        if (sum_of(&frames[index]) == 0) whole += 1;
    }
    return whole;
}
