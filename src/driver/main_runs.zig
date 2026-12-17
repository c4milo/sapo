//! The runs of CBMC that the driver keeps going at once, at most `--jobs` (decision 12). It is a
//! piece of `main.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");

/// What one run of CBMC gave, and the seconds it took.
pub const Proved = struct {
    outcome: cbmc.Outcome,
    seconds: f64,
};

/// The runs of CBMC, at most `jobs` at once (decision 12). Each run has an arena of its own,
/// since runs go on at once, and the report reads the runs in the order of the proofs.
pub const Runs = struct {
    io: Io,
    jobs: u32,
    arenas: []std.heap.ArenaAllocator,
    futures: []Io.Future(cbmc.RunError!Proved),
    /// The runs started so far: runs `0..started`.
    started: usize = 0,

    pub fn init(arena: Allocator, io: Io, count: usize, jobs: u32) Allocator.Error!Runs {
        std.debug.assert(jobs > 0);
        return .{
            .io = io,
            .jobs = jobs,
            .arenas = try arena.alloc(std.heap.ArenaAllocator, count),
            .futures = try arena.alloc(Io.Future(cbmc.RunError!Proved), count),
        };
    }

    /// Starts the next run. A host with no room for another task runs it before this returns.
    pub fn start(runs: *Runs, options: cbmc.Options) void {
        std.debug.assert(runs.started < runs.futures.len);
        const index = runs.started;
        runs.arenas[index] = .init(std.heap.page_allocator);
        const arena_state = &runs.arenas[index];
        runs.futures[index] = runs.io.concurrent(prove, .{ arena_state, runs.io, options }) catch .{
            .any_future = null,
            .result = prove(arena_state, runs.io, options),
        };
        runs.started += 1;
    }

    pub fn finish(runs: *Runs, index: usize) cbmc.RunError!Proved {
        std.debug.assert(index < runs.started);
        return runs.futures[index].await(runs.io);
    }

    /// Frees what run `index` read, once the report holds it.
    pub fn release(runs: *Runs, index: usize) void {
        runs.arenas[index].deinit();
    }

    /// Stops each run from `first` on that started, and frees what each read.
    pub fn cancel(runs: *Runs, first: usize) void {
        for (first..runs.started) |index| {
            if (runs.futures[index].cancel(runs.io)) |_| {} else |_| {}
            runs.release(index);
        }
    }
};

fn prove(arena_state: *std.heap.ArenaAllocator, io: Io, options: cbmc.Options) cbmc.RunError!Proved {
    const started = Io.Timestamp.now(io, .awake);
    const outcome = try cbmc.run(arena_state.allocator(), io, options);
    const elapsed = started.durationTo(Io.Timestamp.now(io, .awake));
    return .{ .outcome = outcome, .seconds = @as(f64, @floatFromInt(elapsed.nanoseconds)) / std.time.ns_per_s };
}

// Tests.

const testing = std.testing;

test "Runs runs up to jobs programs at once, and gives each result by its index" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // /bin/sh runs the file in place of the C as a script: each run waits 1 s.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "wait.sh", .data = "sleep 1\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const script = try std.fs.path.join(arena, &.{ root, "wait.sh" });
    const count = 4;
    var runs: Runs = try .init(arena, testing.io, count, count);
    const started = Io.Timestamp.now(testing.io, .awake);
    for (0..count) |_| runs.start(.{ .program = "/bin/sh", .c_path = script, .zig_lib = root, .entry = "sapo_proof_a", .features = .{} });
    for (0..count) |index| {
        const proved = try runs.finish(index);
        try testing.expect(!proved.outcome.complete);
        try testing.expect(proved.seconds >= 0.9);
        runs.release(index);
    }
    const elapsed = started.durationTo(Io.Timestamp.now(testing.io, .awake));
    // One run after another takes 4 s.
    try testing.expect(elapsed.nanoseconds < 3 * std.time.ns_per_s);
}
