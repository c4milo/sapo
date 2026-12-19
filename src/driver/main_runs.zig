//! The runs of CBMC that the driver keeps going at once: at most `--jobs` (decision 12), and only
//! while the slots of their memory limits are free (decisions 19 and 20). It is a piece of
//! `main.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const coverage = @import("coverage.zig");
const main = @import("main.zig");
const manifest = @import("manifest.zig");
const memory = @import("memory.zig");
const memory_slots = @import("memory_slots.zig");

/// The part of the machine's memory that the runs of CBMC may hold at once by default: one half.
pub const memory_total_divisor = 2;

/// How long the driver waits for slots that other drivers hold, when no run of its own goes on.
pub const memory_wait_seconds_max = 3600;

/// How often the driver tries again to lock the slots that other drivers hold.
pub const memory_wait_ms = 100;

/// The tries of one wait for the slots that other drivers hold.
pub const memory_wait_tries_max = memory_wait_seconds_max * std.time.ms_per_s / memory_wait_ms;

/// The tries of a wait in a test: a test that waits longer has lost a slot.
const test_wait_tries_max = 50;

/// What one run of CBMC gave, and the seconds it took. A proof whose options ask for coverage
/// also has the lines that a second run gave (decision 30).
pub const Proved = struct {
    outcome: cbmc.Outcome,
    seconds: f64,
    coverage: ?coverage.Coverage = null,
};

/// The runs of CBMC, at most `jobs` at once (decision 12), which the report reads in the order of
/// the proofs.
pub const Runs = RunsOf(cbmc.Options, cbmc.RunError!Proved, prove);

/// The slots of memory that the runs of one driver hold, a list for each run (decisions 19 and
/// 20).
pub const Held = struct {
    arena: Allocator,
    io: Io,
    slots: *memory_slots.Slots,
    /// The slots that each run holds while it goes on.
    held: [][]Io.File,
    /// Room for the slots of the next run, until the run holds them.
    trial: []Io.File,
    /// The tries of one wait for the slots that other drivers hold.
    wait_tries_max: usize = memory_wait_tries_max,

    pub fn init(arena: Allocator, io: Io, count: usize, slots: *memory_slots.Slots) Allocator.Error!Held {
        std.debug.assert(slots.count > 0);
        const held = try arena.alloc([]Io.File, count);
        @memset(held, &.{});
        return .{ .arena = arena, .io = io, .slots = slots, .held = held, .trial = try arena.alloc(Io.File, slots.count) };
    }

    /// Locks the slots of `memory_mib` for run `index`: all of them or none (decision 20). True
    /// when the run holds them.
    pub fn take(held_slots: *Held, index: usize, memory_mib: u32) (memory_slots.TakeError || Allocator.Error)!bool {
        std.debug.assert(held_slots.held[index].len == 0);
        const trial = held_slots.trial[0..memory_slots.slots_of(memory_mib)];
        if (!try held_slots.slots.take(held_slots.io, trial)) return false;
        errdefer Io.File.closeMany(held_slots.io, trial);
        held_slots.held[index] = try held_slots.arena.dupe(Io.File, trial);
        return true;
    }

    /// Locks the slots of `memory_mib` for run `index` while no run of this driver goes on: the
    /// slots that are not free belong to other drivers. It tries again every `memory_wait_ms`, and
    /// writes once that it waits.
    pub fn wait(held_slots: *Held, errors: *Io.Writer, index: usize, memory_mib: u32) !void {
        for (0..held_slots.wait_tries_max) |tries| {
            if (try held_slots.take(index, memory_mib)) return;
            if (tries == 0) {
                try errors.print("sapo: waiting for memory that other runs of sapo hold\n", .{});
                try errors.flush();
            }
            const pause: Io.Clock.Duration = .{ .raw = .fromMilliseconds(memory_wait_ms), .clock = .awake };
            try pause.sleep(held_slots.io);
        }
        const seconds = held_slots.wait_tries_max * memory_wait_ms / std.time.ms_per_s;
        try errors.print("sapo: waited {d} s for memory that other runs of sapo hold\n", .{seconds});
        return error.MemoryWaitTooLong;
    }

    /// Unlocks the slots of run `index`.
    pub fn release(held_slots: *Held, index: usize) void {
        Io.File.closeMany(held_slots.io, held_slots.held[index]);
        held_slots.held[index] = &.{};
    }
};

