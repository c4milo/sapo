//! The arguments of the sapo driver: the usage text, and the parse of the command line. It is a
//! piece of `main.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const preprocess = @import("preprocess.zig");

pub const usage =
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
    \\  --kissat=<program>  the Kissat program, which CBMC runs for a proof whose solver is
    \\                      kissat (default: kissat)
    \\  --zig=<program>     the Zig program, whose zig cc reads the C for CBMC (default: zig);
    \\                      add_proofs gives the zig that runs the build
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
    \\  --coverage=<file>   also give the lines that each proof reaches, and write them to this
    \\                      LCOV file: a second run of CBMC for each proof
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
    /// The Kissat program, which CBMC runs as its external solver (decision 13).
    kissat_program: []const u8 = "kissat",
    /// The Zig program, whose `zig cc` is the preprocessor of each step (decision 25).
    zig_program: []const u8 = "zig",
    work: ?[]const u8 = null,
    /// The LCOV file of the lines that the proofs reach, or null for no coverage (decision 30).
    coverage_path: ?[]const u8 = null,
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
    /// The architecture of the C. No option sets it: the driver reads it from the C (decision 7).
    architecture: cbmc.Architecture = .x86_64,
    /// The driver's `gcc` and the environment of each step. No option sets them: the driver
    /// writes the program for the architecture of the C (decision 25).
    preprocessor: []const u8 = preprocess.program_name,
    environ_map: ?*const std.process.Environ.Map = null,
};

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
    } else if (value_of(argument, "--kissat=")) |value| {
        arguments.kissat_program = value;
    } else if (value_of(argument, "--zig=")) |value| {
        arguments.zig_program = value;
    } else if (value_of(argument, "--work=")) |value| {
        arguments.work = value;
    } else if (value_of(argument, "--coverage=")) |value| {
        arguments.coverage_path = value;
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

/// The message of an argument error, or null for an error that is not the arguments'.
pub fn reason_of(failure: ArgumentError) ?[]const u8 {
    return switch (failure) {
        error.OutOfMemory => null,
        error.ExpectedVerify => "the first argument must be the command verify",
        error.UnknownArgument => "an argument is not an option sapo knows",
        error.MissingC => "--c=<file.c> is missing",
        error.MissingZigLib => "--zig-lib=<dir> is missing",
        error.MissingMemorySlots => "--memory-slots=<dir> is missing",
        error.InvalidNumber => "--object-bits and --timeout take a number, and --jobs a number above 0",
        error.UnknownSolver => "--solver takes minisat, cadical or kissat",
    };
}

// Tests.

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
    const given = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots", "--kissat=/opt/kissat", "--zig=/opt/zig" });
    try testing.expectEqualStrings("/slots", given.memory_slots);
    try testing.expectEqualStrings("/opt/kissat", given.kissat_program);
    try testing.expectEqualStrings("/opt/zig", given.zig_program);
    const plain = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots" });
    try testing.expectEqualStrings("kissat", plain.kissat_program);
    try testing.expectEqualStrings("zig", plain.zig_program);
    try testing.expectEqual(null, plain.coverage_path);
    const covered = try parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots", "--coverage=out/p.lcov" });
    try testing.expectEqualStrings("out/p.lcov", covered.coverage_path.?);
    try testing.expectError(error.ExpectedVerify, parse_arguments(arena, &.{ "--c=p.c", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingC, parse_arguments(arena, &.{ "verify", "--zig-lib=/lib", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingZigLib, parse_arguments(arena, &.{ "verify", "--c=p.c", "--memory-slots=/slots" }));
    try testing.expectError(error.MissingMemorySlots, parse_arguments(arena, &.{ "verify", "--c=p.c", "--zig-lib=/lib" }));
}
