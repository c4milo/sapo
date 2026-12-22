//! Checks that each program the proofs need starts, before the first run of CBMC. It is a piece of
//! `main.zig`. For a program that does not start, the driver says how to install it, and does not
//! run the proofs.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_process = @import("cbmc_process.zig");
const memory = @import("memory.zig");

/// The seconds that `<program> --version` may take.
const version_timeout_seconds = 30;
/// The bytes of memory that `<program> --version` may hold.
const version_memory_bytes = 512 * memory.mib_bytes;
/// The bytes of output that `<program> --version` may write.
const version_output_len_max = 64 * 1024;

/// The most programs that the proofs of one run of the driver need: CBMC, the driver's gcc,
/// goto-cc, goto-instrument, Kissat and Z3.
pub const programs_max = 6;

/// A program that the proofs need, and how to install it.
pub const Program = struct {
    path: []const u8,
    hint: []const u8,
};

/// How to install CBMC on the host, and where sapo's build fetches it (decision 23).
pub const cbmc_hint = switch (builtin.os.tag) {
    .macos => "Install CBMC 6.11.0 with brew install cbmc, or name it with .cbmc of add_proofs. " ++ bundle_hint,
    else => "Install CBMC 6.11.0 from https://github.com/diffblue/cbmc/releases, or name it with .cbmc of add_proofs. " ++ bundle_hint,
};

/// The hosts whose bundle sapo's build fetches.
const bundle_hint = "With no cbmc on PATH, sapo's build fetches CBMC for x86-64 Linux, arm64 Linux and arm64 macOS.";

/// What to give the driver's gcc, which runs `zig cc -E` on the C of each proof (decision 25).
pub const preprocessor_hint = "sapo writes this gcc, which runs zig cc -E to read the C. Pass --zig=<program>: add_proofs gives the zig that runs the build.";

/// How to install goto-cc and goto-instrument, which a proof with loop invariants or a contract
/// runs.
pub const suite_hint = "CBMC installs it beside cbmc. A proof with loop invariants or a contract runs it.";

/// How to install Kissat, which a proof with `.solver = .kissat` runs.
pub const kissat_hint = "A proof chose .solver = .kissat. Build Kissat 4.0.4 from https://github.com/arminbiere/kissat, or name it with .kissat of add_proofs.";

/// How to install Z3, which a proof with `.solver = .z3` runs (decision 60).
pub const z3_hint = "A proof chose .solver = .z3. Install Z3 5.5.0 from https://github.com/Z3Prover/z3/releases, or name it with .z3 of add_proofs.";

/// The programs that runs with `options` need, each once, in `buffer`.
pub fn needed(options: []const cbmc.Options, buffer: *[programs_max]Program) []Program {
    std.debug.assert(options.len > 0);
    var count: usize = 0;
    buffer[count] = .{ .path = options[0].program, .hint = cbmc_hint };
    buffer[count + 1] = .{ .path = options[0].preprocessor, .hint = preprocessor_hint };
    count += 2;
    if (any_contracts(options)) {
        buffer[count] = .{ .path = options[0].goto_cc, .hint = suite_hint };
        buffer[count + 1] = .{ .path = options[0].goto_instrument, .hint = suite_hint };
        count += 2;
    }
    if (any_solver(options, .kissat)) {
        buffer[count] = .{ .path = options[0].kissat, .hint = kissat_hint };
        count += 1;
    }
    if (any_solver(options, .z3)) {
        buffer[count] = .{ .path = options[0].z3, .hint = z3_hint };
        count += 1;
    }
    return buffer[0..count];
}

fn any_contracts(options: []const cbmc.Options) bool {
    for (options) |one| {
        if (one.contracts.len > 0 or one.function_contract != null) return true;
    }
    return false;
}

fn any_solver(options: []const cbmc.Options, solver: cbmc.Solver) bool {
    for (options) |one| {
        if (one.solver == solver) return true;
    }
    return false;
}

/// Starts each program with `--version` in `environ_map`, the environment of the steps, and
/// writes to `errors` why each one that does not start or does not exit with status 0 failed, with
/// its hint. Returns whether each one succeeded. The driver's gcc starts and exits with status 127
/// when it finds no zig.
pub fn check(
    arena: Allocator,
    io: Io,
    errors: *Io.Writer,
    environ_map: ?*const std.process.Environ.Map,
    programs: []const Program,
) !bool {
    var each_succeeded = true;
    for (programs) |program| {
        const limits: cbmc_process.Limits = .{
            .timeout_seconds = version_timeout_seconds,
            .memory_bytes = version_memory_bytes,
            .output_len_max = version_output_len_max,
        };
        const result = cbmc_process.run(arena, io, &.{ program.path, "--version" }, environ_map, limits) catch |failure| switch (failure) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try errors.print("sapo: cannot run {s} ({s}). {s}\n", .{ program.path, @errorName(failure), program.hint });
                each_succeeded = false;
                continue;
            },
        };
        if (!result.succeeded) {
            try errors.print("sapo: {s} --version failed. {s}\n", .{ program.path, program.hint });
            each_succeeded = false;
        }
    }
    return each_succeeded;
}

