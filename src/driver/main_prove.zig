//! The work of one run of the driver: CBMC on one proof, at each object bits that it needs
//! (decision 57), then the lines that the proof reaches (decision 30). It is a piece of
//! `main_runs.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const coverage = @import("coverage.zig");

/// What one run of CBMC gave, and the seconds it took. A proof whose options ask for coverage
/// also has the lines that a second run gave (decision 30).
pub const Proved = struct {
    outcome: cbmc.Outcome,
    seconds: f64,
    coverage: ?coverage.Coverage = null,
};

/// Runs CBMC on the proof of `options`. A proof with `object_bits_retry` runs again at the next
/// object bits while CBMC runs out of objects. The runs share the proof's one time limit, and the
/// outcome names the bits of the last run when they are not the first (decision 57).
pub fn prove(arena_state: *std.heap.ArenaAllocator, io: Io, options: cbmc.Options) cbmc.RunError!Proved {
    return prove_since(arena_state, io, options, Io.Timestamp.now(io, .awake));
}

/// `prove`, with the proof's time limit counted from `started`.
fn prove_since(arena_state: *std.heap.ArenaAllocator, io: Io, options: cbmc.Options, started: Io.Timestamp) cbmc.RunError!Proved {
    std.debug.assert(!options.object_bits_retry or options.object_bits == cbmc.object_bits_contracts_default);
    var run_options = options;
    var bits = options.object_bits;
    var seconds: f64 = 0;
    var outcome: cbmc.Outcome = .{ .properties = &.{}, .errors = &.{cbmc.timeout_message}, .complete = false };
    for (0..cbmc.object_bits_contracts_steps.len) |_| {
        run_options.timeout_seconds = seconds_left(io, options.timeout_seconds, started) orelse {
            outcome = .{ .properties = &.{}, .errors = &.{cbmc.timeout_message}, .complete = false, .peak_bytes = outcome.peak_bytes };
            break;
        };
        const run_started = Io.Timestamp.now(io, .awake);
        outcome = try run_once(arena_state, io, run_options);
        bits = run_options.object_bits;
        // A result from the cache reports the seconds of the run that the cache keeps (decision 36).
        seconds += outcome.cached_seconds orelse seconds_since(io, run_started);
        run_options.object_bits = next_bits(run_options, outcome) orelse break;
    }
    if (bits != options.object_bits) outcome.object_bits = bits;
    // The run of coverage holds the same slots, so the runs keep their total of memory. It takes
    // the bits of the last run, and a time limit of its own.
    if (!options.coverage or outcome.program_path.len == 0) return .{ .outcome = outcome, .seconds = seconds };
    var coverage_options = options;
    coverage_options.object_bits = bits;
    const lines = try coverage.run(arena_state.allocator(), io, coverage_options, outcome.program_path);
    return .{ .outcome = outcome, .seconds = seconds, .coverage = lines };
}

/// The outcome of one run of CBMC. The driver keeps the outcome until it writes the result of every
/// proof. CBMC's report can be hundreds of times larger, so it goes when the run ends.
fn run_once(arena_state: *std.heap.ArenaAllocator, io: Io, options: cbmc.Options) cbmc.RunError!cbmc.Outcome {
    var report_state: std.heap.ArenaAllocator = .init(arena_state.child_allocator);
    defer report_state.deinit();
    return copy_of(arena_state.allocator(), try cbmc.run(report_state.allocator(), io, options));
}

/// A copy of `outcome` in `arena`, with each text and each trace that it holds.
fn copy_of(arena: Allocator, outcome: cbmc.Outcome) Allocator.Error!cbmc.Outcome {
    var copy = try copy_texts(arena, outcome);
    const properties = try arena.dupe(cbmc.Property, outcome.properties);
    for (properties) |*property| {
        property.* = try copy_texts(arena, property.*);
        const steps = try arena.dupe(cbmc.Step, property.trace);
        for (steps) |*step| step.* = try copy_texts(arena, step.*);
        property.trace = steps;
    }
    copy.properties = properties;
    const errors = try arena.dupe([]const u8, outcome.errors);
    for (errors) |*text| text.* = try arena.dupe(u8, text.*);
    copy.errors = errors;
    return copy;
}

/// `value` with a copy in `arena` of each field that is a text.
fn copy_texts(arena: Allocator, value: anytype) Allocator.Error!@TypeOf(value) {
    var copy = value;
    inline for (@typeInfo(@TypeOf(value)).@"struct".fields) |field| {
        if (field.type == []const u8) @field(copy, field.name) = try arena.dupe(u8, @field(value, field.name));
    }
    return copy;
}

