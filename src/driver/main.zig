//! The Sapo driver: reads the C of a proof build, rewrites it for CBMC, runs CBMC once for each
//! proof, and reports. `add_proofs` in build.zig runs it; a person can run it by hand too.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const bit_casts = @import("bit_casts.zig");
const lanes = @import("lanes.zig");
const cbmc = @import("cbmc.zig");
const cbmc_contracts = @import("cbmc_contracts.zig");
const manifest = @import("manifest.zig");
const own_exports = @import("own_exports.zig");
const report = @import("report.zig");
const rewrite = @import("rewrite.zig");
const stubs = @import("stubs.zig");
const Locator = @import("locate.zig").Locator;
const locate_cut = @import("locate_cut.zig");
const main_runs = @import("main_runs.zig");
const main_report = @import("main_report.zig");
const main_rewrite = @import("main_rewrite.zig");
const fills = @import("fills.zig");
const main_arguments = @import("main_arguments.zig");
const main_programs = @import("main_programs.zig");
const memory_slots = @import("memory_slots.zig");
const preprocess = @import("preprocess.zig");
const shapes = @import("shapes.zig");
const refusals = @import("refusals.zig");
const cache = @import("cache.zig");
const names = @import("names.zig");
const open = @import("open.zig");
const zig_lib = @import("zig_lib.zig");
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
pub const cbmc_options = main_arguments.cbmc_options;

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
    if (given.len > 0 and std.mem.eql(u8, given[0], "names")) return names.run(context.arena, context.io, context.errors, given[1..]);
    if (given.len > 0 and std.mem.eql(u8, given[0], "open")) return open.run(context.arena, context.io, context.errors, given[1..]);
    if (given.len > 0 and std.mem.eql(u8, given[0], "zig-lib")) return zig_lib.run(context.arena, context.io, context.errors, given[1..]);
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
    if (!try names_select(context, given, proofs)) return exit_success;
    var arguments = given;
    arguments.architecture = try read_architecture(context, given, c_text) orelse return exit_unusable;
    const found = try main_rewrite.read_ir(context, arguments) orelse return exit_unusable;
    var locator = try locator_of(context, arguments);
    // The locator keeps what it finds, so it takes the full names before the first look.
    locator.full_names = try locate_cut.full_names(context.arena, found.functions);
    // Each fill of Sapo's takes a bound of its own (decision 53).
    arguments.fill_loops = try fills.unwindset(context.arena, &locator, c_text);
    const rewritten_path = try main_rewrite.write_rewritten(context, arguments, &locator, c_text, found, proofs) orelse
        return exit_unusable;
    arguments.preprocessor = try preprocess.write_program(context.arena, context.io, work_of(arguments), arguments.zig_program, arguments.architecture);
    arguments.environ_map = try steps_environ(context, arguments.preprocessor);
    return run_proofs(context, arguments, &locator, rewritten_path, proofs);
}

/// The directory of the driver's files: `--work`, else the directory of the C.
pub fn work_of(arguments: Arguments) []const u8 {
    return arguments.work orelse (std.fs.path.dirname(arguments.c_path) orelse ".");
}

/// The environment of each step: the driver's, with the directory of `preprocessor` first on PATH.
fn steps_environ(context: *const Context, preprocessor: []const u8) Allocator.Error!*const std.process.Environ.Map {
    var empty: std.process.Environ.Map = .init(context.arena);
    const environ = try context.arena.create(std.process.Environ.Map);
    environ.* = try preprocess.environ_of(context.arena, context.environ_map orelse &empty, preprocessor);
    return environ;
}

/// The C of the proof build, with each exported `memset` under its own name (decision 68) and each
/// `@bitCast` of a vector as Zig defines it (decision 70), or null when the driver cannot read it.
fn read_c(context: *const Context, arguments: Arguments) !?[]const u8 {
    const c_text = Io.Dir.cwd().readFileAlloc(context.io, arguments.c_path, context.arena, .limited(c_len_max)) catch |failure| {
        try context.errors.print("sapo: cannot read {s}: {s}\n", .{ arguments.c_path, @errorName(failure) });
        return null;
    };
    return try bit_casts.written(context.arena, try own_exports.renamed(context.arena, c_text));
}