/// Runs of `work`, one for each task, at most `jobs` at once. Each run holds the slots of the
/// memory limit of its task, `memory_mib`, while it goes on (decisions 19 and 20). Each run has an
/// arena of its own, since runs go on at once.
pub fn RunsOf(comptime Task: type, comptime Done: type, comptime work: fn (*std.heap.ArenaAllocator, Io, Task) Done) type {
    return struct {
        io: Io,
        jobs: u32,
        arenas: []std.heap.ArenaAllocator,
        futures: []Io.Future(Done),
        memory: Held,
        /// The runs started so far: runs `0..started`.
        started: usize = 0,

        pub fn init(arena: Allocator, io: Io, count: usize, jobs: u32, slots: *memory_slots.Slots) Allocator.Error!@This() {
            std.debug.assert(jobs > 0);
            return .{
                .io = io,
                .jobs = jobs,
                .arenas = try arena.alloc(std.heap.ArenaAllocator, count),
                .futures = try arena.alloc(Io.Future(Done), count),
                .memory = try .init(arena, io, count, slots),
            };
        }

        /// Locks the slots of `memory_mib` for the next run, as `Held.take` does.
        pub fn take_memory(runs: *@This(), memory_mib: u32) (memory_slots.TakeError || Allocator.Error)!bool {
            std.debug.assert(runs.started < runs.futures.len);
            return runs.memory.take(runs.started, memory_mib);
        }

        /// Locks the slots of `memory_mib` for the next run, as `Held.wait` does.
        pub fn wait_for_memory(runs: *@This(), errors: *Io.Writer, memory_mib: u32) !void {
            std.debug.assert(runs.started < runs.futures.len);
            return runs.memory.wait(errors, runs.started, memory_mib);
        }

        /// Starts the next run, which holds the slots of its memory limit. A host with no room for
        /// another task runs it before this returns.
        pub fn start(runs: *@This(), options: Task) void {
            std.debug.assert(runs.started < runs.futures.len);
            std.debug.assert(runs.memory.held[runs.started].len == memory_slots.slots_of(options.memory_mib));
            const index = runs.started;
            runs.arenas[index] = .init(std.heap.page_allocator);
            const arena_state = &runs.arenas[index];
            runs.futures[index] = runs.io.concurrent(work, .{ arena_state, runs.io, options }) catch .{
                .any_future = null,
                .result = work(arena_state, runs.io, options),
            };
            runs.started += 1;
        }

        pub fn finish(runs: *@This(), index: usize) Done {
            std.debug.assert(index < runs.started);
            return runs.futures[index].await(runs.io);
        }

        /// Frees what run `index` read, once the report holds it, and unlocks its slots.
        pub fn release(runs: *@This(), index: usize) void {
            std.debug.assert(index < runs.started);
            runs.arenas[index].deinit();
            runs.memory.release(index);
        }

        /// Stops each run from `first` on that started, and frees what each read.
        pub fn cancel(runs: *@This(), first: usize) void {
            for (first..runs.started) |index| {
                if (runs.futures[index].cancel(runs.io)) |_| {} else |_| {}
                runs.release(index);
            }
        }
    };
}

fn prove(arena_state: *std.heap.ArenaAllocator, io: Io, options: cbmc.Options) cbmc.RunError!Proved {
    const started = Io.Timestamp.now(io, .awake);
    const outcome = try cbmc.run(arena_state.allocator(), io, options);
    const elapsed = started.durationTo(Io.Timestamp.now(io, .awake));
    // A result from the cache reports the seconds of the run that the cache keeps (decision 36).
    const seconds = outcome.cached_seconds orelse @as(f64, @floatFromInt(elapsed.nanoseconds)) / std.time.ns_per_s;
    // The run of coverage holds the same slots, so the runs keep their total of memory.
    if (!options.coverage or outcome.program_path.len == 0) return .{ .outcome = outcome, .seconds = seconds };
    const lines = try coverage.run(arena_state.allocator(), io, options, outcome.program_path);
    return .{ .outcome = outcome, .seconds = seconds, .coverage = lines };
}

