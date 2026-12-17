//! The sapo driver: reads the C of a proof build, rewrites it for CBMC, runs CBMC once for each
//! proof, and reports. `add_proofs` in build.zig runs it; a person can run it by hand too.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const manifest = @import("manifest.zig");
const report = @import("report.zig");
const rewrite = @import("rewrite.zig");
const stubs = @import("stubs.zig");
const Locator = @import("locate.zig").Locator;
const CpuFeatures = @import("stdx").platform.CpuFeatures;

/// The longest C file the driver reads.
pub const c_len_max = 1024 * 1024 * 1024;
/// The bytes of each buffer the driver writes its report through.
pub const output_buffer_len = 64 * 1024;

pub const exit_success = 0;
pub const exit_failed = 1;
pub const exit_unusable = 2;

const usage =
    \\usage: sapo verify --c=<file.c> --zig-lib=<dir> [option]...
    \\
    \\Proves each proof of a proof build: the C that the Zig C backend wrote from sapo's proof
    \\root. A build makes it with add_proofs from sapo's build.zig.
    \\
    \\options:
    \\  --c=<file.c>        the C of the proof build
    \\  --zig-lib=<dir>     Zig's lib directory, which holds zig.h and std
    \\  --module=<file>     the root file of a module the proofs use; give one for each module
    \\  --proof=<name>      prove only this proof; give it again for each other proof
    \\  --cbmc=<program>    the CBMC program (default: cbmc)
    \\  --work=<dir>        where the rewritten C goes (default: beside the C)
    \\  --object-bits=<n>   the bits of a pointer that CBMC gives to the object number (16)
    \\  --timeout=<s>       stop CBMC after this many seconds on one proof; 0 for no limit (600)
    \\  --solver=<name>     the SAT solver of a proof that chooses none: minisat, cadical or
    \\                      kissat (minisat)
    \\  --jobs=<n>          the proofs CBMC proves at once (the number of CPUs)
    \\
    \\exit status: 0 when each proof gives the result it expects, 1 when one does not, 2 when
    \\the driver cannot run.
    \\
;

pub const Arguments = struct {
    c_path: []const u8 = "",
    zig_lib: []const u8 = "",
    modules: []const []const u8 = &.{},
    proofs: []const []const u8 = &.{},
    cbmc_program: []const u8 = "cbmc",
    work: ?[]const u8 = null,
    object_bits: u32 = cbmc.object_bits_default,
    timeout_seconds: u32 = cbmc.timeout_seconds_default,
    solver: cbmc.Solver = cbmc.solver_default,
    /// Null runs as many CBMC processes at once as the host has CPUs.
    jobs: ?u32 = null,
};

pub const Context = struct {
    arena: Allocator,
    io: Io,
    out: *Io.Writer,
    errors: *Io.Writer,
    /// The CPU features that `main` read once when the driver started, for stdx's json decoder.
    features: CpuFeatures,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const all_arguments = try init.minimal.args.toSlice(arena);
    var output_buffer: [output_buffer_len]u8 = undefined;
    var error_buffer: [output_buffer_len]u8 = undefined;
    var out = Io.File.stdout().writerStreaming(init.io, &output_buffer);
    var errors = Io.File.stderr().writerStreaming(init.io, &error_buffer);
    const context: Context = .{
        .arena = arena,
        .io = init.io,
        .out = &out.interface,
        .errors = &errors.interface,
        .features = .detect(),
    };
    const status = try run(&context, if (all_arguments.len == 0) all_arguments else all_arguments[1..]);
    try errors.interface.flush();
    try out.interface.flush();
    std.process.exit(status);
}

