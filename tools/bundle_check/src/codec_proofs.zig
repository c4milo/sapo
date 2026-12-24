//! Six proofs for `tools/bundle_check.sh`. Three prove `midpoint` of the module `codec`: one under
//! MiniSat, which CBMC links, and one each under Kissat and Z3, which CBMC runs as programs of their
//! own. The fourth proves `count_whole`, whose loop has an invariant and calls a function that holds a
//! loop with none (decision 66). The last two write through a pointer that `next_frame` made from an
//! integer (decision 74). CBMC 6.11.0 gives these three the wrong verdict, and the CBMC of the bundle
//! the right one. The replay tests of the file hold one test, which the names of the command line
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

fn count_holds(index: usize, whole: usize, frames: []const [codec.frame_len]u8) bool {
    return index <= frames.len and whole <= index;
}

pub fn proof_count_whole_counts_each_frame_once() void {
    var storage: [6][codec.frame_len]u8 = undefined;
    const frames = sapo.any_slice([codec.frame_len]u8, &storage);
    sapo.assert(codec.count_whole(frames) <= frames.len, "no frame counts twice");
}

pub const proof_count_whole_counts_each_frame_once_options: sapo.Options = .{
    .unwind = codec.frame_len + 1,
    .loop_invariants = &.{sapo.loop_invariant(codec.count_whole, count_holds, .{ .values = &.{ "index", "whole", "frames" } })},
};

/// Writes 1 to the first byte of the second frame, and gives that byte. Gives null at the last frame.
fn written() ?u8 {
    var storage: [2 * codec.frame_len]u8 = @splat(0);
    var place: [*]u8 = &storage;
    if (!codec.next_frame(&place, sapo.any(bool))) return null;
    place[0] = 1;
    return storage[codec.frame_len];
}

pub fn proof_next_frame_takes_the_write() void {
    if (written()) |byte| sapo.assert(byte == 1, "the write is in the second frame");
}

pub fn proof_next_frame_loses_the_write() void {
    if (written()) |byte| sapo.assert(byte == 0, "the second frame stays, which is false");
}

pub const proof_next_frame_loses_the_write_options: sapo.Options = .{ .should_fail = true };

test "midpoint of two equal bounds is the bound" {
    try std.testing.expectEqual(7, codec.midpoint(7, 7));
}
