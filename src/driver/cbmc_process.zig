//! One run of CBMC under a time limit and a memory limit (decision 19). It is a piece of
//! `cbmc.zig`.
//!
//! The driver waits for CBMC's output in slices of `sample_ms`. After each slice it reads the
//! memory of the run, and adds the output that it holds from the run. It stops the run when that
//! sum passes the memory limit, or when the time passes the time limit. A run can pass its memory
//! limit by what CBMC allocates in one slice.
//!
//! A run ends with the driver too (decision 75): `under.zig` starts it so on Linux, and it is on the list of
//! `running.zig` until it ends.
//!
//! The memory of a run counts the programs that CBMC starts, such as Kissat (decision 13). A run
//! that the driver stops ends with each of them, so no solver goes on past a limit.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const memory = @import("memory.zig");
const running = @import("running.zig");
const under = @import("under.zig");

/// The milliseconds between two reads of a run's memory.
pub const sample_ms = 100;

/// The bytes that each read of CBMC's output asks room for.
const read_reserve_len = 64;

pub const Limits = struct {
    /// The seconds the run may take; 0 for no limit.
    timeout_seconds: u32,
    /// The bytes of memory the run may hold, with the output that the driver holds from it.
    memory_bytes: u64,
    /// The bytes of output that the run may write to each of stdout and stderr.
    output_len_max: usize,
};

/// How a run ended.
pub const Ending = enum {
    /// CBMC exited, and wrote what `stdout` and `stderr` hold.
    exited,
    /// The driver stopped CBMC at the time limit.
    timed_out,
    /// The driver stopped CBMC when its memory passed the limit.
    memory_passed,
};

pub const Result = struct {
    ending: Ending,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    /// The largest memory of the run, with its output, at a read, in bytes. On macOS and Linux the
    /// system's own peak of the run counts too.
    peak_bytes: u64,
    /// Whether the program exited with status 0. CBMC exits with 10 when a property fails, so the
    /// driver reads CBMC's report, not this. The steps before CBMC must succeed.
    succeeded: bool = false,
};

pub const Error = error{StreamTooLong} || std.process.SpawnError || under.Failure ||
    Io.File.MultiReader.UnendingError || Io.Timeout.Error || Allocator.Error;

/// Runs `argv` and collects its output, under `limits`. The run's environment is `environ_map`,
/// or the driver's own when it is null.
pub fn run(
    arena: Allocator,
    io: Io,
    argv: []const []const u8,
    environ_map: ?*const std.process.Environ.Map,
    limits: Limits,
) Error!Result {
    assert(limits.memory_bytes > 0);
    var child = try std.process.spawn(io, .{
        .argv = try under.argv_of(arena, argv),
        .environ_map = environ_map,
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .pipe,
    });
    defer child.kill(io);
    var on_list = running.add(child.id.?);
    defer on_list.remove();

    var buffer: Io.File.MultiReader.Buffer(2) = undefined;
    var reader: Io.File.MultiReader = undefined;
    reader.init(arena, io, buffer.toStreams(), &.{ child.stdout.?, child.stderr.? });
    defer reader.deinit();

    const pid = child.id.?;
    errdefer stop(io, pid);
    const started = Io.Timestamp.now(io, .awake);
    var peak_bytes: u64 = 0;
    while (true) {
        const ended = try wait_slice(&reader, limits.output_len_max);
        // The status of a process that exited still holds its peak on macOS, so read it once more.
        if (memory.read_run(io, pid)) |usage| {
            const held_bytes = usage.current_bytes + output_len(&reader);
            peak_bytes = @max(peak_bytes, usage.peak_bytes, held_bytes);
            if (held_bytes > limits.memory_bytes) {
                stop(io, pid);
                return .{ .ending = .memory_passed, .peak_bytes = peak_bytes };
            }
        }
        if (ended) break;
        if (past_time_limit(io, started, limits.timeout_seconds)) {
            stop(io, pid);
            return .{ .ending = .timed_out, .peak_bytes = peak_bytes };
        }
    }
    try reader.checkAnyError();
    on_list.remove();
    const term = try child.wait(io);
    const stderr = try reader.toOwnedSlice(1);
    if (under.failure_of(stderr)) |failure| return failure;
    return .{
        .ending = .exited,
        .stdout = try reader.toOwnedSlice(0),
        .stderr = stderr,
        .peak_bytes = peak_bytes,
        .succeeded = term == .exited and term.exited == 0,
    };
}

/// Stops a run: CBMC and each program that it started. SIGSTOP holds CBMC first, so that it starts
/// no program between the read of its children and their end. The `kill` of `run` then waits for
/// CBMC.
fn stop(io: Io, pid: memory.Id) void {
    std.posix.kill(pid, .STOP) catch return;
    var buffer: [memory.children_max]memory.Id = undefined;
    for (memory.children(io, pid, &buffer)) |child| std.posix.kill(child, .KILL) catch {};
    std.posix.kill(pid, .KILL) catch {};
}

/// Waits up to `sample_ms` for output, and returns whether both streams ended.
fn wait_slice(reader: *Io.File.MultiReader, output_len_max: usize) Error!bool {
    const slice: Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(sample_ms), .clock = .awake } };
    reader.fill(read_reserve_len, slice) catch |failure| switch (failure) {
        error.EndOfStream => return true,
        error.Timeout => return false,
        else => |other| return other,
    };
    for (0..2) |index| {
        if (reader.reader(index).buffered().len > output_len_max) return error.StreamTooLong;
    }
    return false;
}