/// Runs the driver on `given`, the arguments without the program name, and returns the exit
/// status.
pub fn run(context: *const Context, given: []const []const u8) !u8 {
    const arguments = parse_arguments(context.arena, given) catch |failure| {
        const reason = switch (failure) {
            error.OutOfMemory => return failure,
            error.ExpectedVerify => "the first argument must be the command verify",
            error.UnknownArgument => "an argument is not an option sapo knows",
            error.MissingC => "--c=<file.c> is missing",
            error.MissingZigLib => "--zig-lib=<dir> is missing",
            error.InvalidNumber => "--object-bits and --timeout take a number, and --jobs a number above 0",
            error.UnknownSolver => "--solver takes minisat, cadical or kissat",
        };
        try context.errors.print("sapo: {s}\n\n{s}", .{ reason, usage });
        return exit_unusable;
    };
    return verify(context, arguments);
}

pub const ArgumentError = error{
    ExpectedVerify,
    UnknownArgument,
    MissingC,
    MissingZigLib,
    InvalidNumber,
    UnknownSolver,
} || Allocator.Error;

pub fn parse_arguments(arena: Allocator, given: []const []const u8) ArgumentError!Arguments {
    if (given.len == 0 or !std.mem.eql(u8, given[0], "verify")) return error.ExpectedVerify;
    var arguments: Arguments = .{};
    var modules: std.ArrayList([]const u8) = .empty;
    var proofs: std.ArrayList([]const u8) = .empty;
    for (given[1..]) |argument| {
        if (value_of(argument, "--module=")) |value| {
            try modules.append(arena, value);
        } else if (value_of(argument, "--proof=")) |value| {
            try proofs.append(arena, value);
        } else try parse_path(&arguments, argument);
    }
    if (arguments.c_path.len == 0) return error.MissingC;
    if (arguments.zig_lib.len == 0) return error.MissingZigLib;
    arguments.modules = modules.items;
    arguments.proofs = proofs.items;
    return arguments;
}

/// Reads an argument that names a file or a directory, or passes it to `parse_setting`.
fn parse_path(arguments: *Arguments, argument: []const u8) ArgumentError!void {
    if (value_of(argument, "--c=")) |value| {
        arguments.c_path = value;
    } else if (value_of(argument, "--zig-lib=")) |value| {
        arguments.zig_lib = value;
    } else if (value_of(argument, "--cbmc=")) |value| {
        arguments.cbmc_program = value;
    } else if (value_of(argument, "--work=")) |value| {
        arguments.work = value;
    } else return parse_setting(arguments, argument);
}

/// Reads an argument that sets a number or the solver.
fn parse_setting(arguments: *Arguments, argument: []const u8) ArgumentError!void {
    if (value_of(argument, "--object-bits=")) |value| {
        arguments.object_bits = try parse_number(value);
    } else if (value_of(argument, "--timeout=")) |value| {
        arguments.timeout_seconds = try parse_number(value);
    } else if (value_of(argument, "--solver=")) |value| {
        arguments.solver = std.meta.stringToEnum(cbmc.Solver, value) orelse return error.UnknownSolver;
    } else if (value_of(argument, "--jobs=")) |value| {
        const jobs = try parse_number(value);
        if (jobs == 0) return error.InvalidNumber;
        arguments.jobs = jobs;
    } else return error.UnknownArgument;
}

fn parse_number(value: []const u8) ArgumentError!u32 {
    return std.fmt.parseInt(u32, value, 10) catch error.InvalidNumber;
}

fn value_of(argument: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, argument, prefix)) return null;
    return argument[prefix.len..];
}

fn verify(context: *const Context, arguments: Arguments) !u8 {
    const c_text = try read_c(context, arguments) orelse return exit_unusable;
    const proofs = try read_proofs(context, arguments, c_text) orelse return exit_unusable;
    var locator = try locator_of(context, arguments);
    const rewritten_path = try write_rewritten(context, arguments, &locator, c_text, proofs) orelse
        return exit_unusable;
    return run_proofs(context, arguments, &locator, rewritten_path, proofs);
}

