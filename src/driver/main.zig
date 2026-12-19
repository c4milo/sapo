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
const report_coverage = @import("report_coverage.zig");
const rewrite = @import("rewrite.zig");
const stubs = @import("stubs.zig");
const invariants = @import("invariants.zig");
const Locator = @import("locate.zig").Locator;
const main_runs = @import("main_runs.zig");
const main_arguments = @import("main_arguments.zig");
const main_programs = @import("main_programs.zig");
const memory_slots = @import("memory_slots.zig");
const preprocess = @import("preprocess.zig");
const shapes = @import("shapes.zig");
const refusals = @import("refusals.zig");
const Runs = main_runs.Runs;
const CpuFeatures = @import("stdx").platform.CpuFeatures;

/// The longest C file the driver reads.
pub const c_len_max = 1024 * 1024 * 1024;
/// The bytes of each buffer the driver writes its report through.
pub const output_buffer_len = 64 * 1024;

pub const exit_success = 0;
pub const exit_failed = 1;
pub const exit_unusable = 2;

pub const Arguments = main_arguments.Arguments;

pub const Context = struct {
    arena: Allocator,
    io: Io,
    out: *Io.Writer,
    errors: *Io.Writer,
    /// The CPU features that `main` read once when the driver started, for stdx's json decoder.
    features: CpuFeatures,
    /// The driver's environment, which the environment of each step extends. Null gives each step
    /// PATH alone.
    environ_map: ?*const std.process.Environ.Map = null,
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
        .environ_map = init.environ_map,
    };
    const status = try run(&context, if (all_arguments.len == 0) all_arguments else all_arguments[1..]);
    try errors.interface.flush();
    try out.interface.flush();
    std.process.exit(status);
}

/// Runs the driver on `given`, the arguments without the program name, and returns the exit
/// status.
pub fn run(context: *const Context, given: []const []const u8) !u8 {
    if (given.len > 0 and std.mem.eql(u8, given[0], "shapes")) return shapes.run(context.arena, context.io, context.errors, given[1..]);
    if (given.len > 0 and std.mem.eql(u8, given[0], "refusals")) return refusals.run(context.arena, context.io, context.errors, given[1..]);
    const arguments = main_arguments.parse_arguments(context.arena, given) catch |failure| {
        const reason = main_arguments.reason_of(failure) orelse return failure;
        try context.errors.print("sapo: {s}\n\n{s}", .{ reason, main_arguments.usage });
        return exit_unusable;
    };
    return verify(context, arguments);
}

fn verify(context: *const Context, given: Arguments) !u8 {
    const c_text = try read_c(context, given) orelse return exit_unusable;
    if (!try write_skipped(context, given, c_text)) return exit_unusable;
    const proofs = try read_proofs(context, given, c_text) orelse return exit_unusable;
    var arguments = given;
    arguments.architecture = try read_architecture(context, given, c_text) orelse return exit_unusable;
    var locator = try locator_of(context, arguments);
    const rewritten_path = try write_rewritten(context, arguments, &locator, c_text, proofs) orelse
        return exit_unusable;
    arguments.preprocessor = try preprocess.write_program(context.arena, context.io, work_of(arguments), arguments.zig_program, arguments.architecture);
    arguments.environ_map = try steps_environ(context, arguments.preprocessor);
    return run_proofs(context, arguments, &locator, rewritten_path, proofs);
}

/// The directory of the driver's files: `--work`, else the directory of the C.
fn work_of(arguments: Arguments) []const u8 {
    return arguments.work orelse (std.fs.path.dirname(arguments.c_path) orelse ".");
}

