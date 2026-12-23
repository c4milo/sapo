//! The line coverage of one proof (decision 30): a second run of CBMC, in its mode
//! `--cover location`, on the C or the goto program that the proof's first run read.
//!
//! CBMC gives a goal to each basic block, and names the lines of each block from the `#line`
//! that the driver writes before each statement. A line is reached when CBMC reaches some block
//! that holds it. `--no-assertions` drops each assertion, so a cover does not cut the paths where
//! its condition holds. Each check of Sapo stays an assumption, since the driver writes an
//! assumption after each one.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_process = @import("cbmc_process.zig");
const cbmc_steps = @import("cbmc_steps.zig");
const json = @import("cbmc_json.zig");
const cache = @import("cache.zig");
const rewrite_remainder = @import("rewrite_remainder.zig");
const CpuFeatures = @import("stdx").platform.CpuFeatures;

/// The most lines of one range of a block's lines, such as `16-18`. A longer range is not a range
/// of one block, so the driver leaves it out.
pub const range_lines_max = 65536;

/// The arguments of a proof's run that a run of coverage leaves out. CBMC refuses
/// `--unwinding-assertions` with `--cover`, and a run of coverage writes no trace and finds no
/// leak. It checks every path in one formula: in path mode, CBMC 6.11.0 gave 8 of 336 locations
/// of a proof that runs a loop and std's `writeAll`, in less than a second (decision 55).
const left_out = [_][]const u8{ "--trace", "--memory-leak-check", "--unwinding-assertions", "--paths", "lifo" };

/// The arguments that a run of coverage adds.
const added = [_][]const u8{ "--cover", "location", "--no-assertions" };

/// One line that a block of the proof holds.
pub const Line = struct {
    path: []const u8,
    line: u32,
    reached: bool,
};

pub const Coverage = struct {
    /// Each line that a block holds, once, in the order of the path and then of the line.
    lines: []const Line,
    /// Why CBMC gave no goals: a limit of the run, or CBMC's error messages.
    errors: []const []const u8,
    /// Whether CBMC gave its goals.
    complete: bool,
};

/// Runs CBMC's mode of coverage on `program_path`, the preprocessed C or the goto program that
/// the proof's run read. The run has the proof's limits of time and memory, as its first run had.
pub fn run(arena: Allocator, io: Io, options: cbmc.Options, program_path: []const u8) cbmc.RunError!Coverage {
    std.debug.assert(options.coverage);
    std.debug.assert(program_path.len > 0);
    var steps: cbmc_steps.Steps = .start(arena, io, options);
    const result = try steps.run_last(try argv(arena, options, program_path), program_path) orelse
        return .{ .lines = &.{}, .errors = try arena.dupe([]const u8, &.{steps.failure}), .complete = false };
    const coverage = try coverage_of(arena, result, options.features);
    try steps.keep(result, coverage.complete);
    return coverage;
}

/// The command of a run of coverage: the proof's command, with `left_out` taken out and `added`
/// put in.
pub fn argv(arena: Allocator, options: cbmc.Options, program_path: []const u8) Allocator.Error![]const []const u8 {
    var given = options;
    if (options.contracts.len > 0 or options.function_contract != null) {
        given.goto_path = program_path;
    } else {
        given.c_path = program_path;
    }
    var arguments: std.ArrayList([]const u8) = .empty;
    for (try cbmc.argv(arena, given)) |argument| {
        if (!contains(&left_out, argument)) try arguments.append(arena, argument);
    }
    try arguments.appendSlice(arena, &added);
    return arguments.items;
}

/// The coverage of a run of CBMC that exited: its goals, or why it gave none.
fn coverage_of(arena: Allocator, result: cbmc_process.Result, features: CpuFeatures) Allocator.Error!Coverage {
    var coverage = parse(arena, result.stdout, features) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => Coverage{ .lines = &.{}, .errors = &.{}, .complete = false },
    };
    if (!coverage.complete and result.stderr.len > 0) {
        var errors: std.ArrayList([]const u8) = .empty;
        try errors.appendSlice(arena, coverage.errors);
        try errors.append(arena, result.stderr);
        coverage.errors = errors.items;
    }
    return coverage;
}

