//! The compiles of `sapo refusals` (decision 35): at most `--jobs` at once, each under a time limit
//! and a memory limit, and each while it holds the slots of its memory limit, as a run of CBMC
//! does (decisions 19 and 20). It is a piece of `refusals.zig`.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc_process = @import("cbmc_process.zig");
const main_runs = @import("main_runs.zig");
const memory = @import("memory.zig");
const memory_slots = @import("memory_slots.zig");

/// The MiB of memory that one compile may hold: one slot. On 2026-12-19, a compile of an instance
/// of a set over `std.math` held 80 MiB.
pub const compile_memory_mib = memory_slots.slot_mib;
/// The seconds that one compile may take. On 2026-12-19, a compile of an instance took 0.16 s.
pub const compile_timeout_seconds = 600;
/// The bytes of output that one compile may write to each of stdout and stderr.
pub const compile_output_len_max = 16 * 1024 * 1024;

/// What a compile gave.
pub const Compiled = struct {
    succeeded: bool,
    /// The first line of Zig's errors when the compile failed, with the path of a file in the
    /// working directory from that directory. Null when Zig wrote no error, and when the step
    /// stopped the compile at its time limit or at its memory limit, since Zig then wrote nothing.
    first_error: ?[]const u8,
};

/// What the compiles share.
pub const Context = struct {
    arena: Allocator,
    io: Io,
    errors: *Io.Writer,
    jobs: u32,
    slots: *memory_slots.Slots,
    /// The working directory, which shortens the path of each error.
    cwd: []const u8,
};

/// One compile: its arguments and the MiB of memory that it may hold.
const Task = struct {
    argv: []const []const u8,
    memory_mib: u32,
};

const Runs = main_runs.RunsOf(Task, cbmc_process.Error!cbmc_process.Result, run_one);

fn run_one(arena_state: *std.heap.ArenaAllocator, io: Io, task: Task) cbmc_process.Error!cbmc_process.Result {
    return cbmc_process.run(arena_state.allocator(), io, task.argv, null, .{
        .timeout_seconds = compile_timeout_seconds,
        .memory_bytes = @as(u64, task.memory_mib) * memory.mib_bytes,
        .output_len_max = compile_output_len_max,
    });
}

/// Runs each compile of `argvs`, and gives what each one gave, in order. Null when the step cannot
/// run a compile or lock its memory, after it wrote why.
pub fn compile_all(context: Context, argvs: []const []const []const u8) !?[]const Compiled {
    var runs: Runs = try .init(context.arena, context.io, argvs.len, context.jobs, context.slots);
    const found = try context.arena.alloc(Compiled, argvs.len);
    for (argvs, 0..) |_, index| {
        start(context, &runs, argvs, index) catch |failure| {
            runs.cancel(index);
            if (failure != error.MemoryWaitTooLong) try context.errors.print("sapo: cannot lock the memory of a compile: {s}\n", .{@errorName(failure)});
            return null;
        };
        const result = runs.finish(index) catch |failure| {
            runs.cancel(index + 1);
            try context.errors.print("sapo: cannot run {s}: {s}\n", .{ argvs[index][0], @errorName(failure) });
            return null;
        };
        found[index] = try compiled(context.arena, context.cwd, result);
        runs.release(index);
    }
    return found;
}

/// Starts the compiles that may go on beside compile `index`, as `main_runs.start_runs` starts
/// the runs of CBMC.
fn start(context: Context, runs: *Runs, argvs: []const []const []const u8, index: usize) !void {
    while (runs.started < argvs.len and runs.started < index + runs.jobs) {
        if (runs.started == index) {
            try runs.wait_for_memory(context.errors, compile_memory_mib);
        } else if (!try runs.take_memory(compile_memory_mib)) break;
        runs.start(.{ .argv = argvs[runs.started], .memory_mib = compile_memory_mib });
    }
}

/// What `result` gave, with its first error copied into `arena`, since the run's arena goes.
fn compiled(arena: Allocator, cwd: []const u8, result: cbmc_process.Result) Allocator.Error!Compiled {
    if (result.succeeded) return .{ .succeeded = true, .first_error = null };
    const line = first_error(result.stderr) orelse return .{ .succeeded = false, .first_error = null };
    return .{ .succeeded = false, .first_error = try arena.dupe(u8, shorten(cwd, line)) };
}

/// The first line of `stderr` that holds an error of Zig, as `<path>:<line>:<column>: error:
/// <message>` or `error: <message>`.
pub fn first_error(stderr: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, "error: ") or std.mem.indexOf(u8, line, ": error: ") != null) return line;
    }
    return null;
}

/// `line` with the path of a file in `cwd` from `cwd`, as the report gives each path.
pub fn shorten(cwd: []const u8, line: []const u8) []const u8 {
    if (cwd.len == 0 or !std.mem.startsWith(u8, line, cwd)) return line;
    if (line.len == cwd.len or line[cwd.len] != '/') return line;
    return line[cwd.len + 1 ..];
}

const testing = std.testing;

test "first_error gives the first line with an error of Zig, and shorten gives its path from the working directory" {
    const stderr =
        \\/w/items.zig:20:18: error: invalid operands to binary expression: 'bool' and 'comptime_int'
        \\    return value % 2 == 0;
        \\/w/other.zig:3:1: error: a second error
        \\
    ;
    try testing.expectEqualStrings("/w/items.zig:20:18: error: invalid operands to binary expression: 'bool' and 'comptime_int'", first_error(stderr).?);
    try testing.expectEqualStrings("error: no module named 'codec'", first_error("note: first\nerror: no module named 'codec'\n").?);
    try testing.expectEqual(null, first_error("referenced by:\n    root\n"));
    try testing.expectEqualStrings("items.zig:20:18: error: x", shorten("/w", "/w/items.zig:20:18: error: x"));
    try testing.expectEqualStrings("/wide/items.zig:1:1: error: x", shorten("/w", "/wide/items.zig:1:1: error: x"));
    try testing.expectEqualStrings("/root/zig/lib/std/math.zig:249:17: error: x", shorten("/w", "/root/zig/lib/std/math.zig:249:17: error: x"));
}

test "compile_all gives what each compile gave, in order, and stops none that ends by itself" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    const root = try temporary.dir.realPathFileAlloc(testing.io, ".", arena);
    var slots: memory_slots.Slots = try .open(testing.io, try std.fs.path.join(arena, &.{ root, "slots" }), 2 * memory_slots.slot_mib);
    defer slots.close(testing.io);
    var errors: Io.Writer.Allocating = .init(arena);
    const context: Context = .{ .arena = arena, .io = testing.io, .errors = &errors.writer, .jobs = 2, .slots = &slots, .cwd = root };
    const refused = try std.fmt.allocPrint(arena, "echo '{s}/items.zig:2:5: error: refused' >&2; exit 1", .{root});
    const found = (try compile_all(context, &.{
        &.{ "/bin/sh", "-c", refused },
        &.{ "/bin/sh", "-c", "echo 'error: not a refusal' >&2; exit 0" },
        &.{ "/bin/sh", "-c", "echo 'a note' >&2; exit 1" },
    })).?;
    try testing.expectEqualStrings("items.zig:2:5: error: refused", found[0].first_error.?);
    try testing.expect(!found[0].succeeded);
    try testing.expect(found[1].succeeded and found[1].first_error == null);
    try testing.expect(!found[2].succeeded and found[2].first_error == null);
}