/// The object bits of the next run of a proof whose run gave `outcome`, or null when the proof
/// runs no more: it takes no retry, it did not run out of objects, or its bits were the last.
fn next_bits(options: cbmc.Options, outcome: cbmc.Outcome) ?u32 {
    if (!options.object_bits_retry or !cbmc.ran_out_of_objects(outcome.errors)) return null;
    return cbmc.next_object_bits(options.object_bits);
}

fn seconds_since(io: Io, start: Io.Timestamp) f64 {
    return @as(f64, @floatFromInt(start.untilNow(io, .awake).nanoseconds)) / std.time.ns_per_s;
}

/// The seconds of `limit` that the runs since `started` left, 0 for no limit, or null when none
/// is left.
fn seconds_left(io: Io, limit: u32, started: Io.Timestamp) ?u32 {
    if (limit == 0) return 0;
    const elapsed: u64 = @intCast(@divFloor(started.untilNow(io, .awake).nanoseconds, std.time.ns_per_s));
    if (elapsed >= limit) return null;
    return limit - @as(u32, @intCast(elapsed));
}

// Tests.

const testing = std.testing;
const cache = @import("cache.zig");
const preprocess = @import("preprocess.zig");

/// CBMC's error of a run at 10 object bits that holds more than 1024 objects.
const out_of_objects_report =
    \\[{"messageType": "ERROR", "messageText": "too many addressed objects: maximum number of objects is set to 2^n=1024 (with n=10)"}]
;

/// The options of a proof whose CBMC is `/bin/sh`, which runs `script` as the preprocessed C. The
/// script reads CBMC's arguments as its own.
fn script_options(arena: std.mem.Allocator, tmp: *testing.TmpDir, script: []const u8) !cbmc.Options {
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = script });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    return .{
        .program = "/bin/sh",
        .preprocessor = try preprocess.write_test_program(arena, testing.io, root),
        .c_path = try std.fs.path.join(arena, &.{ root, "proofs.c" }),
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .object_bits = cbmc.object_bits_contracts_default,
        .object_bits_retry = true,
        .features = .{},
    };
}

test "prove runs a proof again at the next object bits while CBMC runs out of objects" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const script = "case \" $* \" in *\" --object-bits 10 \"*) echo '" ++ out_of_objects_report ++ "' ;; *) echo '[{\"result\": []}]' ;; esac\n";
    var options = try script_options(arena_state.allocator(), &tmp, script);
    const retried = try prove(&arena_state, testing.io, options);
    try testing.expect(retried.outcome.complete);
    try testing.expectEqual(12, retried.outcome.object_bits.?);
    // A proof whose bits a proof or the driver set runs once, at those bits.
    options.object_bits_retry = false;
    const once = try prove(&arena_state, testing.io, options);
    try testing.expect(!once.outcome.complete);
    try testing.expect(cbmc.ran_out_of_objects(once.outcome.errors));
    try testing.expectEqual(null, once.outcome.object_bits);
}

test "prove keeps the outcome of a run and frees its report" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const step = "{\"stepType\": \"function-call\", \"function\": {\"identifier\": \"g\"}, \"sourceLocation\": {\"file\": \"a.zig\", \"line\": \"7\"}}";
    const report = "[{\"messageType\": \"ERROR\", \"messageText\": \"why\"}, {\"result\": [{\"description\": \"assert|5|hi\", " ++
        "\"property\": \"f.assertion.3\", \"status\": \"FAILURE\", \"trace\": [" ++ step ++ "]}]}]";
    const script = "echo '" ++ report ++ "'\nhead -c 1000000 /dev/zero | tr '\\0' ' '\n";
    const options = try script_options(arena_state.allocator(), &tmp, script);
    const held_before = arena_state.queryCapacity();
    const outcome = (try prove(&arena_state, testing.io, options)).outcome;
    try testing.expect(arena_state.queryCapacity() - held_before < 100_000);
    try testing.expectEqualStrings("why", outcome.errors[0]);
    try testing.expect(std.mem.endsWith(u8, outcome.program_path, ".i"));
    const property = outcome.properties[0];
    try testing.expectEqualStrings("f.assertion.3", property.id);
    try testing.expectEqualStrings("hi", property.message);
    try testing.expectEqual(1, property.trace.len);
    try testing.expectEqualStrings("g", property.trace[0].function);
    try testing.expectEqualStrings("a.zig", property.trace[0].path);
}

