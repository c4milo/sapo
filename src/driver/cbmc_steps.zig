//! Runs the steps of one proof, each a program of its own: the preprocessor, then CBMC, and for a
//! proof with contracts the steps of `cbmc_contracts` between them. Each step runs under the
//! proof's memory limit, and the steps share the proof's time limit (decisions 11 and 19).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_process = @import("cbmc_process.zig");
const memory = @import("memory.zig");
const cache = @import("cache.zig");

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
    /// The key of the last step when the cache holds no result for it, so that `keep` can keep
    /// the result (decision 36).
    key: ?cache.Key = null,
    /// The seconds of the stored run, when the result of the last step came from the cache.
    cached_seconds: ?f64 = null,
    /// The work directory of the proof, with its separator, which the key and a stored output
    /// read as a word.
    work: []const u8 = "",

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
            .memory_passed => steps.failure = try cbmc.memory_text(steps.arena, steps.options),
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

    /// Runs the last step, CBMC on the file at `input_path`, or gives the result that the cache
    /// holds for it (decision 36). A file that the driver cannot read runs the step as it is.
    pub fn run_last(steps: *Steps, argv: []const []const u8, input_path: []const u8) cbmc.RunError!?cbmc_process.Result {
        const results = steps.options.cache orelse return steps.run(argv, false);
        const input = Io.Dir.cwd().readFileAlloc(steps.io, input_path, steps.arena, .limited(cache.input_len_max)) catch |failure| switch (failure) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return steps.run(argv, false),
        };
        steps.work = try work_of(steps.arena, steps.options.c_path);
        const found = cache.key(results, argv, input_path, input, steps.work);
        if (try cache.read(steps.arena, steps.io, results, found, steps.work)) |stored| {
            steps.peak_bytes = stored.peak_bytes;
            steps.cached_seconds = stored.seconds();
            return stored.result();
        }
        steps.key = found;
        return steps.run(argv, false);
    }

    /// Keeps the result of the last step, which `run_last` ran, when `kept`: its report holds a
    /// result, or CBMC ran out of objects (decision 57). A step that a limit stopped gives no
    /// result to keep.
    pub fn keep(steps: *Steps, result: cbmc_process.Result, kept: bool) Allocator.Error!void {
        const results = steps.options.cache orelse return;
        const found = steps.key orelse return;
        if (!kept) return;
        std.debug.assert(result.ending == .exited);
        const elapsed: u64 = @intCast(steps.started.untilNow(steps.io, .awake).nanoseconds);
        try cache.write(steps.arena, steps.io, results, found, .{
            .stdout = result.stdout,
            .stderr = result.stderr,
            .succeeded = result.succeeded,
            .peak_bytes = steps.peak_bytes,
            .nanoseconds = elapsed,
        }, steps.work);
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

/// The directory of the C of a proof, the work directory, with its separator; empty for a C with
/// no directory.
fn work_of(arena: Allocator, c_path: []const u8) Allocator.Error![]const u8 {
    const directory = std.fs.path.dirname(c_path) orelse return "";
    return std.mem.concat(arena, u8, &.{ directory, std.fs.path.sep_str });
}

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

test "a step past its memory limit names .paths, unless the proof sets it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The shell holds 64 MiB of text in a variable, then waits far past the test.
    const script = "x=$(head -c 67108864 /dev/zero | tr '\\000' a); sleep 30";
    for ([_]bool{ false, true }) |paths| {
        var steps: Steps = .start(arena, testing.io, .{
            .c_path = "p.c",
            .zig_lib = "/lib",
            .entry = "sapo_proof_a",
            .timeout_seconds = 20,
            .memory_mib = 32,
            .paths = paths,
            .features = undefined,
        });
        try testing.expectEqual(null, try steps.run(&.{ "/bin/sh", "-c", script }, false));
        const hint = std.mem.endsWith(u8, steps.failure, ", or set .paths = true to check each path apart");
        try testing.expectEqual(!paths, hint);
        try testing.expect(std.mem.startsWith(u8, steps.failure, "stopped at the memory limit of 32 MiB"));
    }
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

test "run_last gives the result that keep kept, with no second run, and keep keeps no result that is not complete" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const runs_path = try std.fs.path.join(arena, &.{ root, "runs" });
    const script = try std.fmt.allocPrint(arena, "echo run >> '{s}'; echo '[]'", .{runs_path});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "first.i", .data = "int x;" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "second.i", .data = "int y;" });
    const results: cache.Cache = .{ .directory = try std.fs.path.join(arena, &.{ root, "results" }), .identity = @splat(1), .kissat_program = "kissat", .features = .{} };
    const options: cbmc.Options = .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .timeout_seconds = 10, .memory_mib = 64, .features = .{}, .cache = &results };
    const first = try std.fs.path.join(arena, &.{ root, "first.i" });
    const second = try std.fs.path.join(arena, &.{ root, "second.i" });
    var ran: Steps = .start(arena, testing.io, options);
    const result = (try ran.run_last(&.{ "/bin/sh", "-c", script, first }, first)).?;
    try testing.expectEqual(null, ran.cached_seconds);
    try ran.keep(result, true);
    var stored: Steps = .start(arena, testing.io, options);
    const again = (try stored.run_last(&.{ "/bin/sh", "-c", script, first }, first)).?;
    try testing.expect(stored.cached_seconds != null);
    try testing.expectEqualStrings(result.stdout, again.stdout);
    try testing.expectEqual(result.peak_bytes, stored.peak_bytes);
    var incomplete: Steps = .start(arena, testing.io, options);
    try incomplete.keep(try incomplete.run_last(&.{ "/bin/sh", "-c", script, second }, second) orelse unreachable, false);
    var later: Steps = .start(arena, testing.io, options);
    _ = try later.run_last(&.{ "/bin/sh", "-c", script, second }, second);
    try testing.expectEqual(null, later.cached_seconds);
    try testing.expectEqualStrings("run\nrun\nrun\n", try tmp.dir.readFileAlloc(testing.io, "runs", arena, .limited(64)));
}
