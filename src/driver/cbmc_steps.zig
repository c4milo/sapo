//! Runs the steps of one proof, each a program of its own: the preprocessor, then CBMC, and for a
//! proof with contracts the steps of `cbmc_contracts` between them. Each step runs under the
//! proof's memory limit, and the steps share the proof's time limit (decisions 11 and 19).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_process = @import("cbmc_process.zig");
const memory = @import("memory.zig");

/// The most lines of a step's output that the error of a failed step holds.
pub const error_lines_max = 8;

pub const Steps = struct {
    arena: Allocator,
    io: Io,
    options: cbmc.Options,
    started: Io.Timestamp,
    peak_bytes: u64 = 0,
    /// Why the last step did not give a result.
    failure: []const u8 = "",

    /// The steps of the proof that `options` names, whose time starts now.
    pub fn start(arena: Allocator, io: Io, options: cbmc.Options) Steps {
        return .{ .arena = arena, .io = io, .options = options, .started = Io.Timestamp.now(io, .awake) };
    }

    /// Runs one step in the time that is left. Returns null, and sets `failure`, when the step
    /// passed a limit, or when `must_succeed` and it exited with a status other than 0.
    pub fn run(steps: *Steps, argv: []const []const u8, must_succeed: bool) cbmc.RunError!?cbmc_process.Result {
        const timeout_seconds = steps.seconds_left() orelse {
            steps.failure = cbmc.timeout_message;
            return null;
        };
        const result = try cbmc_process.run(steps.arena, steps.io, argv, steps.options.environ_map, .{
            .timeout_seconds = timeout_seconds,
            .memory_bytes = @as(u64, steps.options.memory_mib) * memory.mib_bytes,
            .output_len_max = cbmc.output_len_max,
        });
        steps.peak_bytes = @max(steps.peak_bytes, result.peak_bytes);
        switch (result.ending) {
            .exited => {},
            .timed_out => steps.failure = cbmc.timeout_message,
            .memory_passed => steps.failure = try std.fmt.allocPrint(steps.arena, cbmc.memory_message, .{steps.options.memory_mib}),
        }
        if (result.ending != .exited) return null;
        if (must_succeed and !result.succeeded) {
            steps.failure = try std.fmt.allocPrint(steps.arena, "{s} failed:\n{s}{s}", .{
                argv[0],
                last_lines(result.stdout, error_lines_max),
                last_lines(result.stderr, error_lines_max),
            });
            return null;
        }
        return result;
    }

    /// The seconds that the proof's time limit leaves, 0 for no limit, or null when none is left.
    fn seconds_left(steps: *const Steps) ?u32 {
        const limit = steps.options.timeout_seconds;
        if (limit == 0) return 0;
        const elapsed: u64 = @intCast(@divFloor(steps.started.untilNow(steps.io, .awake).nanoseconds, std.time.ns_per_s));
        if (elapsed >= limit) return null;
        return limit - @as(u32, @intCast(elapsed));
    }

    /// The outcome of a proof whose last step gave no result.
    pub fn failed(steps: *const Steps) Allocator.Error!cbmc.Outcome {
        return .{
            .properties = &.{},
            .errors = try steps.arena.dupe([]const u8, &.{steps.failure}),
            .complete = false,
            .peak_bytes = steps.peak_bytes,
        };
    }
};

/// The last `count` lines of `text`.
fn last_lines(text: []const u8, count: usize) []const u8 {
    var start = std.mem.trimEnd(u8, text, "\n").len;
    var found: usize = 0;
    while (start > 0 and found < count) {
        start -= 1;
        if (text[start] == '\n') found += 1;
    }
    return if (found == count) text[start + 1 ..] else text;
}

// Tests.

const testing = std.testing;

test "a step that fails gives the end of its output as the error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var steps: Steps = .start(arena_state.allocator(), testing.io, .{
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .timeout_seconds = 10,
        .memory_mib = 64,
        .features = undefined,
    });
    try testing.expectEqual(null, try steps.run(&.{ "/bin/sh", "-c", "echo first; echo second; echo third >&2; exit 6" }, true));
    try testing.expectEqualStrings("/bin/sh failed:\nfirst\nsecond\nthird\n", steps.failure);
    try testing.expect((try steps.run(&.{ "/bin/sh", "-c", "exit 10" }, false)) != null);
}

test "a step runs in the environment of the options" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("SAPO_PROBE", "yes");
    var steps: Steps = .start(arena, testing.io, .{
        .environ_map = &environ,
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .timeout_seconds = 10,
        .memory_mib = 64,
        .features = undefined,
    });
    try testing.expect((try steps.run(&.{ "/bin/sh", "-c", "[ \"$SAPO_PROBE\" = yes ]" }, true)) != null);
}

test "last_lines keeps the end of a long output" {
    try testing.expectEqualStrings("c\nd\n", last_lines("a\nb\nc\nd\n", 2));
    try testing.expectEqualStrings("a\nb\n", last_lines("a\nb\n", 8));
}