test "prove stops at the last object bits, and gives no mark to a run at the first" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const always = try script_options(arena_state.allocator(), &tmp, "echo '" ++ out_of_objects_report ++ "'\n");
    const last = try prove(&arena_state, testing.io, always);
    try testing.expect(!last.outcome.complete);
    try testing.expectEqual(16, last.outcome.object_bits.?);
    const first = try script_options(arena_state.allocator(), &tmp, "echo '[{\"result\": []}]'\n");
    try testing.expectEqual(null, (try prove(&arena_state, testing.io, first)).outcome.object_bits);
}

test "prove keeps one time limit for the runs of a proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The run at 10 bits takes 1.5 s of the 3 s, so the run at 12 bits has 2 s. It needs 2.6 s,
    // which a limit of 3 s for each run would give it.
    const script = "case \" $* \" in *\" --object-bits 10 \"*) sleep 1.5; echo '" ++ out_of_objects_report ++ "' ;; *) sleep 2.6; echo '[{\"result\": []}]' ;; esac\n";
    var options = try script_options(arena_state.allocator(), &tmp, script);
    options.timeout_seconds = 3;
    const proved = try prove(&arena_state, testing.io, options);
    try testing.expect(!proved.outcome.complete);
    try testing.expectEqualStrings(cbmc.timeout_message, proved.outcome.errors[0]);
}

test "prove gives a proof whose time ran out between runs the error of its time limit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var options = try script_options(arena_state.allocator(), &tmp, "echo '" ++ out_of_objects_report ++ "'\n");
    options.timeout_seconds = 3;
    // The runs before took the whole limit, as when the clock started 5 s ago.
    const now = Io.Timestamp.now(testing.io, .awake);
    const started: Io.Timestamp = .{ .nanoseconds = now.nanoseconds - 5 * std.time.ns_per_s };
    const proved = try prove_since(&arena_state, testing.io, options, started);
    try testing.expect(!proved.outcome.complete);
    try testing.expectEqualStrings(cbmc.timeout_message, proved.outcome.errors[0]);
    try testing.expectEqual(0, proved.seconds);
    // The clock started 2.5 s ago, so the run at 10 bits has 1 s. It takes 0.7 s and runs out of
    // objects, and no time is left for the run at 12 bits.
    const slow = try script_options(arena_state.allocator(), &tmp, "sleep 0.7; echo '" ++ out_of_objects_report ++ "'\n");
    var late = slow;
    late.timeout_seconds = 3;
    const later: Io.Timestamp = .{ .nanoseconds = Io.Timestamp.now(testing.io, .awake).nanoseconds - 5 * std.time.ns_per_s / 2 };
    const ran = try prove_since(&arena_state, testing.io, late, later);
    try testing.expectEqualStrings(cbmc.timeout_message, ran.outcome.errors[0]);
    try testing.expect(ran.seconds >= 0.7);
}

test "prove runs the coverage of a proof at the bits of its last run" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The run of coverage gives its goals at 12 bits alone.
    const script = "case \" $* \" in *\" --cover \"*) case \" $* \" in *\" --object-bits 12 \"*) echo '[{\"goals\": []}]' ;; *) echo '[]' ;; esac ;; " ++
        "*\" --object-bits 10 \"*) echo '" ++ out_of_objects_report ++ "' ;; *) echo '[{\"result\": []}]' ;; esac\n";
    var options = try script_options(arena_state.allocator(), &tmp, script);
    options.coverage = true;
    const proved = try prove(&arena_state, testing.io, options);
    try testing.expect(proved.outcome.complete);
    try testing.expect(proved.coverage.?.complete);
}

test "prove reads a run that ran out of objects from the cache" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const runs_path = try std.fs.path.join(arena, &.{ root, "runs.txt" });
    // Each run of CBMC writes a line to `runs.txt`.
    const script = try std.mem.concat(arena, u8, &.{
        "echo run >> '",                                                                                                                  runs_path,
        "'\ncase \" $* \" in *\" --object-bits 10 \"*) echo '" ++ out_of_objects_report ++ "' ;; *) echo '[{\"result\": []}]' ;; esac\n",
    });
    var options = try script_options(arena, &tmp, script);
    const results: cache.Cache = .{ .directory = try std.fs.path.join(arena, &.{ root, "results" }), .identity = @splat(1), .kissat_program = "kissat", .features = .{} };
    options.cache = &results;
    try testing.expect((try prove(&arena_state, testing.io, options)).outcome.complete);
    const again = try prove(&arena_state, testing.io, options);
    try testing.expect(again.outcome.complete);
    try testing.expectEqual(12, again.outcome.object_bits.?);
    const runs = try tmp.dir.readFileAlloc(testing.io, "runs.txt", arena, .limited(64));
    try testing.expectEqualStrings("run\nrun\n", runs);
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
