//! The replay of a failed proof under `zig test` (decision 14). Outside a proof build,
//! `sapo.any` takes its values from the replay that runs now.

const std = @import("std");
const sapo = @import("sapo.zig");

/// True in a proof build, whose root is sapo's proof root. In any other build, such as a test
/// that calls `replay`, `any` takes its values from the replay (decision 14).
pub const proof_build = @hasDecl(@import("root"), "sapo_proof_root");

/// The values of a replay, and how many the proof took.
const Replay = struct {
    values: []const u64 = &.{},
    taken: usize = 0,
};

/// The replay that runs now. Only `replay` sets it, and a test runs one proof at a time.
var replay_state: Replay = .{};

pub fn replay_next(comptime Unsigned: type) Unsigned {
    if (replay_state.taken == replay_state.values.len) {
        @panic("sapo.replay: the proof takes more inputs than the replay holds, so the replay does not match the proof");
    }
    const value = replay_state.values[replay_state.taken];
    replay_state.taken += 1;
    return std.math.cast(Unsigned, value) orelse
        @panic("sapo.replay: an input does not fit the type that the proof takes, so the replay does not match the proof");
}

/// Runs `proof` with `values`: the inputs of a failure, in the order the proof took them. The
/// report of a failed proof prints a test that calls it, so that `zig test` runs the failure
/// again with Zig's own checks, where a debugger can stop at it. The run must fail: a proof
/// that ends is a panic too, since the replay did not give the failure (decision 14).
pub fn replay(comptime proof: fn () void, values: []const u64) void {
    const taken = replay_taken(proof, values);
    std.debug.panic("sapo.replay: the proof took {d} of {d} inputs and ended with no failure", .{ taken, values.len });
}

/// Runs `proof` with `values`, and returns how many values it took.
pub fn replay_taken(comptime proof: fn () void, values: []const u64) usize {
    if (proof_build) @compileError("sapo.replay: a proof build cannot replay; call it from a test");
    replay_state = .{ .values = values };
    defer replay_state = .{};
    proof();
    return replay_state.taken;
}

test "replay gives any its values in the order the proof takes them" {
    const Proof = struct {
        var seen: [4]u64 = undefined;
        fn run() void {
            seen[0] = sapo.any(u8);
            seen[1] = @intFromBool(sapo.any(bool));
            seen[2] = sapo.any(u32);
            seen[3] = @truncate(sapo.any(u128) >> 64);
        }
    };
    try std.testing.expectEqual(5, replay_taken(Proof.run, &.{ 7, 1, 70000, 9, 3 }));
    try std.testing.expectEqual([4]u64{ 7, 1, 70000, 9 }, Proof.seen);
}

test "replay gives a slice its elements, then its length" {
    const Proof = struct {
        var total: u32 = 0;
        var len: usize = 0;
        fn run() void {
            var storage: [3]u8 = undefined;
            const values = sapo.any_slice(u8, &storage);
            len = values.len;
            total = 0;
            for (values) |value| total += value;
        }
    };
    try std.testing.expectEqual(4, replay_taken(Proof.run, &.{ 5, 6, 7, 2 }));
    try std.testing.expectEqual(2, Proof.len);
    try std.testing.expectEqual(11, Proof.total);
}