/// The bytes of output that the driver holds from the run.
fn output_len(reader: *Io.File.MultiReader) u64 {
    return reader.reader(0).buffered().len + reader.reader(1).buffered().len;
}

fn past_time_limit(io: Io, started: Io.Timestamp, timeout_seconds: u32) bool {
    if (timeout_seconds == 0) return false;
    const elapsed = started.untilNow(io, .awake);
    return elapsed.nanoseconds >= @as(i96, timeout_seconds) * std.time.ns_per_s;
}

// Tests. /bin/sh runs each script.

const testing = std.testing;

/// The memory limit of a test whose run must not pass it.
const roomy_bytes = 1024 * memory.mib_bytes;

fn run_script(arena: Allocator, script: []const u8, limits: Limits) !Result {
    return run(arena, testing.io, &.{ "/bin/sh", "-c", script }, null, limits);
}

test "run collects the output of a run that writes after a few slices" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const result = try run_script(arena_state.allocator(), "echo first; sleep 0.35; echo second; echo error >&2", .{
        .timeout_seconds = 10,
        .memory_bytes = roomy_bytes,
        .output_len_max = 1024,
    });
    try testing.expectEqual(Ending.exited, result.ending);
    try testing.expectEqualStrings("first\nsecond\n", result.stdout);
    try testing.expectEqualStrings("error\n", result.stderr);
    try testing.expect(result.peak_bytes > 0);
    try testing.expect(result.succeeded);
}

test "run gives the error of a program that does not start" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const limits: Limits = .{ .timeout_seconds = 10, .memory_bytes = roomy_bytes, .output_len_max = 1024 };
    try testing.expectError(error.FileNotFound, run(arena_state.allocator(), testing.io, &.{"/no/such/program"}, null, limits));
}

test "run tells a run that exits with a status other than 0" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const result = try run_script(arena_state.allocator(), "exit 10", .{
        .timeout_seconds = 10,
        .memory_bytes = roomy_bytes,
        .output_len_max = 1024,
    });
    try testing.expectEqual(Ending.exited, result.ending);
    try testing.expect(!result.succeeded);
}

test "run stops a run at the time limit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const started = Io.Timestamp.now(testing.io, .awake);
    const result = try run_script(arena_state.allocator(), "sleep 30", .{
        .timeout_seconds = 1,
        .memory_bytes = roomy_bytes,
        .output_len_max = 1024,
    });
    try testing.expectEqual(Ending.timed_out, result.ending);
    try testing.expect(started.untilNow(testing.io, .awake).nanoseconds < 5 * std.time.ns_per_s);
}

test "run stops a run whose memory passes the limit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // The shell holds 64 MiB of text in a variable, then waits far past the test.
    const result = try run_script(arena_state.allocator(), "x=$(head -c 67108864 /dev/zero | tr '\\000' a); sleep 30", .{
        .timeout_seconds = 20,
        .memory_bytes = 32 * memory.mib_bytes,
        .output_len_max = 1024,
    });
    try testing.expectEqual(Ending.memory_passed, result.ending);
    try testing.expect(result.peak_bytes > 32 * memory.mib_bytes);
}

test "run counts the memory of a program that the run starts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // The first shell holds little memory. Its child holds 64 MiB of text, as Kissat holds its
    // formula beside CBMC.
    const result = try run_script(arena_state.allocator(), "sh -c 'x=$(head -c 67108864 /dev/zero | tr \"\\000\" a); sleep 30' & wait", .{
        .timeout_seconds = 20,
        .memory_bytes = 32 * memory.mib_bytes,
        .output_len_max = 1024,
    });
    try testing.expectEqual(Ending.memory_passed, result.ending);
    try testing.expect(result.peak_bytes > 32 * memory.mib_bytes);
}

test "run ends each program that a run started when it stops the run" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const late = try std.fs.path.join(arena, &.{ root, "late" });
    // The child writes the file 2 s after it starts, unless the driver ends it at the time limit.
    const script = try std.fmt.allocPrint(arena, "sh -c 'sleep 2; touch {s}' & wait", .{late});
    const result = try run_script(arena, script, .{ .timeout_seconds = 1, .memory_bytes = roomy_bytes, .output_len_max = 1024 });
    try testing.expectEqual(Ending.timed_out, result.ending);
    try testing.io.sleep(.fromSeconds(3), .awake);
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "late", .{}));
}

test "run counts the output that it holds toward the memory limit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // The shell writes 64 MiB and holds little memory of its own; the driver holds the output.
    const result = try run_script(arena_state.allocator(), "head -c 67108864 /dev/zero; sleep 30", .{
        .timeout_seconds = 20,
        .memory_bytes = 32 * memory.mib_bytes,
        .output_len_max = 128 * memory.mib_bytes,
    });
    try testing.expectEqual(Ending.memory_passed, result.ending);
    try testing.expect(result.peak_bytes > 32 * memory.mib_bytes);
}

test "run refuses output past the limit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectError(error.StreamTooLong, run_script(arena_state.allocator(), "head -c 4096 /dev/zero", .{
        .timeout_seconds = 10,
        .memory_bytes = roomy_bytes,
        .output_len_max = 1024,
    }));
}