/// The C of the proof build, or null when the driver cannot read it.
fn read_c(context: *const Context, arguments: Arguments) !?[]const u8 {
    return Io.Dir.cwd().readFileAlloc(context.io, arguments.c_path, context.arena, .limited(c_len_max)) catch |failure| {
        try context.errors.print("sapo: cannot read {s}: {s}\n", .{ arguments.c_path, @errorName(failure) });
        return null;
    };
}

/// The proofs of the manifest in `c_text`, or null when it holds none, or none that the arguments
/// name.
fn read_proofs(context: *const Context, arguments: Arguments, c_text: []const u8) !?[]manifest.Proof {
    const proofs = manifest.parse(context.arena, c_text) catch |failure| {
        try context.errors.print("sapo: {s} holds no proof manifest ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
        return null;
    };
    if (proofs.len == 0) {
        try context.errors.print("sapo: the proof file declares no proof: a public fn () void whose name starts with proof_, in the file or in its pub const proofs\n", .{});
        return null;
    }
    for (arguments.proofs) |wanted| {
        if (has_proof(proofs, wanted)) continue;
        try context.errors.print("sapo: no proof is named {s}\n", .{wanted});
        return null;
    }
    return proofs;
}

/// A locator over the directory of each module and over the standard library.
fn locator_of(context: *const Context, arguments: Arguments) !Locator {
    var roots: std.ArrayList([]const u8) = .empty;
    for (arguments.modules) |module| try roots.append(context.arena, std.fs.path.dirname(module) orelse ".");
    try roots.append(context.arena, try std.fs.path.join(context.arena, &.{ arguments.zig_lib, "std" }));
    return .init(context.arena, context.io, roots.items);
}

/// Writes the C that CBMC reads, and returns its path, or null when a stub is not in the C.
fn write_rewritten(
    context: *const Context,
    arguments: Arguments,
    locator: *Locator,
    c_text: []const u8,
    proofs: []manifest.Proof,
) !?[]const u8 {
    const arena = context.arena;
    const work = arguments.work orelse (std.fs.path.dirname(arguments.c_path) orelse ".");
    const rewritten_path = try std.fs.path.join(arena, &.{ work, "proofs.sapo.c" });
    const stubbed = resolve_stubs(arena, c_text, proofs) catch |failure| {
        try context.errors.print("sapo: {s} holds no pointer to a function of a stub ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
        return null;
    };
    const output = try rewrite.rewrite(arena, locator, c_text, rewritten_path, stubbed);
    try Io.Dir.cwd().createDirPath(context.io, work);
    try Io.Dir.cwd().writeFile(context.io, .{ .sub_path = rewritten_path, .data = output.text });
    return rewritten_path;
}

/// Runs CBMC on each selected proof, writes the report, and returns the exit status.
fn run_proofs(
    context: *const Context,
    arguments: Arguments,
    locator: *Locator,
    rewritten_path: []const u8,
    proofs: []const manifest.Proof,
) !u8 {
    const arena = context.arena;
    const cwd = try std.process.currentPathAlloc(context.io, arena);
    const selected = try select(arena, proofs, arguments.proofs);
    var runs: Runs = try .init(arena, context.io, selected.len, jobs_of(arguments));
    var passed: usize = 0;
    for (selected, 0..) |proof, index| {
        while (runs.started < selected.len and runs.started < index + runs.jobs) {
            const next = selected[runs.started];
            runs.start(try cbmc_options(arena, arguments, context.features, rewritten_path, next));
        }
        const proved = runs.finish(index) catch |failure| {
            runs.cancel(index + 1);
            try context.errors.print("sapo: cannot run {s}: {s}\n", .{ arguments.cbmc_program, @errorName(failure) });
            return exit_unusable;
        };
        const verdict = try report.write_proof(context.out, arena, locator, cwd, proof, proved.outcome, proved.seconds);
        runs.release(index);
        if (verdict.passes()) passed += 1;
        try context.out.flush();
    }
    try context.out.print("sapo: {d} of {d} proofs gave the result they expect\n", .{ passed, selected.len });
    return if (passed == selected.len) exit_success else exit_failed;
}

/// Reads the stubs of each proof from the C, gives each proof the `-D` macros of its stubs, and
/// returns the C name of each function that a proof stubs (decision 15).
fn resolve_stubs(arena: Allocator, c_text: []const u8, proofs: []manifest.Proof) stubs.Error![]const []const u8 {
    var originals: std.ArrayList([]const u8) = .empty;
    for (proofs) |*proof| {
        const proof_stubs = try stubs.of_proof(arena, c_text, proof.name, proof.stubs);
        const defines = try arena.alloc([]const u8, proof_stubs.len);
        for (proof_stubs, defines) |stub, *define| {
            define.* = try stubs.define(arena, stub);
            if (!contains(originals.items, stub.original)) try originals.append(arena, stub.original);
        }
        proof.defines = defines;
    }
    return originals.items;
}

/// The proofs to run: those that `wanted` names, or each one when it names none.
fn select(arena: Allocator, proofs: []const manifest.Proof, wanted: []const []const u8) Allocator.Error![]const manifest.Proof {
    if (wanted.len == 0) return proofs;
    var selected: std.ArrayList(manifest.Proof) = .empty;
    for (proofs) |proof| {
        if (contains(wanted, proof.name)) try selected.append(arena, proof);
    }
    return selected.items;
}

fn jobs_of(arguments: Arguments) u32 {
    if (arguments.jobs) |jobs| return jobs;
    const count = std.Thread.getCpuCount() catch 1;
    return @intCast(@min(count, std.math.maxInt(u32)));
}

fn cbmc_options(
    arena: Allocator,
    arguments: Arguments,
    features: CpuFeatures,
    c_path: []const u8,
    proof: manifest.Proof,
) Allocator.Error!cbmc.Options {
    return .{
        .program = arguments.cbmc_program,
        .c_path = c_path,
        .zig_lib = arguments.zig_lib,
        .entry = try std.mem.concat(arena, u8, &.{ "sapo_", proof.name }),
        .unwind = proof.unwind,
        .object_bits = arguments.object_bits,
        .timeout_seconds = arguments.timeout_seconds,
        .solver = proof.solver orelse arguments.solver,
        .defines = proof.defines,
        .features = features,
    };
}

/// What one run of CBMC gave, and the seconds it took.
const Proved = struct {
    outcome: cbmc.Outcome,
    seconds: f64,
};

/// The runs of CBMC, at most `jobs` at once (decision 12). Each run has an arena of its own,
/// since runs go on at once, and the report reads the runs in the order of the proofs.
const Runs = struct {
    io: Io,
    jobs: u32,
    arenas: []std.heap.ArenaAllocator,
    futures: []Io.Future(cbmc.RunError!Proved),
    /// The runs started so far: runs `0..started`.
    started: usize = 0,

    fn init(arena: Allocator, io: Io, count: usize, jobs: u32) Allocator.Error!Runs {
        std.debug.assert(jobs > 0);
        return .{
            .io = io,
            .jobs = jobs,
            .arenas = try arena.alloc(std.heap.ArenaAllocator, count),
            .futures = try arena.alloc(Io.Future(cbmc.RunError!Proved), count),
        };
    }

    /// Starts the next run. A host with no room for another task runs it before this returns.
    fn start(runs: *Runs, options: cbmc.Options) void {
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

    fn finish(runs: *Runs, index: usize) cbmc.RunError!Proved {
        std.debug.assert(index < runs.started);
        return runs.futures[index].await(runs.io);
    }

    /// Frees what run `index` read, once the report holds it.
    fn release(runs: *Runs, index: usize) void {
        runs.arenas[index].deinit();
    }

    /// Stops each run from `first` on that started, and frees what each read.
    fn cancel(runs: *Runs, first: usize) void {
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

fn has_proof(proofs: []const manifest.Proof, name: []const u8) bool {
    for (proofs) |proof| {
        if (std.mem.eql(u8, proof.name, name)) return true;
    }
    return false;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

test {
    _ = cbmc;
    _ = manifest;
    _ = report;
    _ = rewrite;
    _ = stubs;
    _ = @import("assembly.zig");
    _ = @import("cbmc_json.zig");
    _ = @import("checks.zig");
    _ = @import("lines.zig");
    _ = @import("locate.zig");
    _ = @import("replay.zig");
}

const testing = std.testing;

test "parse_arguments reads the solver and the jobs, and refuses jobs of 0" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--solver=cadical", "--jobs=3" });
    try testing.expectEqual(.cadical, arguments.solver);
    try testing.expectEqual(3, arguments.jobs.?);
    try testing.expectError(error.InvalidNumber, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--jobs=0" }));
    try testing.expectError(error.UnknownSolver, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--solver=z3" }));
}

test "cbmc_options takes the solver of the proof first, then the solver of the arguments" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib", .solver = .kissat };
    const chosen = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_a", .unwind = 4, .should_fail = false, .solver = .cadical });
    try testing.expectEqual(.cadical, chosen.solver);
    try testing.expectEqualStrings("sapo_proof_a", chosen.entry);
    try testing.expectEqual(4, chosen.unwind.?);
    const left = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_b", .unwind = null, .should_fail = false });
    try testing.expectEqual(.kissat, left.solver);
}

test "resolve_stubs gives each proof the macros of its stubs, and lists each original once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const c_text =
        \\#define p_Pointers_original__1 sapo_stub_original_proof_a_0
        \\#define p_Pointers_replacement__2 sapo_stub_replacement_proof_a_0
        \\#define p_Pointers_original__3 sapo_stub_original_proof_b_0
        \\#define p_Pointers_replacement__4 sapo_stub_replacement_proof_b_0
        \\void const *const p_Pointers_original__1 = ((void const *)&f_twice__10);
        \\void const *const p_Pointers_replacement__2 = ((void const *)&f_fake__11);
        \\void const *const p_Pointers_original__3 = ((void const *)&f_twice__10);
        \\void const *const p_Pointers_replacement__4 = ((void const *)&f_other__12);
    ;
    var proofs = [_]manifest.Proof{
        .{ .name = "proof_a", .unwind = null, .should_fail = false, .stubs = 1 },
        .{ .name = "proof_b", .unwind = null, .should_fail = false, .stubs = 1 },
        .{ .name = "proof_c", .unwind = null, .should_fail = false },
    };
    const originals = try resolve_stubs(arena_state.allocator(), c_text, &proofs);
    try testing.expectEqual(1, originals.len);
    try testing.expectEqualStrings("f_twice__10", originals[0]);
    try testing.expectEqualStrings("SAPO_STUB_f_twice__10=f_fake__11", proofs[0].defines[0]);
    try testing.expectEqualStrings("SAPO_STUB_f_twice__10=f_other__12", proofs[1].defines[0]);
    try testing.expectEqual(0, proofs[2].defines.len);
    proofs[2].stubs = 1;
    try testing.expectError(error.StubMissing, resolve_stubs(arena_state.allocator(), c_text, &proofs));
}

test "select keeps the proofs that the arguments name, in the order of the manifest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const proofs: []const manifest.Proof = &.{
        .{ .name = "proof_a", .unwind = null, .should_fail = false },
        .{ .name = "proof_b", .unwind = null, .should_fail = false },
        .{ .name = "proof_c", .unwind = null, .should_fail = false },
    };
    const selected = try select(arena_state.allocator(), proofs, &.{ "proof_c", "proof_a" });
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("proof_a", selected[0].name);
    try testing.expectEqualStrings("proof_c", selected[1].name);
    try testing.expectEqual(3, (try select(arena_state.allocator(), proofs, &.{})).len);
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
