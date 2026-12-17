//! The runs of CBMC that the driver keeps going at once: at most `--jobs` (decision 12), and only
//! while their memory limits sum to at most `--memory-total` (decision 19). It is a piece of
//! `main.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const main = @import("main.zig");
const manifest = @import("manifest.zig");
const memory = @import("memory.zig");

/// The part of the machine's memory that the runs of CBMC may hold at once by default: one half.
pub const memory_total_divisor = 2;

/// What one run of CBMC gave, and the seconds it took.
pub const Proved = struct {
    outcome: cbmc.Outcome,
    seconds: f64,
};

/// The runs of CBMC, at most `jobs` at once (decision 12), whose memory limits sum to at most
/// `memory_total_mib` (decision 19). Each run has an arena of its own, since runs go on at once,
/// and the report reads the runs in the order of the proofs.
pub const Runs = struct {
    io: Io,
    jobs: u32,
    memory_total_mib: u64,
    /// The sum of the memory limits of the runs that started and are not released.
    memory_held_mib: u64 = 0,
    arenas: []std.heap.ArenaAllocator,
    futures: []Io.Future(cbmc.RunError!Proved),
    /// The memory limit of each run that started.
    memory_mib: []u32,
    /// The runs started so far: runs `0..started`.
    started: usize = 0,

    pub fn init(arena: Allocator, io: Io, count: usize, jobs: u32, memory_total_mib: u32) Allocator.Error!Runs {
        std.debug.assert(jobs > 0);
        std.debug.assert(memory_total_mib > 0);
        return .{
            .io = io,
            .jobs = jobs,
            .memory_total_mib = memory_total_mib,
            .arenas = try arena.alloc(std.heap.ArenaAllocator, count),
            .futures = try arena.alloc(Io.Future(cbmc.RunError!Proved), count),
            .memory_mib = try arena.alloc(u32, count),
        };
    }

    /// Whether a run with the memory limit `memory_mib` fits beside the runs that hold memory now.
    pub fn has_memory_for(runs: *const Runs, memory_mib: u32) bool {
        std.debug.assert(memory_mib <= runs.memory_total_mib);
        return runs.memory_held_mib + memory_mib <= runs.memory_total_mib;
    }

    /// Starts the next run. A host with no room for another task runs it before this returns.
    pub fn start(runs: *Runs, options: cbmc.Options) void {
        std.debug.assert(runs.started < runs.futures.len);
        std.debug.assert(runs.has_memory_for(options.memory_mib));
        const index = runs.started;
        runs.memory_mib[index] = options.memory_mib;
        runs.memory_held_mib += options.memory_mib;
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

    /// Frees what run `index` read, once the report holds it, and its share of the memory total.
    pub fn release(runs: *Runs, index: usize) void {
        std.debug.assert(index < runs.started);
        runs.arenas[index].deinit();
        runs.memory_held_mib -= runs.memory_mib[index];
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

/// The memory total of a run of the driver, and the arguments with `--memory` set: to the user's
/// value, or else to the default, lowered to the total where the total is smaller.
pub const MemoryLimits = struct {
    total_mib: u32,
    arguments: main.Arguments,
};

/// Reads the memory total, and refuses a proof whose memory limit is over it. Null when the driver
/// cannot run, after it wrote why.
pub fn memory_limits(context: *const main.Context, given: main.Arguments, selected: []const manifest.Proof) !?MemoryLimits {
    var arguments = given;
    const total_mib = arguments.memory_total_mib orelse half_of_machine() orelse {
        try context.errors.print("sapo: cannot read the memory of this machine; pass --memory-total\n", .{});
        return null;
    };
    // The default limit of a run cannot be over the total. A limit that the user gave can, and the
    // driver then refuses it.
    const default_mib = arguments.memory_mib orelse @min(cbmc.memory_mib_default, total_mib);
    arguments.memory_mib = default_mib;
    for (selected) |proof| {
        const limit = proof.memory_mib orelse default_mib;
        if (limit <= total_mib) continue;
        try context.errors.print("sapo: {s} may hold {d} MiB, over the {d} MiB that the runs of CBMC may hold at once: lower its .memory_mib or --memory, or pass a larger --memory-total\n", .{ proof.name, limit, total_mib });
        return null;
    }
    return .{ .total_mib = total_mib, .arguments = arguments };
}

/// Half of the machine's memory in MiB, the default of `--memory-total`, or null when the system
/// does not say.
fn half_of_machine() ?u32 {
    const bytes = memory.machine_bytes() orelse return null;
    const mib = bytes / memory_total_divisor / memory.mib_bytes;
    return @intCast(@min(@max(mib, 1), std.math.maxInt(u32)));
}

// Tests.

const testing = std.testing;

test "memory_limits lowers the default limit to the total, and refuses a limit over the total" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var out_buffer: [64]u8 = undefined;
    var errors_buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: main.Context = .{ .arena = arena_state.allocator(), .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const small: manifest.Proof = .{ .name = "proof_small", .unwind = null, .should_fail = false, .memory_mib = 100 };
    const large: manifest.Proof = .{ .name = "proof_large", .unwind = null, .should_fail = false, .memory_mib = 3000 };
    const plain: manifest.Proof = .{ .name = "proof_plain", .unwind = null, .should_fail = false };

    const lowered = (try memory_limits(&context, .{ .memory_total_mib = 1000 }, &.{ small, plain })).?;
    try testing.expectEqual(1000, lowered.total_mib);
    try testing.expectEqual(1000, lowered.arguments.memory_mib.?);
    try testing.expectEqual(null, try memory_limits(&context, .{ .memory_total_mib = 1000 }, &.{ small, large }));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: proof_large may hold 3000 MiB, over the 1000 MiB");
    errors.end = 0;
    try testing.expectEqual(null, try memory_limits(&context, .{ .memory_total_mib = 1000, .memory_mib = 4096 }, &.{plain}));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: proof_plain may hold 4096 MiB");
}

test "Runs starts a run only while the memory limits of the held runs fit in the total" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var runs: Runs = try .init(arena_state.allocator(), testing.io, 2, 2, 1000);
    try testing.expect(runs.has_memory_for(1000));
    // /bin/sh runs /dev/null as an empty script, and exits at once.
    runs.start(.{ .program = "/bin/sh", .c_path = "/dev/null", .zig_lib = "/", .entry = "sapo_proof_a", .memory_mib = 600, .features = .{} });
    try testing.expect(!runs.has_memory_for(401));
    try testing.expect(runs.has_memory_for(400));
    _ = try runs.finish(0);
    runs.release(0);
    try testing.expect(runs.has_memory_for(1000));
}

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
    var runs: Runs = try .init(arena, testing.io, count, count, count * cbmc.memory_mib_default);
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
