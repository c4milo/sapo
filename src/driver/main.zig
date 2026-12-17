//! The sapo driver: reads the C of a proof build, rewrites it for CBMC, runs CBMC once for each
//! proof, and reports. `add_proofs` in build.zig runs it; a person can run it by hand too.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_contracts = @import("cbmc_contracts.zig");
const contract_check = @import("contract_check.zig");
const manifest = @import("manifest.zig");
const report = @import("report.zig");
const rewrite = @import("rewrite.zig");
const stubs = @import("stubs.zig");
const invariants = @import("invariants.zig");
const Locator = @import("locate.zig").Locator;
const main_runs = @import("main_runs.zig");
const memory_slots = @import("memory_slots.zig");
const Runs = main_runs.Runs;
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
    \\  --memory-slots=<dir>
    \\                      the slots of memory that every run of sapo shares; add_proofs
    \\                      gives a directory in Zig's global cache
    \\  --module=<file>     the root file of a module the proofs use; give one for each module
    \\  --proof=<name>      prove only this proof; give it again for each other proof
    \\  --cbmc=<program>    the CBMC program (default: cbmc)
    \\  --work=<dir>        where the rewritten C goes (default: beside the C)
    \\  --object-bits=<n>   the bits of a pointer that CBMC gives to the object number, for each
    \\                      proof that sets none (16, or 12 for a proof with loop invariants)
    \\  --timeout=<s>       stop CBMC after this many seconds on one proof; 0 for no limit (600)
    \\  --memory=<MiB>      stop CBMC when it holds more memory than this on one proof, for each
    \\                      proof whose options set no .memory_mib (4096)
    \\  --memory-total=<MiB>
    \\                      the memory that the runs of CBMC may hold at once (half of the
    \\                      machine's memory)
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
    /// The directory of the slots of memory that every driver shares (decision 20).
    memory_slots: []const u8 = "",
    modules: []const []const u8 = &.{},
    proofs: []const []const u8 = &.{},
    cbmc_program: []const u8 = "cbmc",
    work: ?[]const u8 = null,
    /// Null when the arguments give none: each proof then takes the default of its kind.
    object_bits: ?u32 = null,
    timeout_seconds: u32 = cbmc.timeout_seconds_default,
    solver: cbmc.Solver = cbmc.solver_default,
    /// Null runs as many CBMC processes at once as the host has CPUs.
    jobs: ?u32 = null,
    /// The MiB of memory one run of CBMC may hold, for a proof whose options set none. Null takes
    /// `cbmc.memory_mib_default`, or the memory total where the total is smaller.
    memory_mib: ?u32 = null,
    /// The MiB of memory that the runs of CBMC may hold at once. Null takes half of the machine's
    /// memory (decision 19).
    memory_total_mib: ?u32 = null,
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
            error.MissingMemorySlots => "--memory-slots=<dir> is missing",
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
    MissingMemorySlots,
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
    if (arguments.memory_slots.len == 0) return error.MissingMemorySlots;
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
    } else if (value_of(argument, "--memory-slots=")) |value| {
        arguments.memory_slots = value;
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
        arguments.jobs = try parse_positive(value);
    } else if (value_of(argument, "--memory=")) |value| {
        arguments.memory_mib = try parse_positive(value);
    } else if (value_of(argument, "--memory-total=")) |value| {
        arguments.memory_total_mib = try parse_positive(value);
    } else return error.UnknownArgument;
}

fn parse_number(value: []const u8) ArgumentError!u32 {
    return std.fmt.parseInt(u32, value, 10) catch error.InvalidNumber;
}

