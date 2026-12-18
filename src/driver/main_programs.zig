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

/// The most programs that the proofs of one run of the driver need: CBMC, goto-cc,
/// goto-instrument and Kissat.
pub const programs_max = 4;

/// A program that the proofs need, and how to install it.
pub const Program = struct {
    path: []const u8,
    hint: []const u8,
};

/// How to install CBMC on the host.
pub const cbmc_hint = switch (builtin.os.tag) {
    .macos => "Install CBMC 6.11.0 with brew install cbmc, or name it with .cbmc of add_proofs.",
    else => "Install CBMC 6.11.0 from https://github.com/diffblue/cbmc/releases, or name it with .cbmc of add_proofs.",
};

/// How to install goto-cc and goto-instrument, which a proof with loop invariants or a contract
/// runs.
pub const suite_hint = "CBMC installs it beside cbmc. A proof with loop invariants or a contract runs it.";

/// How to install Kissat, which a proof with `.solver = .kissat` runs.
pub const kissat_hint = "A proof chose .solver = .kissat. Build Kissat 4.0.4 from https://github.com/arminbiere/kissat, or name it with .kissat of add_proofs.";

/// The programs that runs with `options` need, each once, in `buffer`.
pub fn needed(options: []const cbmc.Options, buffer: *[programs_max]Program) []Program {
    std.debug.assert(options.len > 0);
    var count: usize = 0;
    buffer[count] = .{ .path = options[0].program, .hint = cbmc_hint };
    count += 1;
    if (any_contracts(options)) {
        buffer[count] = .{ .path = options[0].goto_cc, .hint = suite_hint };
        buffer[count + 1] = .{ .path = options[0].goto_instrument, .hint = suite_hint };
        count += 2;
    }
    if (any_kissat(options)) {
        buffer[count] = .{ .path = options[0].kissat, .hint = kissat_hint };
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

fn any_kissat(options: []const cbmc.Options) bool {
    for (options) |one| {
        if (one.solver == .kissat) return true;
    }
    return false;
}

/// Starts each program with `--version`, and writes to `errors` why each one that does not start
/// failed, with its hint. Returns whether each one started.
pub fn check(arena: Allocator, io: Io, errors: *Io.Writer, programs: []const Program) !bool {
    var each_started = true;
    for (programs) |program| {
        const limits: cbmc_process.Limits = .{
            .timeout_seconds = version_timeout_seconds,
            .memory_bytes = version_memory_bytes,
            .output_len_max = version_output_len_max,
        };
        _ = cbmc_process.run(arena, io, &.{ program.path, "--version" }, limits) catch |failure| switch (failure) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                try errors.print("sapo: cannot run {s} ({s}). {s}\n", .{ program.path, @errorName(failure), program.hint });
                each_started = false;
                continue;
            },
        };
    }
    return each_started;
}

// Tests.

const testing = std.testing;

fn options_of(solver: cbmc.Solver, with_contract: bool) cbmc.Options {
    return .{
        .program = "/b/cbmc",
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .solver = solver,
        .kissat = "/b/kissat",
        .goto_cc = "/b/goto-cc",
        .goto_instrument = "/b/goto-instrument",
        .function_contract = if (with_contract) .{ .function = "f", .contract = "c", .declaration = "", .places_len = 1 } else null,
        .features = .{},
    };
}

test "needed names CBMC, then goto-cc and goto-instrument for a contract, then Kissat" {
    var buffer: [programs_max]Program = undefined;
    const plain = needed(&.{options_of(.minisat, false)}, &buffer);
    try testing.expectEqual(1, plain.len);
    try testing.expectEqualStrings("/b/cbmc", plain[0].path);
    try testing.expectEqualStrings(cbmc_hint, plain[0].hint);
    const all = needed(&.{ options_of(.minisat, false), options_of(.kissat, false), options_of(.cadical, true) }, &buffer);
    try testing.expectEqual(4, all.len);
    try testing.expectEqualStrings("/b/goto-cc", all[1].path);
    try testing.expectEqualStrings("/b/goto-instrument", all[2].path);
    try testing.expectEqualStrings(suite_hint, all[2].hint);
    try testing.expectEqualStrings("/b/kissat", all[3].path);
    try testing.expectEqualStrings(kissat_hint, all[3].hint);
}

test "check passes a program that starts, and names one that does not with its hint" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var errors_buffer: [1024]u8 = undefined;
    var errors: Io.Writer = .fixed(&errors_buffer);
    const programs = [_]Program{
        .{ .path = "/bin/sh", .hint = cbmc_hint },
        .{ .path = "/no/such/kissat", .hint = kissat_hint },
    };
    try testing.expect(!try check(arena_state.allocator(), testing.io, &errors, &programs));
    try testing.expectEqualStrings("sapo: cannot run /no/such/kissat (FileNotFound). " ++ kissat_hint ++ "\n", errors.buffered());
    errors = .fixed(&errors_buffer);
    try testing.expect(try check(arena_state.allocator(), testing.io, &errors, programs[0..1]));
    try testing.expectEqual(0, errors.buffered().len);
}