/// Reads the report that `cbmc --json-ui --cover location` writes.
pub fn parse(arena: Allocator, text: []const u8, features: CpuFeatures) !Coverage {
    const root = try json.parse(arena, text, features);
    if (root != .array) return error.ReportMalformed;
    var lines: std.ArrayList(Line) = .empty;
    var errors: std.ArrayList([]const u8) = .empty;
    var complete = false;
    for (root.array) |message| {
        if (message.get("goals")) |goals| {
            if (goals != .array) return error.ReportMalformed;
            complete = true;
            for (goals.array) |goal| try append_goal(arena, goal, &lines);
        }
        if (cbmc.error_of(message)) |error_text| try errors.append(arena, error_text);
    }
    return .{ .lines = try merged(arena, lines.items), .errors = errors.items, .complete = complete };
}

/// Appends each line of `goal`'s block to `lines`. `basicBlockLines` maps each file to the
/// functions of the block in it, and each function to its lines, such as `47,48` or `16-18`.
fn append_goal(arena: Allocator, goal: json.Value, lines: *std.ArrayList(Line)) Allocator.Error!void {
    const reached = std.mem.eql(u8, cbmc.string_of(goal, "status") orelse "", "satisfied");
    const files = goal.get("basicBlockLines") orelse return;
    if (files != .object) return;
    for (files.object) |file| {
        if (file.value != .object) continue;
        for (file.value.object) |function| {
            if (function.value != .string) continue;
            try append_lines(arena, file.name, function.value.string, reached, lines);
        }
    }
}

/// Appends each line of `text`, lines and ranges of lines joined by commas, to `lines`.
fn append_lines(arena: Allocator, path: []const u8, text: []const u8, reached: bool, lines: *std.ArrayList(Line)) Allocator.Error!void {
    var parts = std.mem.splitScalar(u8, text, ',');
    while (parts.next()) |part| {
        const range = range_of(part) orelse continue;
        for (range.first..@as(usize, range.last) + 1) |line| {
            try lines.append(arena, .{ .path = path, .line = @intCast(line), .reached = reached });
        }
    }
}

const Range = struct { first: u32, last: u32 };

/// The lines of `part`, one line such as `47` or a range such as `16-18`. Null for text that is
/// neither, and for a range of more than `range_lines_max` lines.
fn range_of(part: []const u8) ?Range {
    const dash = std.mem.indexOfScalar(u8, part, '-');
    const first_text = if (dash) |at| part[0..at] else part;
    const first = std.fmt.parseInt(u32, first_text, 10) catch return null;
    const last = if (dash) |at| std.fmt.parseInt(u32, part[at + 1 ..], 10) catch return null else first;
    if (first == 0 or last < first or last - first >= range_lines_max) return null;
    return .{ .first = first, .last = last };
}

/// `lines` in the order of the path and then of the line, each line once, reached when one of its
/// copies is.
fn merged(arena: Allocator, lines: []Line) Allocator.Error![]const Line {
    std.mem.sort(Line, lines, {}, before);
    var kept: std.ArrayList(Line) = .empty;
    for (lines) |line| {
        if (kept.items.len > 0) {
            const last = &kept.items[kept.items.len - 1];
            if (last.line == line.line and std.mem.eql(u8, last.path, line.path)) {
                last.reached = last.reached or line.reached;
                continue;
            }
        }
        try kept.append(arena, line);
    }
    return kept.items;
}

fn before(_: void, a: Line, b: Line) bool {
    return switch (std.mem.order(u8, a.path, b.path)) {
        .lt => true,
        .gt => false,
        .eq => a.line < b.line,
    };
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

// Tests.

const testing = std.testing;

test "parse gives each line of a block once, reached when one of its blocks is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text =
        \\[{"program":"CBMC 6.11.0 (cbmc-6.11.0)"},
        \\{"goals":[
        \\ {"basicBlockLines":{"/w/p.zig":{"p_f__1":"47,48"}},"goal":"p_f__1.coverage.1","status":"satisfied"},
        \\ {"basicBlockLines":{"/w/p.zig":{"p_f__1":"48"}},"goal":"p_f__1.coverage.2","status":"failed"},
        \\ {"basicBlockLines":{"/w/p.zig":{"p_f__1":"16-18"},"/w/a.zig":{"a_g__2":"3"}},"goal":"p_f__1.coverage.3","status":"failed"},
        \\ {"goal":"p_f__1.coverage.4","status":"satisfied"}
        \\],"goalsCovered":2,"totalGoals":4}]
    ;
    const coverage = try parse(arena_state.allocator(), text, .{});
    try testing.expect(coverage.complete);
    const expected = [_]Line{
        .{ .path = "/w/a.zig", .line = 3, .reached = false },
        .{ .path = "/w/p.zig", .line = 16, .reached = false },
        .{ .path = "/w/p.zig", .line = 17, .reached = false },
        .{ .path = "/w/p.zig", .line = 18, .reached = false },
        .{ .path = "/w/p.zig", .line = 47, .reached = true },
        .{ .path = "/w/p.zig", .line = 48, .reached = true },
    };
    try testing.expectEqual(expected.len, coverage.lines.len);
    for (expected, coverage.lines) |want, got| {
        try testing.expectEqualStrings(want.path, got.path);
        try testing.expectEqual(want.line, got.line);
        try testing.expectEqual(want.reached, got.reached);
    }
}