/// The proofs of the manifest in `c_text`, or null when it holds none, or none that the arguments
/// name.
fn read_proofs(context: *const Context, arguments: Arguments, c_text: []const u8) !?[]manifest.Proof {
    const proofs = manifest.parse(context.arena, c_text) catch |failure| {
        try context.errors.print("sapo: {s} holds no proof manifest ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
        return null;
    };
    if (proofs.len == 0) {
        try context.errors.print("sapo: the proof file declares no proof: a public fn () void whose name starts with proof_, or a set of sapo.automatic that proves a function, in the file or in its pub const proofs\n", .{});
        return null;
    }
    for (arguments.proofs) |wanted| {
        if (has_proof(proofs, wanted)) continue;
        try context.errors.print("sapo: no proof is named {s}\n", .{wanted});
        return null;
    }
    return proofs;
}

/// Whether the arguments select a proof of `proofs`. When the names of the command line match none,
/// the driver writes so, and runs no CBMC (decision 37).
fn names_select(context: *const Context, arguments: Arguments, proofs: []const manifest.Proof) !bool {
    for (proofs) |proof| {
        if (names.selects(proof_stem(arguments), proof.name, arguments.proofs, arguments.names)) return true;
    }
    const cwd = try std.process.currentPathAlloc(context.io, context.arena);
    const file = report.shortened(cwd, if (arguments.modules.len > 0) arguments.modules[0] else arguments.c_path);
    const parts = try std.mem.join(context.arena, " or ", arguments.names);
    try context.out.print("sapo: no proof of {s} matches {s}\n", .{ file, parts });
    return false;
}

/// Writes each function of an automatic set that takes no proof, with the reason, when the
/// arguments name no proof and no part of a name. Returns false when the C holds a list that Sapo's root did not write.
fn write_skipped(context: *const Context, arguments: Arguments, c_text: []const u8) !bool {
    const skipped = manifest.skipped(context.arena, c_text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try context.errors.print("sapo: {s} holds no list of skipped functions ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
            return false;
        },
    };
    if (arguments.proofs.len > 0 or arguments.names.len > 0) return true;
    for (skipped) |one| try context.out.print("sapo: {s}: skipped, since {s}\n", .{ one.name, one.reason });
    return true;
}

/// The architecture that the C was built for, or null when the C names none that Sapo proves.
fn read_architecture(context: *const Context, arguments: Arguments, c_text: []const u8) !?cbmc.Architecture {
    const name = manifest.architecture(context.arena, c_text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try context.errors.print("sapo: {s} names no architecture ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
            return null;
        },
    };
    return std.meta.stringToEnum(cbmc.Architecture, name) orelse {
        try context.errors.print("sapo: the proofs are built for {s}; Sapo proves C built for x86_64 or aarch64\n", .{name});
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
    const selected = try select(arena, proofs, arguments);
    if (!try check_programs(context, arguments, rewritten_path, selected)) return exit_unusable;
    var limits = try main_runs.memory_limits(context, arguments, selected) orelse return exit_unusable;
    limits.arguments.cache = try open_cache(context, arguments, selected);
    var slots = memory_slots.Slots.open(context.io, arguments.memory_slots, limits.total_mib) catch |failure| {
        try context.errors.print("sapo: cannot open the memory slots at {s}: {s}\n", .{ arguments.memory_slots, @errorName(failure) });
        return exit_unusable;
    };
    defer slots.close(context.io);
    var runs: Runs = try .init(arena, context.io, selected.len, jobs_of(arguments), &slots);
    const passed = try main_report.report_runs(context, limits.arguments, locator, cwd, &runs, rewritten_path, selected) orelse
        return exit_unusable;
    try context.out.print("sapo: {d} of {d} proofs gave the result they expect\n", .{ passed, selected.len });
    return if (passed == selected.len) exit_success else exit_failed;
}

/// The cache of results that `--cache` names, or null when it names none. When the driver cannot
/// read a program of the key, it writes why and runs each proof without the cache (decision 36).
fn open_cache(context: *const Context, arguments: Arguments, selected: []const manifest.Proof) !?*const cache.Cache {
    const directory = arguments.cache_directory orelse return null;
    const z3 = if (main_arguments.any_solver(arguments, selected, .z3)) arguments.z3_program else null;
    const programs: cache.Programs = .{ .cbmc = arguments.cbmc_program, .kissat = arguments.kissat_program, .z3 = z3, .zig = arguments.zig_program };
    var reason: []const u8 = "";
    const opened = try cache.open(context.arena, context.io, directory, programs, arguments.environ_map, context.features, &reason) orelse {
        try context.errors.print("sapo: runs each proof without the cache: {s}\n", .{reason});
        return null;
    };
    const kept = try context.arena.create(cache.Cache);
    kept.* = opened;
    return kept;
}

/// Whether each program that the selected proofs need starts. The driver writes how to install
/// each one that does not.
fn check_programs(context: *const Context, arguments: Arguments, rewritten_path: []const u8, selected: []const manifest.Proof) !bool {
    const options = try context.arena.alloc(cbmc.Options, selected.len);
    for (selected, options) |proof, *one| one.* = try cbmc_options(context.arena, arguments, context.features, rewritten_path, proof);
    var buffer: [main_programs.programs_max]main_programs.Program = undefined;
    return main_programs.check(context.arena, context.io, context.errors, arguments.environ_map, main_programs.needed(options, &buffer));
}

/// The proofs to run, in the order of the manifest: those that `.proofs` and the names of the
/// command line select.
fn select(arena: Allocator, proofs: []const manifest.Proof, arguments: Arguments) Allocator.Error![]const manifest.Proof {
    var selected: std.ArrayList(manifest.Proof) = .empty;
    for (proofs) |proof| {
        if (names.selects(proof_stem(arguments), proof.name, arguments.proofs, arguments.names)) try selected.append(arena, proof);
    }
    return selected.items;
}

/// The stem of the proof file, which the first `--module=` names, or none when the driver runs by
/// hand with no module. A part of a name matches the stem, a dot and a proof's name (decision 54).
pub fn proof_stem(arguments: Arguments) []const u8 {
    return if (arguments.modules.len > 0) names.stem_of(arguments.modules[0]) else "";
}

fn jobs_of(arguments: Arguments) u32 {
    if (arguments.jobs) |jobs| return jobs;
    const count = std.Thread.getCpuCount() catch 1;
    return @intCast(@min(count, std.math.maxInt(u32)));
}

fn has_proof(proofs: []const manifest.Proof, name: []const u8) bool {
    for (proofs) |proof| {
        if (std.mem.eql(u8, proof.name, name)) return true;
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
    _ = cache;
    _ = names;
    _ = open;
    _ = @import("open_text.zig");
    _ = @import("stubs_extern.zig");
    _ = fills;
    _ = @import("cache_record.zig");
    _ = @import("refusals_graph.zig");
    _ = @import("refusals_compile.zig");
    _ = @import("c_text.zig");
    _ = @import("cbmc_json.zig");
    _ = @import("cbmc_contracts.zig");
    _ = @import("cbmc_limits.zig");
    _ = @import("checks.zig");
    _ = @import("invariants.zig");
    _ = @import("invariants_assigns.zig");
    _ = @import("invariants_decreases.zig");
    _ = @import("legal.zig");
    _ = @import("by_path.zig");
    _ = @import("reached.zig");
    _ = @import("invariants_json.zig");
    _ = @import("contract_check.zig");
    _ = @import("contract_path.zig");
    _ = @import("cbmc_trace.zig");
    _ = @import("lines.zig");
    _ = @import("literals.zig");
    _ = @import("locate.zig");
    _ = @import("locate_links_test.zig");
    _ = locate_cut;
    _ = @import("loops.zig");
    _ = @import("loops_counter.zig");
    _ = @import("main_runs.zig");
    _ = @import("main_prove.zig");
    _ = main_arguments;
    _ = main_programs;
    _ = own_exports;
    _ = bit_casts;
    _ = lanes;
    _ = @import("pointer_move.zig");
    _ = @import("pointer_order.zig");
    _ = @import("copies.zig");
    _ = @import("report_check.zig");
    _ = @import("rewrite_floats.zig");
    _ = @import("rewrite_pointers_test.zig");
    _ = @import("rewrite_memset.zig");
    _ = @import("rewrite_prelude.zig");
    _ = @import("rewrite_contract.zig");
    _ = @import("purity.zig");
    _ = @import("memory.zig");
    _ = @import("memory_slots.zig");
    _ = @import("cbmc_process.zig");
    _ = @import("replay.zig");
    _ = @import("report_verdict.zig");
    _ = @import("report_place.zig");
    _ = @import("report_inputs.zig");
    _ = @import("coverage.zig");
    _ = @import("undefined_types.zig");
    _ = @import("undefined_literal.zig");
    _ = @import("undefined_place.zig");
    _ = @import("undefined_conditional.zig");
    _ = @import("undefined.zig");
    _ = @import("undefined_fill.zig");
    _ = @import("undefined_statement.zig");
    _ = @import("rewrite_writer.zig");
    _ = @import("c_text_marks.zig");
    _ = @import("report_coverage.zig");
    _ = @import("report_calls.zig");
    _ = @import("report_check.zig");
    _ = @import("report_sarif.zig");
    _ = @import("report_sarif_place.zig");
    _ = @import("llvm_ir.zig");
    _ = @import("llvm_ir_types.zig");
    _ = @import("marks.zig");
    _ = @import("missing_checks.zig");
    _ = @import("missing_checks_condition.zig");
    _ = @import("missing_checks_names.zig");
    _ = @import("missing_checks_site.zig");
    _ = @import("missing_checks_statement.zig");
    _ = @import("sarif.zig");
    _ = @import("sarif_rules.zig");
    _ = @import("output_file.zig");
    _ = main_rewrite;
}

const testing = std.testing;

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
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.ll", .data = "define void @a() {\n}\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var out_buffer: [256]u8 = undefined;
    var errors_buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const status = try run(&context, &.{
        "verify",
        try std.mem.concat(arena, u8, &.{ "--c=", root, "/proofs.c" }),
        try std.mem.concat(arena, u8, &.{ "--ir=", root, "/proofs.ll" }),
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

test "run gives sapo names its arguments, and a verify whose names match no proof runs no CBMC" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const c_text =
        \\#define root_sapo_manifest__1 sapo_manifest
        \\struct arr_9_u8_1 const root_sapo_manifest__1 = {"proof_a unwind=null should_fail=false solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\n"};
        \\#define root_sapo_skipped__2 sapo_skipped
        \\struct arr_9_u8_2 const root_sapo_skipped__2 = {"automatic_a\tit is generic\n"};
        \\
    ;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = c_text });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var out_buffer: [256]u8 = undefined;
    var errors_buffer: [2048]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    try testing.expectEqual(exit_unusable, try run(&context, &.{ "names", "--name=parse" }));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: --c=<file.c> is missing\n\nusage: sapo names");
    errors.end = 0;
    // A CBMC that does not start would end the run with exit status 2.
    const status = try run(&context, &.{
        "verify",
        try std.mem.concat(arena, u8, &.{ "--c=", root, "/proofs.c" }),
        try std.mem.concat(arena, u8, &.{ "--ir=", root, "/proofs.ll" }),
        "--zig-lib=/lib",
        "--memory-slots=/no/such/slots",
        "--cbmc=/no/such/cbmc",
        "--module=/no/such/codec_proofs.zig",
        "--name=parse",
        "--name=_b",
    });
    try testing.expectEqual(exit_success, status);
    try testing.expectEqualStrings("sapo: no proof of /no/such/codec_proofs.zig matches parse or _b\n", out.buffered());
    try testing.expectEqual(0, errors.buffered().len);
}

test "read_architecture reads the architecture of the C, and refuses one that Sapo does not prove" {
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
    try testing.expectEqualStrings("sapo: the proofs are built for riscv64; Sapo proves C built for x86_64 or aarch64\n", errors.buffered());
    try testing.expectEqual(null, try read_architecture(&context, arguments, "int x;\n"));
}

test "select keeps the proofs that the arguments name, in the order of the manifest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const proofs: []const manifest.Proof = &.{
        .{ .name = "proof_a", .unwind = null, .should_fail = false },
        .{ .name = "proof_b", .unwind = null, .should_fail = false },
        .{ .name = "proof_c", .unwind = null, .should_fail = false },
    };
    const selected = try select(arena_state.allocator(), proofs, .{ .proofs = &.{ "proof_c", "proof_a" } });
    try testing.expectEqual(2, selected.len);
    try testing.expectEqualStrings("proof_a", selected[0].name);
    try testing.expectEqualStrings("proof_c", selected[1].name);
    try testing.expectEqual(3, (try select(arena_state.allocator(), proofs, .{})).len);
    const named = try select(arena_state.allocator(), proofs, .{ .proofs = &.{ "proof_c", "proof_a" }, .names = &.{"_c"} });
    try testing.expectEqual(1, named.len);
    try testing.expectEqualStrings("proof_c", named[0].name);
}
