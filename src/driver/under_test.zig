//! The tests that stop a driver, or a process above it, while the driver runs a program (decision 75). Each
//! starts the driver that the build gives, over a C file that holds a manifest alone. Its CBMC is a script that
//! writes its process id and its parent's, and then sleeps, so the driver waits for the version of CBMC.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const memory = @import("memory.zig");
const parents = @import("parents.zig");
const preprocess = @import("preprocess.zig");

const testing = std.testing;
const driver = @import("test_programs").driver;

/// A CBMC that sleeps for longer than a test takes. `exec` keeps the process id. The second name of the file shows
/// that the first one is whole.
const script = "#!/bin/sh\nhere=${0%/*}\necho \"$$ $PPID \" > \"$here/ids\"\nmv \"$here/ids\" \"$here/started\"\nexec sleep 30\n";

const c_text =
    \\#define root_sapo_manifest__1 sapo_manifest
    \\#define root_sapo_architecture__2 sapo_architecture
    \\struct arr_9_u8_1 const root_sapo_manifest__1 = {"proof_a unwind=null should_fail=false solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\n"};
    \\struct arr_6_u8_1 const root_sapo_architecture__2 = {"x86_64"};
    \\
;

/// How often a test looks, and how many times: for 10 s.
const poll_interval_ms = 20;
const polls_max = 500;

/// The process that a test stops.
const Stopped = enum { driver, build_runner, zig };

/// Starts the driver as `sh`, as the build runner, starts it, which another `sh`, as `zig`, starts. Stops
/// `stopped`, and requires the driver and its CBMC to end.
fn expect_end(stopped: Stopped, signal: std.posix.SIG) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = c_text });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.ll", .data = "define void @a() {\n}\n" });
    _ = try preprocess.write_executable(arena, testing.io, root, "cbmc", script);
    const verify = try std.fmt.allocPrint(arena, "{0s} verify --c={1s}/proofs.c --ir={1s}/proofs.ll --zig-lib=/lib " ++
        "--memory-slots={1s}/slots --cbmc={1s}/cbmc {2s}", .{ driver, root, parents.argument });
    const runner = try std.fmt.allocPrint(arena, "{s} & echo $$ > {s}/runner; wait", .{ verify, root });
    const zig = try std.fmt.allocPrint(arena, "sh -c '{s}' & wait", .{runner});
    var top = try std.process.spawn(testing.io, .{ .argv = &.{ "/bin/sh", "-c", zig }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    defer top.kill(testing.io);
    const ids = try started(arena, tmp.dir);
    const runner_text = try tmp.dir.readFileAlloc(testing.io, "runner", arena, .limited(64));
    try std.posix.kill(switch (stopped) {
        .driver => ids[1],
        .build_runner => try std.fmt.parseInt(memory.Id, std.mem.trimEnd(u8, runner_text, "\n"), 10),
        .zig => top.id.?,
    }, signal);
    for (ids) |id| try expect_gone(id);
}

/// The process ids of the script and of the driver, once the script started.
fn started(arena: Allocator, directory: Io.Dir) ![2]memory.Id {
    for (0..polls_max) |_| {
        const text = directory.readFileAlloc(testing.io, "started", arena, .limited(64)) catch |failure| switch (failure) {
            error.FileNotFound => {
                try pause();
                continue;
            },
            else => return failure,
        };
        var ids: [2]memory.Id = undefined;
        try testing.expectEqual(2, memory.parse_children(text, &ids).len);
        return ids;
    }
    return error.TestDriverDidNotStart;
}

/// Waits for the end of process `id`. A process that ended keeps no memory, even while no parent asked for its
/// status.
fn expect_gone(id: memory.Id) !void {
    for (0..polls_max) |_| {
        if (memory.read(testing.io, id) == null) return;
        try pause();
    }
    std.posix.kill(id, .KILL) catch {};
    return error.TestProcessWentOn;
}

fn pause() !void {
    try testing.io.sleep(.fromMilliseconds(poll_interval_ms), .awake);
}

test "CBMC ends with a driver that a signal stops" {
    try expect_end(.driver, .TERM);
    try expect_end(.driver, .HUP);
    // macOS cannot tell CBMC that a driver ended by SIGKILL.
    if (builtin.os.tag == .linux) try expect_end(.driver, .KILL);
}

test "the driver and CBMC end with the build runner, and with zig" {
    try expect_end(.build_runner, .KILL);
    try expect_end(.zig, .KILL);
}
