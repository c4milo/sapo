//! The end of a driver whose `zig build` ended (decision 75). `zig` starts the build runner, and the build runner
//! starts the driver. An editor or a CI job often stops `zig` alone, and the build runner and the driver then go
//! on. So the driver reads its parent, and the parent of that one, and stops when one of them changed.
//!
//! The system gives a process whose parent ended another parent, on macOS and Linux.

const std = @import("std");
const Io = std.Io;
const memory = @import("memory.zig");
const running = @import("running.zig");
const cbmc_process = @import("cbmc_process.zig");

/// The argument of `sapo verify` that asks for it. The build gives it, and a person who starts the driver by hand
/// does not need it.
pub const argument = "--stop-with-build";

/// The exit status of a driver that stopped so: the one of a driver that cannot run.
const exit_stopped = 2;

/// The build runner and `zig`.
const Parents = struct {
    parent: memory.Id,
    /// Null when the system does not say.
    grandparent: ?memory.Id,

    fn read(io: Io) Parents {
        const parent = std.posix.getppid();
        return .{ .parent = parent, .grandparent = memory.parent_of(io, parent) };
    }

    /// Whether `now` shows that one of `before` ended. A read that gave no parent shows nothing.
    fn ended(before: Parents, now: Parents) bool {
        if (now.parent != before.parent) return true;
        const first = before.grandparent orelse return false;
        return first != (now.grandparent orelse return false);
    }
};

/// Starts the thread that reads the parents while the driver runs.
pub fn watch(io: Io) std.Thread.SpawnError!void {
    const thread = try std.Thread.spawn(.{}, follow, .{ io, Parents.read(io) });
    thread.detach();
}

/// Reads the parents as often as the driver reads the memory of a run. The driver ends with no report, and keeps no
/// result of a run that it stopped.
fn follow(io: Io, before: Parents) void {
    const pause: Io.Clock.Duration = .{ .raw = .fromMilliseconds(cbmc_process.sample_ms), .clock = .awake };
    while (!before.ended(.read(io))) pause.sleep(io) catch return;
    running.stop_all();
    std.process.exit(exit_stopped);
}

// Tests. `under_test.zig` holds those that end a parent.

const testing = std.testing;

test "ended tells a parent and a grandparent that changed, and passes over one that the system did not give" {
    const before: Parents = .{ .parent = 41, .grandparent = 40 };
    try testing.expect(!before.ended(.{ .parent = 41, .grandparent = 40 }));
    try testing.expect(before.ended(.{ .parent = 1, .grandparent = 0 }));
    try testing.expect(before.ended(.{ .parent = 1, .grandparent = 40 }));
    try testing.expect(before.ended(.{ .parent = 41, .grandparent = 1 }));
    try testing.expect(!before.ended(.{ .parent = 41, .grandparent = null }));
    const unknown: Parents = .{ .parent = 41, .grandparent = null };
    try testing.expect(!unknown.ended(.{ .parent = 41, .grandparent = 1 }));
    try testing.expect(unknown.ended(.{ .parent = 1, .grandparent = null }));
}

test "read gives the parent of this process and the parent of that one" {
    const parents: Parents = .read(testing.io);
    try testing.expectEqual(std.posix.getppid(), parents.parent);
    try testing.expect(parents.grandparent != null);
}