/// The environment of each step: the driver's, with the directory of `preprocessor` first on PATH.
fn steps_environ(context: *const Context, preprocessor: []const u8) Allocator.Error!*const std.process.Environ.Map {
    var empty: std.process.Environ.Map = .init(context.arena);
    const environ = try context.arena.create(std.process.Environ.Map);
    environ.* = try preprocess.environ_of(context.arena, context.environ_map orelse &empty, preprocessor);
    return environ;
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

/// Writes each function of an automatic set that takes no proof, with the reason, when the
/// arguments name no proof. Returns false when the C holds a list that sapo's root did not write.
fn write_skipped(context: *const Context, arguments: Arguments, c_text: []const u8) !bool {
    const skipped = manifest.skipped(context.arena, c_text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try context.errors.print("sapo: {s} holds no list of skipped functions ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
            return false;
        },
    };
    if (arguments.proofs.len > 0) return true;
    for (skipped) |one| try context.out.print("sapo: {s}: skipped, since {s}\n", .{ one.name, one.reason });
    return true;
}

/// The architecture that the C was built for, or null when the C names none that sapo proves.
fn read_architecture(context: *const Context, arguments: Arguments, c_text: []const u8) !?cbmc.Architecture {
    const name = manifest.architecture(context.arena, c_text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try context.errors.print("sapo: {s} names no architecture ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
            return null;
        },
    };
    return std.meta.stringToEnum(cbmc.Architecture, name) orelse {
        try context.errors.print("sapo: the proofs are built for {s}; sapo proves C built for x86_64 or aarch64\n", .{name});
        return null;
    };
}

/// A locator over the directory of each module and over the standard library.
fn locator_of(context: *const Context, arguments: Arguments) !Locator {
    var roots: std.ArrayList([]const u8) = .empty;
    for (arguments.modules) |module| try roots.append(context.arena, std.fs.path.dirname(module) orelse ".");
    const library = try std.fs.path.join(context.arena, &.{ arguments.zig_lib, "std" });
    try roots.append(context.arena, library);
    var locator: Locator = try .init(context.arena, context.io, roots.items);
    locator.library = library;
    return locator;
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
    const work = work_of(arguments);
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
    if (!try check_programs(context, arguments, rewritten_path, selected)) return exit_unusable;
    const limits = try main_runs.memory_limits(context, arguments, selected) orelse return exit_unusable;
    var slots = memory_slots.Slots.open(context.io, arguments.memory_slots, limits.total_mib) catch |failure| {
        try context.errors.print("sapo: cannot open the memory slots at {s}: {s}\n", .{ arguments.memory_slots, @errorName(failure) });
        return exit_unusable;
    };
    defer slots.close(context.io);
    var runs: Runs = try .init(arena, context.io, selected.len, jobs_of(arguments), &slots);
    const passed = try report_runs(context, limits.arguments, locator, cwd, &runs, rewritten_path, selected) orelse
        return exit_unusable;
    try context.out.print("sapo: {d} of {d} proofs gave the result they expect\n", .{ passed, selected.len });
    return if (passed == selected.len) exit_success else exit_failed;
}

/// Runs each selected proof, writes its report, and then writes the LCOV file of the coverage.
/// Returns the count of the proofs that gave the result they expect, or null when the driver
/// cannot go on, after it wrote why.
fn report_runs(
    context: *const Context,
    arguments: Arguments,
    locator: *Locator,
    cwd: []const u8,
    runs: *Runs,
    rewritten_path: []const u8,
    selected: []const manifest.Proof,
) !?usize {
    var passed: usize = 0;
    const scope: report_coverage.Scope = .{ .library = locator.library, .sapo = report_coverage.sapo_directory(arguments.modules) };
    var covered: std.ArrayList(report_coverage.Proof) = .empty;
    for (selected, 0..) |proof, index| {
        main_runs.start_runs(context, runs, arguments, rewritten_path, selected, index) catch |failure| {
            runs.cancel(index);
            if (failure != error.MemoryWaitTooLong) try context.errors.print("sapo: cannot lock the memory of a run: {s}\n", .{@errorName(failure)});
            return null;
        };
        const proved = runs.finish(index) catch |failure| {
            runs.cancel(index + 1);
            try context.errors.print("sapo: cannot run {s}: {s}\n", .{ arguments.cbmc_program, @errorName(failure) });
            return null;
        };
        const verdict = try report.write_proof(context.out, context.arena, locator, cwd, proof, proved.outcome, proved.seconds);
        if (proved.coverage) |lines| try report_coverage.keep_proof(context.arena, context.out, scope, cwd, proof.name, lines, &covered);
        runs.release(index);
        if (verdict.passes()) passed += 1;
        try context.out.flush();
    }
    if (arguments.coverage_path) |path| {
        if (!try report_coverage.write_lcov_file(context.arena, context.io, context.out, context.errors, path, covered.items)) return null;
    }
    return passed;
}

/// Whether each program that the selected proofs need starts. The driver writes how to install
/// each one that does not.
fn check_programs(context: *const Context, arguments: Arguments, rewritten_path: []const u8, selected: []const manifest.Proof) !bool {
    const options = try context.arena.alloc(cbmc.Options, selected.len);
    for (selected, options) |proof, *one| one.* = try cbmc_options(context.arena, arguments, context.features, rewritten_path, proof);
    var buffer: [main_programs.programs_max]main_programs.Program = undefined;
    return main_programs.check(context.arena, context.io, context.errors, arguments.environ_map, main_programs.needed(options, &buffer));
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
        .preprocessor = arguments.preprocessor,
        .environ_map = arguments.environ_map,
        .c_path = c_path,
        .zig_lib = arguments.zig_lib,
        .architecture = arguments.architecture,
        .entry = try std.mem.concat(arena, u8, &.{ "sapo_", proof.name }),
        .unwind = proof.unwind,
        .object_bits = cbmc.object_bits_of(proof.object_bits, arguments.object_bits, proof.contracts.len > 0 or proof.function_contract != null),
        .timeout_seconds = arguments.timeout_seconds,
        .memory_mib = proof.memory_mib orelse arguments.memory_mib orelse cbmc.memory_mib_default,
        .solver = proof.solver orelse arguments.solver,
        .kissat = arguments.kissat_program,
        .defines = proof.defines,
        .features = features,
        .contracts = proof.contracts,
        .function_contract = proof.function_contract,
        .goto_cc = try cbmc_contracts.suite_program(arena, arguments.cbmc_program, "goto-cc"),
        .goto_instrument = try cbmc_contracts.suite_program(arena, arguments.cbmc_program, "goto-instrument"),
        .coverage = arguments.coverage_path != null,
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
    _ = shapes;
    _ = refusals;
    _ = @import("refusals_graph.zig");
    _ = @import("refusals_compile.zig");
    _ = @import("c_text.zig");
    _ = @import("cbmc_json.zig");
    _ = @import("cbmc_contracts.zig");
    _ = @import("checks.zig");
    _ = @import("invariants.zig");
    _ = @import("invariants_json.zig");
    _ = @import("contract_check.zig");
    _ = @import("cbmc_trace.zig");
    _ = @import("lines.zig");
    _ = @import("literals.zig");
    _ = @import("locate.zig");
    _ = @import("loops.zig");
    _ = @import("main_runs.zig");
    _ = main_arguments;
    _ = main_programs;
    _ = @import("pointer_order.zig");
    _ = @import("purity.zig");
    _ = @import("memory.zig");
    _ = @import("memory_slots.zig");
    _ = @import("cbmc_process.zig");
    _ = @import("replay.zig");
    _ = @import("report_verdict.zig");
    _ = @import("report_place.zig");
    _ = @import("report_inputs.zig");
    _ = @import("coverage.zig");
    _ = report_coverage;
}

const testing = std.testing;

test "cbmc_options takes the solver of the proof first, then the solver of the arguments" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib", .solver = .kissat, .kissat_program = "/opt/kissat", .architecture = .aarch64 };
    const chosen = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_a", .unwind = 4, .should_fail = false, .solver = .cadical });
    try testing.expectEqual(.cadical, chosen.solver);
    try testing.expectEqual(.aarch64, chosen.architecture);
    try testing.expectEqualStrings("sapo_proof_a", chosen.entry);
    try testing.expectEqual(4, chosen.unwind.?);
    const left = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_b", .unwind = null, .should_fail = false });
    try testing.expectEqual(.kissat, left.solver);
    try testing.expectEqualStrings("/opt/kissat", left.kissat);
}

