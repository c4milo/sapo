//! The arguments of the Sapo driver: the usage text, and the parse of the command line. It is a
//! piece of `main.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_contracts = @import("cbmc_contracts.zig");
const cache = @import("cache.zig");
const manifest = @import("manifest.zig");
const parents = @import("parents.zig");
const preprocess = @import("preprocess.zig");
const CpuFeatures = @import("stdx").platform.CpuFeatures;

pub const usage =
    \\usage: sapo verify --c=<file.c> --ir=<file.ll> --zig-lib=<dir> [option]...
    \\
    \\Proves each proof of a proof build: the C that the Zig C backend wrote from sapo's proof
    \\root. A build makes it with add_proofs from sapo's build.zig.
    \\
    \\options:
    \\  --c=<file.c>        the C of the proof build
    \\  --ir=<file.ll>      the LLVM IR of the proof build, which holds the safety checks that
    \\                      Zig's C backend leaves out
    \\  --zig-lib=<dir>     Zig's lib directory, which holds zig.h and std
    \\  --memory-slots=<dir>
    \\                      the slots of memory that every run of Sapo shares; add_proofs
    \\                      gives a directory in Zig's global cache
    \\  --module=<file>     the root file of a module the proofs use; give one for each module
    \\  --proof=<name>      prove only this proof; give it again for each other proof
    \\  --name=<part>       prove only the proofs whose names hold this part, of the proofs that
    \\                      --proof= names; give it again for each other part. A file whose
    \\                      proofs hold no part runs no CBMC
    \\  --cbmc=<program>    the CBMC program (default: cbmc)
    \\  --kissat=<program>  the Kissat program, which CBMC runs for a proof whose solver is
    \\                      kissat (default: kissat)
    \\  --z3=<program>      the Z3 program, which CBMC runs for a proof whose solver is z3
    \\                      (default: z3)
    \\  --zig=<program>     the Zig program, whose zig cc reads the C for CBMC (default: zig);
    \\                      add_proofs gives the zig that runs the build
    \\  --work=<dir>        where the rewritten C goes (default: beside the C)
    \\  --object-bits=<n>   the bits of a pointer that CBMC gives to the object number, for each
    \\                      proof that sets none (16, or 10, 12 and then 16 for a proof with
    \\                      loop invariants or a contract)
    \\  --undefined-reads   check reads of undefined memory in each proof that sets no
    \\                      .undefined_reads and has no loop invariants and no contract
    \\  --timeout=<s>       stop CBMC after this many seconds on one proof; 0 for no limit (600)
    \\  --memory=<MiB>      stop CBMC when it holds more memory than this on one proof, for each
    \\                      proof whose options set no .memory_mib (4096)
    \\  --memory-total=<MiB>
    \\                      the memory that the runs of CBMC may hold at once (half of the
    \\                      machine's memory)
    \\  --solver=<name>     the solver of a proof that chooses none: minisat, cadical, kissat or z3
    \\                      (minisat)
    \\  --jobs=<n>          the proofs CBMC proves at once (the number of CPUs)
    \\  --coverage=<file>   also give the lines that each proof reaches, and write them to this
    \\                      LCOV file: a second run of CBMC for each proof
    \\  --sarif=<file>      also write each proof and check that fails the run to this SARIF file,
    \\                      which GitHub shows as alerts
    \\  --project=<dir>     the directory of the build, whose files a result of the SARIF file can
    \\                      point to (default: the working directory)
    \\  --cache=<dir>       keep the result of each run of CBMC in this directory, and give a
    \\                      proof the result that it holds; add_proofs gives a directory in the
    \\                      project's Zig cache
    \\  --stop-with-build   stop, with each run of CBMC, when the zig build that started the driver
    \\                      ends; add_proofs gives it
    \\
    \\exit status: 0 when each proof gives the result it expects, 1 when one does not, 2 when
    \\the driver cannot run.
    \\
;

pub const Arguments = struct {
    c_path: []const u8 = "",
    /// The LLVM IR of the same proofs, which holds the checks that the C leaves out (decision 63).
    ir_path: []const u8 = "",
    zig_lib: []const u8 = "",
    /// The directory of the slots of memory that every driver shares (decision 20).
    memory_slots: []const u8 = "",
    /// The root file of each module of the proofs. The build gives the proof file first, whose stem
    /// a part of a name matches (decision 54).
    modules: []const []const u8 = &.{},
    proofs: []const []const u8 = &.{},
    /// The parts of a name that narrow the proofs: the arguments after `--` of `zig build`
    /// (decision 37).
    names: []const []const u8 = &.{},
    cbmc_program: []const u8 = "cbmc",
    /// The Kissat program, which CBMC runs as its external solver (decision 13).
    kissat_program: []const u8 = "kissat",
    /// The Z3 program, which CBMC runs as its external SMT solver (decision 60).
    z3_program: []const u8 = "z3",
    /// The Zig program, whose `zig cc` is the preprocessor of each step (decision 25).
    zig_program: []const u8 = "zig",
    work: ?[]const u8 = null,
    /// The LCOV file of the lines that the proofs reach, or null for no coverage (decision 30).
    coverage_path: ?[]const u8 = null,
    /// The SARIF file of what fails the run, or null for none (decision 61).
    sarif_path: ?[]const u8 = null,
    /// The directory of the build, whose files a SARIF result can point to.
    project: []const u8 = ".",
    /// The directory of the cache of results, or null to keep none (decision 36).
    cache_directory: ?[]const u8 = null,
    /// Null when the arguments give none: each proof then takes the default of its kind.
    object_bits: ?u32 = null,
    /// Whether each proof that sets no `.undefined_reads` checks reads of undefined memory
    /// (decision 58).
    undefined_reads: bool = false,
    /// Whether the driver stops when the `zig build` that started it ends (decision 75).
    stop_with_build: bool = false,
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
    /// The architecture of the C. No option sets it: the driver reads it from the C (decision 7).
    architecture: cbmc.Architecture = .x86_64,
    /// The driver's `gcc` and the environment of each step. No option sets them: the driver
    /// writes the program for the architecture of the C (decision 25).
    preprocessor: []const u8 = preprocess.program_name,
    environ_map: ?*const std.process.Environ.Map = null,
    /// The cache of results. No option sets it: the driver opens `cache_directory` once it knows
    /// the programs of the runs (decision 36).
    cache: ?*const cache.Cache = null,
    /// The CBMC names of the loops of Sapo's fills, with their bound. No option sets them: the
    /// driver reads them from the C (decision 53).
    fill_loops: []const []const u8 = &.{},
};

pub const ArgumentError = error{
    ExpectedVerify,
    UnknownArgument,
    MissingC,
    MissingIr,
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
    var names: std.ArrayList([]const u8) = .empty;
    for (given[1..]) |argument| {
        if (value_of(argument, "--module=")) |value| {
            try modules.append(arena, value);
        } else if (value_of(argument, "--proof=")) |value| {
            try proofs.append(arena, value);
        } else if (value_of(argument, "--name=")) |value| {
            try names.append(arena, value);
        } else try parse_path(&arguments, argument);
    }
    if (arguments.c_path.len == 0) return error.MissingC;
    if (arguments.ir_path.len == 0) return error.MissingIr;
    if (arguments.zig_lib.len == 0) return error.MissingZigLib;
    if (arguments.memory_slots.len == 0) return error.MissingMemorySlots;
    arguments.modules = modules.items;
    arguments.proofs = proofs.items;
    arguments.names = names.items;
    return arguments;
}

/// Reads an argument that names a file or a directory, or passes it to `parse_setting`.
fn parse_path(arguments: *Arguments, argument: []const u8) ArgumentError!void {
    if (value_of(argument, "--c=")) |value| {
        arguments.c_path = value;
    } else if (value_of(argument, "--ir=")) |value| {
        arguments.ir_path = value;
    } else if (value_of(argument, "--zig-lib=")) |value| {
        arguments.zig_lib = value;
    } else if (value_of(argument, "--memory-slots=")) |value| {
        arguments.memory_slots = value;
    } else if (value_of(argument, "--cbmc=")) |value| {
        arguments.cbmc_program = value;
    } else if (value_of(argument, "--kissat=")) |value| {
        arguments.kissat_program = value;
    } else if (value_of(argument, "--z3=")) |value| {
        arguments.z3_program = value;
    } else if (value_of(argument, "--zig=")) |value| {
        arguments.zig_program = value;
    } else if (value_of(argument, "--work=")) |value| {
        arguments.work = value;
    } else if (value_of(argument, "--coverage=")) |value| {
        arguments.coverage_path = value;
    } else if (value_of(argument, "--sarif=")) |value| {
        arguments.sarif_path = value;
    } else if (value_of(argument, "--project=")) |value| {
        arguments.project = value;
    } else if (value_of(argument, "--cache=")) |value| {
        arguments.cache_directory = value;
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
    } else if (std.mem.eql(u8, argument, "--undefined-reads")) {
        arguments.undefined_reads = true;
    } else if (std.mem.eql(u8, argument, parents.argument)) {
        arguments.stop_with_build = true;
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

/// The message of an argument error, or null for an error that is not the arguments'.
pub fn reason_of(failure: ArgumentError) ?[]const u8 {
    return switch (failure) {
        error.OutOfMemory => null,
        error.ExpectedVerify => "the first argument must be the command verify",
        error.UnknownArgument => "an argument is not an option Sapo knows",
        error.MissingC => "--c=<file.c> is missing",
        error.MissingIr => "--ir=<file.ll> is missing",
        error.MissingZigLib => "--zig-lib=<dir> is missing",
        error.MissingMemorySlots => "--memory-slots=<dir> is missing",
        error.InvalidNumber => "--object-bits and --timeout take a number, and --jobs a number above 0",
        error.UnknownSolver => "--solver takes minisat, cadical, kissat or z3",
    };
}

/// Whether `solver` proves one of `proofs`.
pub fn any_solver(arguments: Arguments, proofs: []const manifest.Proof, solver: cbmc.Solver) bool {
    for (proofs) |proof| {
        if ((proof.solver orelse arguments.solver) == solver) return true;
    }
    return false;
}

/// The options of the run of `proof`: its own, else the arguments', else the defaults.
pub fn cbmc_options(
    arena: Allocator,
    arguments: Arguments,
    features: CpuFeatures,
    c_path: []const u8,
    proof: manifest.Proof,
) Allocator.Error!cbmc.Options {
    const has_contracts = proof.contracts.len > 0 or proof.function_contract != null;
    return .{
        .program = arguments.cbmc_program,
        .preprocessor = arguments.preprocessor,
        .environ_map = arguments.environ_map,
        .c_path = c_path,
        .zig_lib = arguments.zig_lib,
        .architecture = arguments.architecture,
        .entry = try std.mem.concat(arena, u8, &.{ "sapo_", proof.name }),
        .unwind = proof.unwind,
        .object_bits = cbmc.object_bits_of(proof.object_bits, arguments.object_bits, has_contracts),
        .object_bits_retry = cbmc.retries_object_bits(proof.object_bits, arguments.object_bits, has_contracts),
        .timeout_seconds = arguments.timeout_seconds,
        .memory_mib = proof.memory_mib orelse arguments.memory_mib orelse cbmc.memory_mib_default,
        .solver = proof.solver orelse arguments.solver,
        .kissat = arguments.kissat_program,
        .z3 = arguments.z3_program,
        .defines = proof.defines,
        .features = features,
        .contracts = proof.contracts,
        .function_contract = proof.function_contract,
        .goto_cc = try cbmc_contracts.suite_program(arena, arguments.cbmc_program, "goto-cc"),
        .goto_instrument = try cbmc_contracts.suite_program(arena, arguments.cbmc_program, "goto-instrument"),
        .coverage = arguments.coverage_path != null,
        .cache = arguments.cache,
        .fill_loops = arguments.fill_loops,
        .paths = proof.paths,
        .lanes_written_out = proof.lanes_written_out,
    };
}

// Tests.

const testing = std.testing;
const contract_check = @import("contract_check.zig");

test "parse_arguments reads the solver, the jobs and the memory, and refuses 0 for each count" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--solver=cadical", "--jobs=3", "--memory=512", "--memory-total=2048" });
    try testing.expectEqual(.cadical, arguments.solver);
    try testing.expectEqual(3, arguments.jobs.?);
    try testing.expectEqual(512, arguments.memory_mib.?);
    try testing.expectEqual(2048, arguments.memory_total_mib.?);
    for ([_][]const u8{ "--jobs=0", "--memory=0", "--memory-total=0" }) |zero| {
        try testing.expectError(error.InvalidNumber, parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", zero }));
    }
    try testing.expectError(error.UnknownSolver, parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--solver=bitwuzla" }));
}

test "parse_arguments refuses arguments without the C, the LLVM IR, Zig's lib or the memory slots" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const given = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--kissat=/opt/kissat", "--z3=/opt/z3", "--solver=z3", "--zig=/opt/zig" });
    try testing.expectEqualStrings("p.ll", given.ir_path);
    try testing.expectEqualStrings("/slots", given.memory_slots);
    try testing.expectEqualStrings("/opt/kissat", given.kissat_program);
    try testing.expectEqualStrings("/opt/z3", given.z3_program);
    try testing.expectEqual(.z3, given.solver);
    try testing.expectEqualStrings("/opt/zig", given.zig_program);
    const plain = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots" });
    try testing.expectEqualStrings("kissat", plain.kissat_program);
    try testing.expectEqualStrings("z3", plain.z3_program);
    try testing.expectEqualStrings("zig", plain.zig_program);
    try testing.expectEqual(null, plain.coverage_path);
    const alerted = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--sarif=out/p.sarif", "--project=/w" });
    try testing.expectEqualStrings("out/p.sarif", alerted.sarif_path.?);
    try testing.expectEqualStrings("/w", alerted.project);
    const covered = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--coverage=out/p.lcov" });
    try testing.expectEqualStrings("out/p.lcov", covered.coverage_path.?);
    try testing.expectEqual(null, plain.cache_directory);
    try testing.expectEqual(0, plain.names.len);
    const named = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--name=parse", "--name=" });
    try testing.expectEqual(2, named.names.len);
    try testing.expectEqualStrings("parse", named.names[0]);
    try testing.expectEqualStrings("", named.names[1]);
    const cached = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--cache=.zig-cache/sapo/results" });
    try testing.expectEqualStrings(".zig-cache/sapo/results", cached.cache_directory.?);
    try testing.expect(!plain.stop_with_build);
    const watched = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots", "--stop-with-build" });
    try testing.expect(watched.stop_with_build);
    try testing.expectError(error.ExpectedVerify, parse_arguments(arena, &.{ "--c=p.c", "--ir=p.ll", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingC, parse_arguments(arena, &.{ "verify", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingIr, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingZigLib, parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingMemorySlots, parse_arguments(arena, &.{ "verify", "--c=p.c", "--ir=p.ll", "--zig-lib=/lib" }));
}

test "cbmc_options takes the solver of the proof first, then the solver of the arguments" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib", .solver = .kissat, .kissat_program = "/opt/kissat", .z3_program = "/opt/z3", .architecture = .aarch64 };
    const chosen = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_a", .unwind = 4, .should_fail = false, .solver = .cadical });
    try testing.expectEqual(.cadical, chosen.solver);
    try testing.expectEqual(.aarch64, chosen.architecture);
    try testing.expectEqualStrings("sapo_proof_a", chosen.entry);
    try testing.expectEqual(4, chosen.unwind.?);
    const left = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_b", .unwind = null, .should_fail = false });
    try testing.expectEqual(.kissat, left.solver);
    try testing.expectEqualStrings("/opt/kissat", left.kissat);
    try testing.expectEqualStrings("/opt/z3", left.z3);
    const proofs = [_]manifest.Proof{
        .{ .name = "proof_a", .unwind = null, .should_fail = false, .solver = .z3 },
        .{ .name = "proof_b", .unwind = null, .should_fail = false },
    };
    try testing.expect(any_solver(arguments, &proofs, .z3));
    try testing.expect(any_solver(arguments, &proofs, .kissat));
    try testing.expect(!any_solver(arguments, &proofs, .minisat));
    try testing.expect(!any_solver(arguments, proofs[1..], .z3));
    try testing.expectEqual(null, left.cache);
    const results: cache.Cache = .{ .directory = "/c", .identity = @splat(0), .kissat_program = "kissat", .features = .{} };
    var with_cache = arguments;
    with_cache.cache = &results;
    try testing.expectEqual(&results, (try cbmc_options(arena, with_cache, .{}, "p.sapo.c", .{ .name = "proof_c", .unwind = null, .should_fail = false })).cache.?);
}

test "cbmc_options takes .paths and the written out lanes from the proof that has them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib" };
    try testing.expect((try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_a", .unwind = null, .should_fail = false, .paths = true })).paths);
    try testing.expect((try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_a", .unwind = null, .should_fail = false, .lanes_written_out = true })).lanes_written_out);
    const plain = try cbmc_options(arena, arguments, .{}, "p.sapo.c", .{ .name = "proof_b", .unwind = null, .should_fail = false });
    try testing.expect(!plain.paths and !plain.lanes_written_out);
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

test "cbmc_options gives a proof that checks a contract the object bits of a proof with contracts, and its retry" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const given: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib" };
    const contract: contract_check.FunctionContract = .{ .function = "f", .contract = "c", .declaration = "", .places_len = 1 };
    const checked: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .function_contract = contract };
    const options = try cbmc_options(arena, given, .{}, "p.sapo.c", checked);
    try testing.expectEqual(cbmc.object_bits_contracts_default, options.object_bits);
    try testing.expect(options.object_bits_retry);
    const plain: manifest.Proof = .{ .name = "proof_b", .unwind = null, .should_fail = false };
    try testing.expectEqual(cbmc.object_bits_default, (try cbmc_options(arena, given, .{}, "p.sapo.c", plain)).object_bits);
    try testing.expect(!(try cbmc_options(arena, given, .{}, "p.sapo.c", plain)).object_bits_retry);
    // Bits that a proof or the driver sets are the bits of each run.
    const set: Arguments = .{ .c_path = "p.c", .zig_lib = "/lib", .object_bits = 12 };
    try testing.expect(!(try cbmc_options(arena, set, .{}, "p.sapo.c", checked)).object_bits_retry);
}