test "parse says that a report with no goals is not complete, and keeps CBMC's errors" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text =
        \\[{"program":"CBMC 6.11.0 (cbmc-6.11.0)"},{"messageText":"no such function","messageType":"ERROR"}]
    ;
    const coverage = try parse(arena_state.allocator(), text, .{});
    try testing.expect(!coverage.complete);
    try testing.expectEqual(1, coverage.errors.len);
    try testing.expectEqualStrings("no such function", coverage.errors[0]);
}

test "range_of reads a line and a range, and refuses other text and a range too long" {
    try testing.expectEqual(Range{ .first = 47, .last = 47 }, range_of("47").?);
    try testing.expectEqual(Range{ .first = 16, .last = 18 }, range_of("16-18").?);
    try testing.expectEqual(Range{ .first = 1, .last = range_lines_max }, range_of("1-65536").?);
    try testing.expectEqual(null, range_of("1-65537"));
    try testing.expectEqual(null, range_of("18-16"));
    try testing.expectEqual(null, range_of("0"));
    try testing.expectEqual(null, range_of("a"));
    try testing.expectEqual(null, range_of("3-"));
}

test "argv runs the proof's command in the mode of coverage, with no trace and no leak check" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const options: cbmc.Options = .{ .c_path = "w/p.sapo.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .unwind = 3, .coverage = true, .features = undefined };
    const joined = try std.mem.join(arena, " ", try argv(arena, options, "w/p.sapo.c.sapo_proof_a.i"));
    try testing.expectEqualStrings("cbmc w/p.sapo.c.sapo_proof_a.i --function sapo_proof_a --arch x86_64 --os linux --json-ui " ++
        "--drop-unused-functions --unwind 3 --unwindset " ++ rewrite_remainder.unwindset ++
        " --object-bits 16 --sat-solver minisat2 --cover location --no-assertions", joined);
}

test "argv runs every path at once for a proof that checks each path apart" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const options: cbmc.Options = .{ .c_path = "w/p.sapo.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .paths = true, .coverage = true, .features = undefined };
    const arguments = try argv(arena, options, "w/p.sapo.c.sapo_proof_a.i");
    try testing.expect(!contains(arguments, "--paths"));
    try testing.expect(!contains(arguments, "lifo"));
    try testing.expect(contains(arguments, "--cover"));
}

test "argv reads the goto program of a proof with contracts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const contract: @import("contract_check.zig").FunctionContract = .{ .function = "f", .contract = "c", .declaration = "", .places_len = 1 };
    const options: cbmc.Options = .{ .c_path = "w/p.sapo.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .function_contract = contract, .coverage = true, .features = undefined };
    const arguments = try argv(arena, options, "w/p.contracts.goto");
    try testing.expectEqualStrings("w/p.contracts.goto", arguments[1]);
    try testing.expect(!contains(arguments, "--function"));
    try testing.expect(contains(arguments, "--unwindset"));
    try testing.expect(!contains(arguments, "--unwinding-assertions"));
}

test "run gives the coverage that the cache keeps, with no second run of CBMC" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    // /bin/sh runs the program of the proof as a script, which counts its runs.
    const script = try std.fmt.allocPrint(arena, "echo run >> '{s}/runs'; echo '[{{\"goals\": []}}]'\n", .{root});
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.sapo.c.i", .data = script });
    const results: cache.Cache = .{ .directory = try std.fs.path.join(arena, &.{ root, "results" }), .identity = @splat(1), .kissat_program = "kissat", .features = .{} };
    const options: cbmc.Options = .{
        .program = "/bin/sh",
        .c_path = try std.fs.path.join(arena, &.{ root, "proofs.sapo.c" }),
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .features = .{},
        .coverage = true,
        .cache = &results,
    };
    const program_path = try std.fs.path.join(arena, &.{ root, "proofs.sapo.c.i" });
    try testing.expect((try run(arena, testing.io, options, program_path)).complete);
    try testing.expect((try run(arena, testing.io, options, program_path)).complete);
    try testing.expectEqualStrings("run\n", try tmp.dir.readFileAlloc(testing.io, "runs", arena, .limited(64)));
}