/// Starts the runs that may go on beside run `index`: at most `jobs` from `index` on, while the
/// slots of their memory limits are free (decision 20). Each run before `index` was released. So
/// when run `index` has not started, the slots it waits for belong to other drivers.
pub fn start_runs(
    context: *const main.Context,
    runs: *Runs,
    arguments: main.Arguments,
    rewritten_path: []const u8,
    selected: []const manifest.Proof,
    index: usize,
) !void {
    while (runs.started < selected.len and runs.started < index + runs.jobs) {
        const options = try main.cbmc_options(context.arena, arguments, context.features, rewritten_path, selected[runs.started]);
        if (runs.started == index) {
            try runs.wait_for_memory(context.errors, options.memory_mib);
        } else if (!try runs.take_memory(options.memory_mib)) break;
        runs.start(options);
    }
    std.debug.assert(runs.started > index);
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
    if (total_mib > memory_slots.memory_total_mib_max) {
        try context.errors.print("sapo: --memory-total={d} is over the {d} MiB that the memory slots hold\n", .{ total_mib, memory_slots.memory_total_mib_max });
        return null;
    }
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

/// Half of the machine's memory in MiB, at most what the memory slots hold: the default of
/// `--memory-total`. Null when the system does not say.
pub fn half_of_machine() ?u32 {
    const bytes = memory.machine_bytes() orelse return null;
    const mib = bytes / memory_total_divisor / memory.mib_bytes;
    return @intCast(@min(@max(mib, 1), memory_slots.memory_total_mib_max));
}

// Tests.

const testing = std.testing;
const preprocess = @import("preprocess.zig");
const cache = @import("cache.zig");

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
    errors.end = 0;
    try testing.expectEqual(null, try memory_limits(&context, .{ .memory_total_mib = memory_slots.memory_total_mib_max + 1 }, &.{plain}));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: --memory-total=1048577 is over the 1048576 MiB");
}

test "Runs holds the slots of a run until its release, and waits for slots that another driver holds" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const path = try std.fs.path.join(arena, &.{ root, "slots" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "empty.c", .data = "" });
    const two_slots = 2 * memory_slots.slot_mib;
    var slots: memory_slots.Slots = try .open(testing.io, path, two_slots);
    defer slots.close(testing.io);
    // A second open of the directory stands for another driver.
    var other: memory_slots.Slots = try .open(testing.io, path, two_slots);
    defer other.close(testing.io);
    var runs: Runs = try .init(arena, testing.io, 2, 2, &slots);
    runs.memory.wait_tries_max = test_wait_tries_max;
    // /bin/sh runs the preprocessed empty file as a script, and exits at once.
    const options: cbmc.Options = .{
        .program = "/bin/sh",
        .preprocessor = try preprocess.write_test_program(arena, testing.io, root),
        .c_path = try std.fs.path.join(arena, &.{ root, "empty.c" }),
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .memory_mib = two_slots,
        .features = .{},
    };

    try testing.expect(try runs.take_memory(two_slots));
    runs.start(options);
    var one: [1]Io.File = undefined;
    try testing.expect(!try other.take(testing.io, &one));
    _ = try runs.finish(0);
    runs.release(0);
    try testing.expect(try other.take(testing.io, &one));

    const Unlock = struct {
        fn after_a_while(io: Io, files: []Io.File) void {
            const wait: Io.Clock.Duration = .{ .raw = .fromMilliseconds(3 * memory_wait_ms), .clock = .awake };
            wait.sleep(io) catch {};
            Io.File.closeMany(io, files);
        }
    };
    var unlock = try testing.io.concurrent(Unlock.after_a_while, .{ testing.io, &one });
    var errors_buffer: [128]u8 = undefined;
    var errors: Io.Writer = .fixed(&errors_buffer);
    try runs.wait_for_memory(&errors, two_slots);
    unlock.await(testing.io);
    try testing.expectEqualStrings("sapo: waiting for memory that other runs of sapo hold\n", errors.buffered());
    runs.start(options);
    _ = try runs.finish(1);
    runs.release(1);
}

test "wait_for_memory stops after its tries while another driver keeps the slots" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try std.fs.path.join(arena, &.{ try tmp.dir.realPathFileAlloc(testing.io, ".", arena), "slots" });
    var slots: memory_slots.Slots = try .open(testing.io, path, memory_slots.slot_mib);
    defer slots.close(testing.io);
    var other: memory_slots.Slots = try .open(testing.io, path, memory_slots.slot_mib);
    defer other.close(testing.io);
    var one: [1]Io.File = undefined;
    try testing.expect(try other.take(testing.io, &one));
    defer Io.File.closeMany(testing.io, &one);

    var runs: Runs = try .init(arena, testing.io, 1, 1, &slots);
    // Ten tries of 100 ms: a wait of 1 s.
    runs.memory.wait_tries_max = 10;
    var errors_buffer: [160]u8 = undefined;
    var errors: Io.Writer = .fixed(&errors_buffer);
    try testing.expectError(error.MemoryWaitTooLong, runs.wait_for_memory(&errors, memory_slots.slot_mib));
    try testing.expectEqualStrings(
        \\sapo: waiting for memory that other runs of sapo hold
        \\sapo: waited 1 s for memory that other runs of sapo hold
        \\
    , errors.buffered());
}

