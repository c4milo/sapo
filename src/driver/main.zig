//! The sapo driver: reads the C of a proof build, rewrites it for CBMC, runs CBMC once for each
//! proof, and reports. `add_proofs` in build.zig runs it; a person can run it by hand too.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const manifest = @import("manifest.zig");
const report = @import("report.zig");
const rewrite = @import("rewrite.zig");
const Locator = @import("locate.zig").Locator;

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
};

pub const Context = struct {
    arena: Allocator,
    io: Io,
    out: *Io.Writer,
    errors: *Io.Writer,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const all_arguments = try init.minimal.args.toSlice(arena);
    var output_buffer: [output_buffer_len]u8 = undefined;
    var error_buffer: [output_buffer_len]u8 = undefined;
    var out = Io.File.stdout().writerStreaming(init.io, &output_buffer);
    var errors = Io.File.stderr().writerStreaming(init.io, &error_buffer);
    const context: Context = .{ .arena = arena, .io = init.io, .out = &out.interface, .errors = &errors.interface };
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
            error.InvalidNumber => "--object-bits and --timeout take a number",
        };
        try context.errors.print("sapo: {s}\n\n{s}", .{ reason, usage });
        return exit_unusable;
    };
    return verify(context, arguments);
}

pub const ArgumentError = error{ ExpectedVerify, UnknownArgument, MissingC, MissingZigLib, InvalidNumber } || Allocator.Error;

pub fn parse_arguments(arena: Allocator, given: []const []const u8) ArgumentError!Arguments {
    if (given.len == 0 or !std.mem.eql(u8, given[0], "verify")) return error.ExpectedVerify;
    var arguments: Arguments = .{};
    var modules: std.ArrayList([]const u8) = .empty;
    var proofs: std.ArrayList([]const u8) = .empty;
    for (given[1..]) |argument| {
        if (value_of(argument, "--c=")) |value| {
            arguments.c_path = value;
        } else if (value_of(argument, "--zig-lib=")) |value| {
            arguments.zig_lib = value;
        } else if (value_of(argument, "--module=")) |value| {
            try modules.append(arena, value);
        } else if (value_of(argument, "--proof=")) |value| {
            try proofs.append(arena, value);
        } else if (value_of(argument, "--cbmc=")) |value| {
            arguments.cbmc_program = value;
        } else if (value_of(argument, "--work=")) |value| {
            arguments.work = value;
        } else if (value_of(argument, "--object-bits=")) |value| {
            arguments.object_bits = std.fmt.parseInt(u32, value, 10) catch return error.InvalidNumber;
        } else if (value_of(argument, "--timeout=")) |value| {
            arguments.timeout_seconds = std.fmt.parseInt(u32, value, 10) catch return error.InvalidNumber;
        } else return error.UnknownArgument;
    }
    if (arguments.c_path.len == 0) return error.MissingC;
    if (arguments.zig_lib.len == 0) return error.MissingZigLib;
    arguments.modules = modules.items;
    arguments.proofs = proofs.items;
    return arguments;
}

fn value_of(argument: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, argument, prefix)) return null;
    return argument[prefix.len..];
}

fn verify(context: *const Context, arguments: Arguments) !u8 {
    const arena = context.arena;
    const io = context.io;
    const c_text = Io.Dir.cwd().readFileAlloc(io, arguments.c_path, arena, .limited(c_len_max)) catch |failure| {
        try context.errors.print("sapo: cannot read {s}: {s}\n", .{ arguments.c_path, @errorName(failure) });
        return exit_unusable;
    };
    const proofs = manifest.parse(arena, c_text) catch |failure| {
        try context.errors.print("sapo: {s} holds no proof manifest ({s}); build it from sapo's proof root\n", .{ arguments.c_path, @errorName(failure) });
        return exit_unusable;
    };
    if (proofs.len == 0) {
        try context.errors.print("sapo: the proof file declares no proof: a public fn () void whose name starts with proof_\n", .{});
        return exit_unusable;
    }
    for (arguments.proofs) |wanted| {
        if (!has_proof(proofs, wanted)) {
            try context.errors.print("sapo: no proof is named {s}\n", .{wanted});
            return exit_unusable;
        }
    }

    var roots: std.ArrayList([]const u8) = .empty;
    for (arguments.modules) |module| try roots.append(arena, std.fs.path.dirname(module) orelse ".");
    try roots.append(arena, try std.fs.path.join(arena, &.{ arguments.zig_lib, "std" }));
    var locator: Locator = try .init(arena, io, roots.items);

    const work = arguments.work orelse (std.fs.path.dirname(arguments.c_path) orelse ".");
    const rewritten_path = try std.fs.path.join(arena, &.{ work, "proofs.sapo.c" });
    const output = try rewrite.rewrite(arena, &locator, c_text, rewritten_path);
    try Io.Dir.cwd().createDirPath(io, work);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = rewritten_path, .data = output.text });

    const cwd = try std.process.currentPathAlloc(io, arena);
    var passed: usize = 0;
    var ran: usize = 0;
    for (proofs) |proof| {
        if (arguments.proofs.len > 0 and !contains(arguments.proofs, proof.name)) continue;
        ran += 1;
        const started = Io.Timestamp.now(io, .awake);
        const outcome = cbmc.run(arena, io, .{
            .program = arguments.cbmc_program,
            .c_path = rewritten_path,
            .zig_lib = arguments.zig_lib,
            .entry = try std.mem.concat(arena, u8, &.{ "sapo_", proof.name }),
            .unwind = proof.unwind,
            .object_bits = arguments.object_bits,
            .timeout_seconds = arguments.timeout_seconds,
        }) catch |failure| {
            try context.errors.print("sapo: cannot run {s}: {s}\n", .{ arguments.cbmc_program, @errorName(failure) });
            return exit_unusable;
        };
        const elapsed = started.durationTo(Io.Timestamp.now(io, .awake));
        const seconds = @as(f64, @floatFromInt(elapsed.nanoseconds)) / std.time.ns_per_s;
        const verdict = try report.write_proof(context.out, arena, &locator, cwd, proof, outcome, seconds);
        if (verdict.passes()) passed += 1;
        try context.out.flush();
    }
    try context.out.print("sapo: {d} of {d} proofs gave the result they expect\n", .{ passed, ran });
    return if (passed == ran) exit_success else exit_failed;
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
    _ = @import("assembly.zig");
    _ = @import("checks.zig");
    _ = @import("lines.zig");
    _ = @import("locate.zig");
}