/// A number that must be more than 0: a count of jobs, or a limit of memory, which has no "no
/// limit".
fn parse_positive(value: []const u8) ArgumentError!u32 {
    const number = try parse_number(value);
    if (number == 0) return error.InvalidNumber;
    return number;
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

/// Writes the C that CBMC reads, and returns its path, or null when a stub is not in the C or a
/// loop invariant cannot be made into a contract.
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
    const stubbed = stubs.resolve(arena, c_text, proofs) catch |failure| {
        try context.errors.print("sapo: {s} holds no pointer to a function of a stub ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
        return null;
    };
    const output = try rewrite.rewrite(arena, locator, c_text, rewritten_path, stubbed);
    var refusal: []const u8 = "";
    invariants.resolve(arena, output.text, locator, proofs, &refusal) catch |failure| switch (failure) {
        error.InvariantRefused => {
            try context.errors.print("sapo: {s}\n", .{refusal});
            return null;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    contract_check.resolve(arena, output.text, proofs, &refusal) catch |failure| switch (failure) {
        error.ContractRefused => {
            try context.errors.print("sapo: {s}\n", .{refusal});
            return null;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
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
    const limits = try main_runs.memory_limits(context, arguments, selected) orelse return exit_unusable;
    var slots = memory_slots.Slots.open(context.io, arguments.memory_slots, limits.total_mib) catch |failure| {
        try context.errors.print("sapo: cannot open the memory slots at {s}: {s}\n", .{ arguments.memory_slots, @errorName(failure) });
        return exit_unusable;
    };
    defer slots.close(context.io);
    var runs: Runs = try .init(arena, context.io, selected.len, jobs_of(arguments), &slots);
    var passed: usize = 0;
    for (selected, 0..) |proof, index| {
        main_runs.start_runs(context, &runs, limits.arguments, rewritten_path, selected, index) catch |failure| {
            runs.cancel(index);
            if (failure != error.MemoryWaitTooLong) try context.errors.print("sapo: cannot lock the memory of a run: {s}\n", .{@errorName(failure)});
            return exit_unusable;
        };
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

pub fn cbmc_options(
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
        .object_bits = cbmc.object_bits_of(proof.object_bits, arguments.object_bits, proof.contracts.len > 0 or proof.function_contract != null),
        .timeout_seconds = arguments.timeout_seconds,
        .memory_mib = proof.memory_mib orelse arguments.memory_mib orelse cbmc.memory_mib_default,
        .solver = proof.solver orelse arguments.solver,
        .defines = proof.defines,
        .features = features,
        .contracts = proof.contracts,
        .function_contract = proof.function_contract,
        .goto_cc = try cbmc_contracts.suite_program(arena, arguments.cbmc_program, "goto-cc"),
        .goto_instrument = try cbmc_contracts.suite_program(arena, arguments.cbmc_program, "goto-instrument"),
    };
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
    _ = @import("c_text.zig");
    _ = @import("cbmc_json.zig");
    _ = @import("cbmc_contracts.zig");
    _ = @import("checks.zig");
    _ = @import("invariants.zig");
    _ = @import("invariants_json.zig");
    _ = @import("contract_check.zig");
    _ = @import("cbmc_trace.zig");
    _ = @import("lines.zig");
    _ = @import("locate.zig");
    _ = @import("loops.zig");
    _ = @import("main_runs.zig");
    _ = @import("purity.zig");
    _ = @import("memory.zig");
    _ = @import("memory_slots.zig");
    _ = @import("cbmc_process.zig");
    _ = @import("replay.zig");
}

const testing = std.testing;

test "parse_arguments reads the solver, the jobs and the memory, and refuses 0 for each count" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots", "--solver=cadical", "--jobs=3", "--memory=512", "--memory-total=2048" });
    try testing.expectEqual(.cadical, arguments.solver);
    try testing.expectEqual(3, arguments.jobs.?);
    try testing.expectEqual(512, arguments.memory_mib.?);
    try testing.expectEqual(2048, arguments.memory_total_mib.?);
    for ([_][]const u8{ "--jobs=0", "--memory=0", "--memory-total=0" }) |zero| {
        try testing.expectError(error.InvalidNumber, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots", zero }));
    }
    try testing.expectError(error.UnknownSolver, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots", "--solver=z3" }));
}

test "parse_arguments refuses arguments without the C, Zig's lib or the memory slots" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("/slots", (try parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots" })).memory_slots);
    try testing.expectError(error.ExpectedVerify, parse_arguments(arena, &.{ "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingC, parse_arguments(arena, &.{ "verify", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingZigLib, parse_arguments(arena, &.{ "verify", "--c=p.c", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingMemorySlots, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib" }));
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

test "cbmc_options takes the memory limit of the proof first, then of the arguments, then the default" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .memory_mib = 300 };
    const given: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib", .memory_mib = 700 };
    try testing.expectEqual(300, (try cbmc_options(arena, given, .{}, "p.sapo.c", proof)).memory_mib);
    const own_none: manifest.Proof = .{ .name = "proof_b", .unwind = null, .should_fail = false };
    try testing.expectEqual(700, (try cbmc_options(arena, given, .{}, "p.sapo.c", own_none)).memory_mib);
    const no_flag: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib" };
    try testing.expectEqual(cbmc.memory_mib_default, (try cbmc_options(arena, no_flag, .{}, "p.sapo.c", own_none)).memory_mib);
}

test "cbmc_options gives a proof that checks a contract the object bits of a proof with contracts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const given: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib" };
    const contract: contract_check.FunctionContract = .{ .function = "f", .contract = "c", .declaration = "", .places_len = 1 };
    const checked: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .function_contract = contract };
    try testing.expectEqual(cbmc.object_bits_contracts_default, (try cbmc_options(arena, given, .{}, "p.sapo.c", checked)).object_bits);
    const plain: manifest.Proof = .{ .name = "proof_b", .unwind = null, .should_fail = false };
    try testing.expectEqual(cbmc.object_bits_default, (try cbmc_options(arena, given, .{}, "p.sapo.c", plain)).object_bits);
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
