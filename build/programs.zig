//! Where Sapo's build takes the programs of the proofs from (decisions 23 and 60): CBMC,
//! Kissat and Z3 each from the proofs' options, else from PATH, else from the bundle of the host,
//! which Sapo's build.zig.zon pins. With the CBMC of the bundle, the solvers of the bundle come
//! before those on PATH.

const std = @import("std");

/// Where the build takes a program of the proofs from (decision 23).
const Source = enum { options, path, bundle };

/// The name that build.zig.zon gives the bundle of CBMC, Kissat and Z3 for a host, or null for a
/// host with no bundle (decision 23). The Linux bundles need glibc.
fn bundle_name(arch: std.Target.Cpu.Arch, os: std.Target.Os.Tag, abi: std.Target.Abi) ?[]const u8 {
    if (os == .linux and abi.isGnu()) return switch (arch) {
        .x86_64 => "cbmc_x86_64_linux",
        .aarch64 => "cbmc_aarch64_linux",
        else => null,
    };
    if (os == .macos and arch == .aarch64) return "cbmc_aarch64_macos";
    return null;
}

/// Where the build takes CBMC from: the options' `.cbmc`, else PATH, else the bundle of the host.
/// A host with no bundle takes cbmc from PATH, and the driver says how to install it.
fn cbmc_source(cbmc: ?[]const u8, cbmc_on_path: bool, host_has_bundle: bool) Source {
    if (cbmc != null) return .options;
    if (cbmc_on_path or !host_has_bundle) return .path;
    return .bundle;
}

/// Where the build takes Kissat or Z3 from: the options' `.kissat` or `.z3`, else the bundle when
/// CBMC comes from it, else PATH, else the bundle of the host. On a host with no bundle, the driver
/// says how to install a solver that PATH does not hold.
fn solver_source(solver: ?[]const u8, cbmc: Source, solver_on_path: bool, host_has_bundle: bool) Source {
    if (solver != null) return .options;
    if (cbmc == .bundle) return .bundle;
    if (solver_on_path or !host_has_bundle) return .path;
    return .bundle;
}

/// The programs that the proofs' options name: their `.cbmc`, `.kissat` and `.z3`.
pub const Named = struct { cbmc: ?[]const u8, kissat: ?[]const u8, z3: ?[]const u8 };

/// Gives the driver the CBMC, the Kissat and the Z3 that the proofs run (decision 23). `owner` is
/// Sapo's own build, whose build.zig.zon names the bundles. The driver finds goto-cc and
/// goto-instrument beside cbmc.
pub fn add(b: *std.Build, owner: *std.Build, run: *std.Build.Step.Run, named: Named) void {
    const host = b.graph.host.result;
    const name = bundle_name(host.cpu.arch, host.os.tag, host.abi);
    const cbmc_from = cbmc_source(named.cbmc, is_on_path(b, "cbmc"), name != null);
    const kissat_from = solver_source(named.kissat, cbmc_from, is_on_path(b, "kissat"), name != null);
    const z3_from = solver_source(named.z3, cbmc_from, is_on_path(b, "z3"), name != null);
    const needs_bundle = cbmc_from == .bundle or kissat_from == .bundle or z3_from == .bundle;
    // Null while Zig has not fetched the bundle: the build runner then fetches it and runs the
    // build again.
    const bundle = if (needs_bundle) owner.lazyDependency(name.?, .{}) else null;
    add_program(b, run, .{ .prefix = "--cbmc=", .name = "cbmc", .named = named.cbmc }, cbmc_from, bundle);
    add_program(b, run, .{ .prefix = "--kissat=", .name = "kissat", .named = named.kissat }, kissat_from, bundle);
    add_program(b, run, .{ .prefix = "--z3=", .name = "z3", .named = named.z3 }, z3_from, bundle);
}

fn is_on_path(b: *std.Build, program: []const u8) bool {
    _ = b.findProgram(&.{program}, &.{}) catch return false;
    return true;
}

/// A program of the proofs, as the driver's argument names it.
const Program = struct { prefix: []const u8, name: []const u8, named: ?[]const u8 };

fn add_program(b: *std.Build, run: *std.Build.Step.Run, program: Program, source: Source, bundle: ?*std.Build.Dependency) void {
    switch (source) {
        .options => run.addArg(b.fmt("{s}{s}", .{ program.prefix, program.named.? })),
        .path => run.addArg(b.fmt("{s}{s}", .{ program.prefix, program.name })),
        .bundle => if (bundle) |dependency| {
            run.addPrefixedFileArg(program.prefix, dependency.path(b.fmt("bin/{s}", .{program.name})));
        } else {
            run.addArg(b.fmt("{s}{s}", .{ program.prefix, program.name }));
        },
    }
}

test "bundle_name names a bundle for x86-64 and arm64 Linux with glibc, and arm64 macOS" {
    try std.testing.expectEqualStrings("cbmc_x86_64_linux", bundle_name(.x86_64, .linux, .gnu).?);
    try std.testing.expectEqualStrings("cbmc_aarch64_linux", bundle_name(.aarch64, .linux, .gnu).?);
    try std.testing.expectEqualStrings("cbmc_aarch64_macos", bundle_name(.aarch64, .macos, .none).?);
    try std.testing.expectEqual(null, bundle_name(.x86_64, .linux, .musl));
    try std.testing.expectEqual(null, bundle_name(.x86_64, .macos, .none));
    try std.testing.expectEqual(null, bundle_name(.riscv64, .linux, .gnu));
    try std.testing.expectEqual(null, bundle_name(.x86_64, .windows, .gnu));
}

test "cbmc_source takes the options first, then PATH, then the bundle of a host that has one" {
    try std.testing.expectEqual(Source.options, cbmc_source("/opt/cbmc", false, true));
    try std.testing.expectEqual(Source.path, cbmc_source(null, true, true));
    try std.testing.expectEqual(Source.bundle, cbmc_source(null, false, true));
    try std.testing.expectEqual(Source.path, cbmc_source(null, false, false));
}

test "solver_source takes the options first, then the bundle when CBMC comes from it" {
    try std.testing.expectEqual(Source.options, solver_source("/opt/z3", .bundle, true, true));
    try std.testing.expectEqual(Source.options, solver_source("/opt/z3", .path, true, false));
    try std.testing.expectEqual(Source.bundle, solver_source(null, .bundle, false, true));
    try std.testing.expectEqual(Source.bundle, solver_source(null, .bundle, true, true));
}

test "solver_source takes PATH and then the bundle when CBMC comes from elsewhere" {
    for ([_]Source{ .options, .path }) |cbmc| {
        try std.testing.expectEqual(Source.path, solver_source(null, cbmc, true, true));
        try std.testing.expectEqual(Source.bundle, solver_source(null, cbmc, false, true));
        try std.testing.expectEqual(Source.path, solver_source(null, cbmc, false, false));
        try std.testing.expectEqual(Source.path, solver_source(null, cbmc, true, false));
    }
}