// Tests.

const testing = std.testing;
const preprocess = @import("preprocess.zig");

fn options_of(solver: cbmc.Solver, with_contract: bool) cbmc.Options {
    return .{
        .program = "/b/cbmc",
        .preprocessor = "/w/zig-cc/gcc",
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .solver = solver,
        .kissat = "/b/kissat",
        .z3 = "/b/z3",
        .goto_cc = "/b/goto-cc",
        .goto_instrument = "/b/goto-instrument",
        .function_contract = if (with_contract) .{ .function = "f", .contract = "c", .declaration = "", .places_len = 1 } else null,
        .features = .{},
    };
}

test "needed names CBMC, then goto-cc and goto-instrument for a contract, then Kissat and Z3" {
    var buffer: [programs_max]Program = undefined;
    const plain = needed(&.{options_of(.minisat, false)}, &buffer);
    try testing.expectEqual(2, plain.len);
    try testing.expectEqualStrings("/b/cbmc", plain[0].path);
    try testing.expectEqualStrings(cbmc_hint, plain[0].hint);
    try testing.expectEqualStrings("/w/zig-cc/gcc", plain[1].path);
    try testing.expectEqualStrings(preprocessor_hint, plain[1].hint);
    const all = needed(&.{ options_of(.minisat, false), options_of(.z3, false), options_of(.kissat, false), options_of(.cadical, true) }, &buffer);
    try testing.expectEqual(6, all.len);
    try testing.expectEqualStrings("/b/goto-cc", all[2].path);
    try testing.expectEqualStrings("/b/goto-instrument", all[3].path);
    try testing.expectEqualStrings(suite_hint, all[3].hint);
    try testing.expectEqualStrings("/b/kissat", all[4].path);
    try testing.expectEqualStrings(kissat_hint, all[4].hint);
    try testing.expectEqualStrings("/b/z3", all[5].path);
    try testing.expectEqualStrings(z3_hint, all[5].hint);
    try testing.expectEqualStrings("/b/z3", needed(&.{options_of(.z3, false)}, &buffer)[2].path);
}

test "check passes a program that succeeds, and names one that does not start or fails" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var errors_buffer: [1024]u8 = undefined;
    var errors: Io.Writer = .fixed(&errors_buffer);
    const programs = [_]Program{
        .{ .path = "true", .hint = cbmc_hint },
        .{ .path = "/no/such/kissat", .hint = kissat_hint },
    };
    try testing.expect(!try check(arena_state.allocator(), testing.io, &errors, null, &programs));
    try testing.expectEqualStrings("sapo: cannot run /no/such/kissat (FileNotFound). " ++ kissat_hint ++ "\n", errors.buffered());
    errors = .fixed(&errors_buffer);
    try testing.expect(try check(arena_state.allocator(), testing.io, &errors, null, programs[0..1]));
    try testing.expectEqual(0, errors.buffered().len);
    // `false --version` starts and exits with status 1.
    try testing.expect(!try check(arena_state.allocator(), testing.io, &errors, null, &.{.{ .path = "false", .hint = preprocessor_hint }}));
    try testing.expectEqualStrings("sapo: false --version failed. " ++ preprocessor_hint ++ "\n", errors.buffered());
}

test "check runs each program in the environment of the steps" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    const root = try directory.dir.realPathFileAlloc(testing.io, ".", arena);
    const program = try preprocess.write_executable(arena, testing.io, root, "probe", "#!/bin/sh\n[ \"$SAPO_PROBE\" = yes ]\n");
    var environ: std.process.Environ.Map = .init(arena);
    try environ.put("SAPO_PROBE", "yes");
    var errors_buffer: [512]u8 = undefined;
    var errors: Io.Writer = .fixed(&errors_buffer);
    try testing.expect(try check(arena, testing.io, &errors, &environ, &.{.{ .path = program, .hint = preprocessor_hint }}));
    try environ.put("SAPO_PROBE", "no");
    try testing.expect(!try check(arena, testing.io, &errors, &environ, &.{.{ .path = program, .hint = preprocessor_hint }}));
}