test "run stops before the first proof when a program that the proofs need does not start" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const c_text =
        \\#define root_sapo_manifest__1 sapo_manifest
        \\#define root_sapo_architecture__2 sapo_architecture
        \\struct arr_9_u8_1 const root_sapo_manifest__1 = {"proof_a unwind=null should_fail=false solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\n"};
        \\struct arr_6_u8_1 const root_sapo_architecture__2 = {"x86_64"};
        \\
    ;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = c_text });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var out_buffer: [256]u8 = undefined;
    var errors_buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const status = try run(&context, &.{
        "verify",
        try std.mem.concat(arena, u8, &.{ "--c=", root, "/proofs.c" }),
        "--zig-lib=/lib",
        try std.mem.concat(arena, u8, &.{ "--memory-slots=", root, "/slots" }),
        "--cbmc=/no/such/cbmc",
    });
    try testing.expectEqual(exit_unusable, status);
    // The line about CBMC comes first. The driver's gcc finds no zig on a PATH that holds its own
    // directory alone, so a line about it follows.
    const lines = errors.buffered();
    const cbmc_line = "sapo: cannot run /no/such/cbmc (FileNotFound). " ++ main_programs.cbmc_hint ++ "\n";
    try testing.expectStringStartsWith(lines, cbmc_line);
    const preprocessor_line = try std.mem.concat(arena, u8, &.{ "sapo: ", root, "/zig-cc/gcc --version failed. ", main_programs.preprocessor_hint, "\n" });
    try testing.expectEqualStrings(preprocessor_line, lines[cbmc_line.len..]);
    try testing.expectEqual(0, out.buffered().len);
}

test "read_architecture reads the architecture of the C, and refuses one that sapo does not prove" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var out_buffer: [64]u8 = undefined;
    var errors_buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: Context = .{ .arena = arena_state.allocator(), .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const arguments: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib" };
    const aarch64 = "#define a__1 sapo_architecture\nstruct arr_7_u8_1 const a__1 = {\"aarch64\"};\n";
    try testing.expectEqual(.aarch64, (try read_architecture(&context, arguments, aarch64)).?);
    const riscv64 = "#define a__1 sapo_architecture\nstruct arr_7_u8_1 const a__1 = {\"riscv64\"};\n";
    try testing.expectEqual(null, try read_architecture(&context, arguments, riscv64));
    try testing.expectEqualStrings("sapo: the proofs are built for riscv64; sapo proves C built for x86_64 or aarch64\n", errors.buffered());
    try testing.expectEqual(null, try read_architecture(&context, arguments, "int x;\n"));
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
