//! The replay of a failed proof under `zig test` (decision 14). Outside a proof build,
//! `sapo.any` takes its values from the replay that runs now.

const std = @import("std");
const sapo = @import("sapo.zig");

/// True in a proof build, whose root is Sapo's proof root. In any other build, such as a test
/// that calls `replay`, `any` takes its values from the replay (decision 14).
pub const proof_build = @hasDecl(@import("root"), "sapo_proof_root");

/// The bytes of new memory that one replay can give `sapo.any_new_slice` (decision 32).
pub const replay_memory_bytes_max = 64 * 1024;
/// The largest alignment of an element that a replay gives `sapo.any_new_slice`.
pub const replay_memory_alignment_max = 64;

/// The values of a replay, how many the proof took, and the bytes of new memory it took.
const Replay = struct {
    values: []const u64 = &.{},
    taken: usize = 0,
    memory_len: usize = 0,
};

/// The replay that runs now. Only `replay` sets it, and a test runs one proof at a time.
var replay_state: Replay = .{};
/// The new memory of the replay that runs now.
var replay_memory_bytes: [replay_memory_bytes_max]u8 align(replay_memory_alignment_max) = undefined;

/// New memory for `len_max` values of `T`, which no earlier call of the replay gave.
pub fn replay_memory(comptime T: type, comptime len_max: usize) [*]T {
    if (@alignOf(T) > replay_memory_alignment_max) @compileError("sapo.any_new_slice: a replay gives no alignment above replay_memory_alignment_max");
    const start = std.mem.alignForward(usize, replay_state.memory_len, @alignOf(T));
    if (start + len_max * @sizeOf(T) > replay_memory_bytes_max) {
        @panic("sapo.replay: the proof takes more new memory than replay_memory_bytes_max");
    }
    replay_state.memory_len = start + len_max * @sizeOf(T);
    return @ptrCast(@alignCast(replay_memory_bytes[start..].ptr));
}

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

test "replay gives each new slice memory of its own" {
    const Proof = struct {
        var first: []u16 = &.{};
        var second: []u16 = &.{};
        fn run() void {
            first = sapo.any_new_slice(u16, 2);
            second = sapo.any_new_slice(u16, 2);
        }
    };
    try std.testing.expectEqual(6, replay_taken(Proof.run, &.{ 5, 6, 2, 7, 8, 1 }));
    try std.testing.expectEqualSlices(u16, &.{ 5, 6 }, Proof.first);
    try std.testing.expectEqualSlices(u16, &.{7}, Proof.second);
    try std.testing.expect(@intFromPtr(Proof.first.ptr) + 2 * @sizeOf(u16) <= @intFromPtr(Proof.second.ptr));
    try std.testing.expectEqual(0, @intFromPtr(Proof.first.ptr) % @alignOf(u16));
}

test "replay aligns each new slice for its type, and gives the whole buffer" {
    const Proof = struct {
        var word: []u64 = &.{};
        fn run() void {
            _ = sapo.any_new_slice(u8, 1);
            word = sapo.any_new_slice(u64, 1);
        }
    };
    try std.testing.expectEqual(4, replay_taken(Proof.run, &.{ 1, 1, 9, 1 }));
    try std.testing.expectEqual(0, @intFromPtr(Proof.word.ptr) % @alignOf(u64));
    try std.testing.expectEqualSlices(u64, &.{9}, Proof.word);
    // A block makes its own value and takes no input, so one slice of them fills the buffer.
    const Block = struct {
        bytes: [1024]u8,
        pub fn sapo_any() @This() {
            return .{ .bytes = @splat(0) };
        }
    };
    const Full = struct {
        fn run() void {
            _ = sapo.any_new_slice(Block, replay_memory_bytes_max / @sizeOf(Block));
        }
    };
    try std.testing.expectEqual(1, replay_taken(Full.run, &.{0}));
}

test "replay gives a sentinel slice its values, its length and its sentinel" {
    const Proof = struct {
        var storage: [3]u8 = undefined;
        var held: [:0]u8 = undefined;
        var wide: [:0xffff]u16 = undefined;
        fn run() void {
            held = sapo.any_sentinel_slice(u8, 0, &storage);
            wide = sapo.any_new_sentinel_slice(u16, 0xffff, 2);
        }
    };
    try std.testing.expectEqual(6, replay_taken(Proof.run, &.{ 5, 0, 2, 7, 8, 1 }));
    // An element before the sentinel may hold the sentinel's value (decision 40).
    try std.testing.expectEqualSlices(u8, &.{ 5, 0 }, Proof.held);
    try std.testing.expectEqual(0, Proof.storage[2]);
    try std.testing.expectEqualSlices(u16, &.{7}, Proof.wide);
    try std.testing.expectEqual(0xffff, Proof.wide.ptr[1]);
}