test "start_runs waits for the slots of the first run, and stops at a later run with no slot" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const path = try std.fs.path.join(arena, &.{ root, "slots" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "empty.c", .data = "" });
    var slots: memory_slots.Slots = try .open(testing.io, path, memory_slots.slot_mib);
    defer slots.close(testing.io);
    var other: memory_slots.Slots = try .open(testing.io, path, memory_slots.slot_mib);
    defer other.close(testing.io);
    var one: [1]Io.File = undefined;
    try testing.expect(try other.take(testing.io, &one));

    var out_buffer: [64]u8 = undefined;
    var errors_buffer: [128]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: main.Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    // /bin/sh runs the preprocessed empty file as a script, and exits at once.
    const arguments: main.Arguments = .{
        .c_path = "p.c",
        .zig_lib = root,
        .memory_slots = path,
        .cbmc_program = "/bin/sh",
        .memory_mib = memory_slots.slot_mib,
        .preprocessor = try preprocess.write_test_program(arena, testing.io, root),
    };
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    var runs: Runs = try .init(arena, testing.io, 2, 2, &slots);
    runs.memory.wait_tries_max = test_wait_tries_max;

    const Unlock = struct {
        fn after_a_while(io: Io, files: []Io.File) void {
            const wait: Io.Clock.Duration = .{ .raw = .fromMilliseconds(3 * memory_wait_ms), .clock = .awake };
            wait.sleep(io) catch {};
            Io.File.closeMany(io, files);
        }
    };
    var unlock = try testing.io.concurrent(Unlock.after_a_while, .{ testing.io, &one });
    try start_runs(&context, &runs, arguments, try std.fs.path.join(arena, &.{ root, "empty.c" }), &.{ proof, proof }, 0);
    unlock.await(testing.io);
    // Run 0 holds the one slot, so run 1 waits for run 0 to end.
    try testing.expectEqual(1, runs.started);
    try testing.expectEqualStrings("sapo: waiting for memory that other runs of sapo hold\n", errors.buffered());
    _ = try runs.finish(0);
    runs.release(0);
}

test "Runs runs up to jobs programs at once, and gives each result by its index" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The preprocessor of the tests passes the text through, and /bin/sh runs the preprocessed
    // file in place of CBMC's C as a script: each run waits 1 s.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "wait.c", .data = "sleep 1\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const script = try std.fs.path.join(arena, &.{ root, "wait.c" });
    const count = 4;
    var slots: memory_slots.Slots = try .open(testing.io, try std.fs.path.join(arena, &.{ root, "slots" }), count * cbmc.memory_mib_default);
    defer slots.close(testing.io);
    var runs: Runs = try .init(arena, testing.io, count, count, &slots);
    const preprocessor = try preprocess.write_test_program(arena, testing.io, root);
    const started = Io.Timestamp.now(testing.io, .awake);
    for (0..count) |index| {
        try testing.expect(try runs.take_memory(cbmc.memory_mib_default));
        // Each run writes the preprocessed file of its own proof, as the proofs of one C file do.
        const entry = try std.fmt.allocPrint(arena, "sapo_proof_{d}", .{index});
        runs.start(.{ .program = "/bin/sh", .preprocessor = preprocessor, .c_path = script, .zig_lib = root, .entry = entry, .features = .{} });
    }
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

test "prove gives a result from the cache the seconds of the run that the cache keeps" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    // /bin/sh runs the preprocessed C as a script, which writes a report that holds a result.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = "sleep 0.1; echo '[{\"result\": []}]'\n" });
    const results: cache.Cache = .{ .directory = try std.fs.path.join(arena, &.{ root, "results" }), .identity = @splat(1), .kissat_program = "kissat", .features = .{} };
    const options: cbmc.Options = .{
        .program = "/bin/sh",
        .preprocessor = try preprocess.write_test_program(arena, testing.io, root),
        .c_path = try std.fs.path.join(arena, &.{ root, "proofs.c" }),
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .features = .{},
        .cache = &results,
    };
    var first_arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer first_arena.deinit();
    const ran = try prove(&first_arena, testing.io, options);
    try testing.expect(ran.outcome.complete);
    try testing.expectEqual(null, ran.outcome.cached_seconds);
    var second_arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer second_arena.deinit();
    const stored = try prove(&second_arena, testing.io, options);
    try testing.expect(stored.outcome.complete);
    try testing.expectEqual(stored.outcome.cached_seconds.?, stored.seconds);
    try testing.expect(stored.seconds >= 0.1);
}
