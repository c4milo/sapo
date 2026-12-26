//! The programs that the driver runs now, so that a driver that stops can stop them first (decision 75).
//!
//! - macOS cannot tell a process that its parent ended. So the driver catches SIGTERM, SIGINT and SIGHUP
//!   there, sends SIGTERM to each program, and then ends by the signal that it got.
//! - On Linux the kernel stops the programs (`under.zig`), and the driver catches no signal.
//! - `parents.zig` stops the programs on both systems.
//!
//! A signal handler reads the list, so the list is a fixed array of atomic values, and a program is on it from
//! its start to its end.

const std = @import("std");
const builtin = @import("builtin");
const posix = std.posix;
const memory = @import("memory.zig");
const memory_slots = @import("memory_slots.zig");

/// The most programs that the driver runs at once: one for each slot of memory, and one that asks for the
/// version of a program, which holds no slot.
const running_max = memory_slots.slots_max + 1;

/// A place with no program. No process that the driver starts has this id.
const none: memory.Id = 0;

const Place = std.atomic.Value(memory.Id);

/// The process id of each program that runs. The threads of the driver share it, as the handler does.
var places: [running_max]Place = @splat(.init(none));

/// A program on the list.
pub const Running = struct {
    place: ?*Place,

    /// Takes the program off the list. The caller does so before it waits for the end of the process, since the
    /// system can then give its id to another process. A second call does nothing.
    pub fn remove(running: *Running) void {
        const place = running.place orelse return;
        place.store(none, .release);
        running.place = null;
    }
};

/// Puts process `pid` on the list.
pub fn add(pid: memory.Id) Running {
    std.debug.assert(pid != none);
    for (&places) |*place| {
        if (place.cmpxchgStrong(none, pid, .acq_rel, .monotonic) == null) return .{ .place = place };
    }
    unreachable; // Each program holds a slot of memory, and there is a place for each slot.
}

/// Sends SIGTERM to each program on the list. A signal handler may call it.
pub fn stop_all() void {
    for (&places) |*place| {
        const pid = place.load(.acquire);
        if (pid != none) posix.kill(pid, .TERM) catch {};
    }
}

/// The signals that end a driver, and that it can catch: of `kill`, of Ctrl-C, and of a terminal that closes.
const caught = [_]posix.SIG{ .TERM, .INT, .HUP };

/// Catches the signals that end the driver, on a system that does not stop its programs then.
pub fn catch_signals() void {
    if (builtin.os.tag == .linux) return;
    for (caught) |signal| catch_signal(signal);
}

/// `nohup` starts a program that ignores SIGHUP, and such a signal stays ignored.
fn catch_signal(signal: posix.SIG) void {
    // The handler runs once. The system then gives the signal its default action again.
    const action: posix.Sigaction = .{ .handler = .{ .handler = handle }, .mask = posix.sigemptyset(), .flags = posix.SA.RESETHAND };
    var before: posix.Sigaction = undefined;
    posix.sigaction(signal, &action, &before);
    if (before.handler.handler == posix.SIG.IGN) posix.sigaction(signal, &before, null);
}

fn handle(signal: posix.SIG) callconv(.c) void {
    stop_all();
    // The signal waits until the handler returns, and then ends the driver.
    posix.raise(signal) catch {};
}

// Tests.

const testing = std.testing;

fn start_sleep() !std.process.Child {
    return std.process.spawn(testing.io, .{ .argv = &.{ "sleep", "30" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
}

test "stop_all ends each program on the list, and no program that was taken off" {
    var first = try start_sleep();
    defer first.kill(testing.io);
    var second = try start_sleep();
    defer second.kill(testing.io);
    var left = try start_sleep();
    defer left.kill(testing.io);
    var on_list = [_]Running{ add(first.id.?), add(second.id.?), add(left.id.?) };
    defer for (&on_list) |*one| one.remove();
    on_list[2].remove();
    on_list[2].remove();
    stop_all();
    on_list[0].remove();
    on_list[1].remove();
    try testing.expectEqual(posix.SIG.TERM, (try first.wait(testing.io)).signal);
    try testing.expectEqual(posix.SIG.TERM, (try second.wait(testing.io)).signal);
    try testing.expect(memory.read(testing.io, left.id.?) != null);
}
