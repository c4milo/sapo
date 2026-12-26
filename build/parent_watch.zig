//! The end of a build runner whose `zig` ended (decision 75). `zig` starts the build runner and waits for it. An
//! editor or a CI job often stops `zig` alone, and the build runner then goes on: it starts the steps that
//! waited, and with `--watch` it never ends. So each run of proofs depends on a step that starts one thread for
//! the build runner, which ends it when its parent changed. The drivers that it started then end too.
//!
//! The system gives a process whose parent ended another parent, on macOS and Linux.

const std = @import("std");
const builtin = @import("builtin");

/// How often the thread reads the parent: as often as the driver reads its own.
const sample_ms = 100;

/// The exit status of a build runner that stopped so: the one of a build that failed. No `zig` reads it.
const exit_stopped = 1;

const has_parent = builtin.os.tag != .windows;

const ParentWatch = struct {
    step: std.Build.Step,
    parent: if (has_parent) std.posix.pid_t else void,
};

/// Whether the build runner has its thread. Each run of proofs has a step of its own, and `--watch` runs a step
/// again.
var is_watched: std.atomic.Value(bool) = .init(false);

/// The step. It reads the parent now, before any step of the build runs.
pub fn add(b: *std.Build) *std.Build.Step {
    const watch = b.allocator.create(ParentWatch) catch @panic("OOM");
    watch.* = .{
        .step = .init(.{ .id = .custom, .name = "sapo watch zig", .owner = b, .makeFn = make }),
        .parent = if (has_parent) std.posix.getppid() else {},
    };
    return &watch.step;
}

fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) anyerror!void {
    _ = options;
    const watch: *ParentWatch = @fieldParentPtr("step", step);
    if (!has_parent or is_watched.swap(true, .monotonic)) return;
    const thread = try std.Thread.spawn(.{}, follow, .{ step.owner.graph.io, watch.parent });
    thread.detach();
}

/// Reads the parent while the build runner runs, and ends the build runner when it changed.
fn follow(io: std.Io, parent: std.posix.pid_t) void {
    const pause: std.Io.Clock.Duration = .{ .raw = .fromMilliseconds(sample_ms), .clock = .awake };
    while (std.posix.getppid() == parent) pause.sleep(io) catch return;
    std.process.exit(exit_stopped);
}
