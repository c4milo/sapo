//! sapo's build. A project that proves its code with sapo calls `add_proofs` from its own build:
//!
//! ```zig
//! const sapo = @import("sapo");
//!
//! pub fn build(b: *std.Build) void {
//!     const verify = b.step("verify", "Prove the sapo proofs");
//!     if (b.lazyDependency("sapo", .{})) |dependency| {
//!         const run = sapo.add_proofs(b, dependency, .{
//!             .root_source_file = b.path("proofs/codec_proofs.zig"),
//!             .imports = &.{.{ .name = "codec", .module = codec_module }},
//!         });
//!         verify.dependOn(&run.step);
//!     }
//! }
//! ```

const std = @import("std");

/// What `add_proofs` proves, and how.
pub const ProofOptions = struct {
    /// The proof file: each public `fn () void` whose name starts with `proof_` is a proof.
    root_source_file: std.Build.LazyPath,
    /// The modules the proof file imports. Each must take its target from the module that
    /// imports it, so the build compiles it to C with the proofs (decision 7).
    imports: []const std.Build.Module.Import = &.{},
    /// The proofs to prove; empty proves each proof of the file.
    proofs: []const []const u8 = &.{},
    /// The CBMC program, a name on PATH or a path.
    cbmc: []const u8 = "cbmc",
    /// The bits of a pointer that CBMC gives to the object number; null keeps the driver's, 16.
    object_bits: ?u32 = null,
    /// The seconds CBMC may run on one proof, 0 for no limit; null keeps the driver's, 600.
    timeout_seconds: ?u32 = null,
    /// The SAT solver of each proof whose options choose none; null keeps the driver's, MiniSat.
    solver: ?Solver = null,
    /// The proofs CBMC proves at once; null keeps the driver's, the number of CPUs.
    jobs: ?u32 = null,
};

/// The SAT solvers of `--solver`, as `sapo.Solver` names them.
pub const Solver = enum { minisat, cadical, kissat };

/// The parts of sapo that `add_proofs` uses: from sapo's own build, or from a dependency on it.
const Parts = struct {
    module: *std.Build.Module,
    proof_root: std.Build.LazyPath,
    driver: *std.Build.Step.Compile,
};

/// Adds a run of the sapo driver over the proofs of `options.root_source_file`, and returns it.
/// The run fails when a proof does not give the result it expects.
pub fn add_proofs(b: *std.Build, dependency: *std.Build.Dependency, options: ProofOptions) *std.Build.Step.Run {
    return add_proofs_with(b, .{
        .module = dependency.module("sapo"),
        .proof_root = dependency.path("src/root.zig"),
        .driver = dependency.artifact("sapo"),
    }, options);
}

fn add_proofs_with(b: *std.Build, parts: Parts, options: ProofOptions) *std.Build.Step.Run {
    const c_target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .freestanding, .abi = .none, .ofmt = .c });
    const proofs = b.createModule(.{
        .root_source_file = options.root_source_file,
        .imports = std.mem.concat(b.allocator, std.Build.Module.Import, &.{
            options.imports,
            &.{.{ .name = "sapo", .module = parts.module }},
        }) catch @panic("OOM"),
    });
    const root = b.createModule(.{
        .root_source_file = parts.proof_root,
        .target = c_target,
        .optimize = .Debug,
        .imports = &.{
            .{ .name = "sapo", .module = parts.module },
            .{ .name = "proofs", .module = proofs },
        },
    });
    const object = b.addObject(.{ .name = "proofs", .root_module = root });

    const run = b.addRunArtifact(parts.driver);
    run.setName("sapo verify");
    run.has_side_effects = true;
    run.addArg("verify");
    run.addPrefixedFileArg("--c=", object.getEmittedBin());
    run.addPrefixedDirectoryArg("--zig-lib=", .{ .cwd_relative = b.graph.zig_lib_directory.path orelse "." });
    run.addPrefixedFileArg("--module=", options.root_source_file);
    run.addPrefixedFileArg("--module=", parts.proof_root);
    if (parts.module.root_source_file) |path| run.addPrefixedFileArg("--module=", path);
    for (options.imports) |import| {
        if (import.module.root_source_file) |path| run.addPrefixedFileArg("--module=", path);
    }
    for (options.proofs) |name| run.addArg(b.fmt("--proof={s}", .{name}));
    run.addArg(b.fmt("--cbmc={s}", .{options.cbmc}));
    if (options.object_bits) |bits| run.addArg(b.fmt("--object-bits={d}", .{bits}));
    if (options.timeout_seconds) |seconds| run.addArg(b.fmt("--timeout={d}", .{seconds}));
    if (options.solver) |solver| run.addArg(b.fmt("--solver={s}", .{@tagName(solver)}));
    if (options.jobs) |jobs| run.addArg(b.fmt("--jobs={d}", .{jobs}));
    _ = run.addPrefixedOutputDirectoryArg("--work=", "sapo");
    return run;
}

pub fn build(b: *std.Build) void {
    const module = b.addModule("sapo", .{ .root_source_file = b.path("src/sapo.zig") });

    // The driver runs on the machine that runs the build, whatever target a dependent builds for.
    const driver = b.addExecutable(.{
        .name = "sapo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/driver/main.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
        }),
    });
    b.installArtifact(driver);

    const test_step = b.step("test", "Run the unit tests and the format check");
    const library_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/sapo.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(library_tests).step);
    const driver_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/driver/main.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(driver_tests).step);
    const format = b.addFmt(.{ .paths = &.{ "build.zig", "src", "examples" }, .check = true });
    test_step.dependOn(&format.step);

    const examples_step = b.step("examples", "Prove the example proofs under CBMC (needs cbmc on PATH)");
    const parts: Parts = .{ .module = module, .proof_root = b.path("src/root.zig"), .driver = driver };
    for ([_][]const u8{ "examples/basic.zig", "examples/assembly.zig" }) |example| {
        const run = add_proofs_with(b, parts, .{ .root_source_file = b.path(example) });
        examples_step.dependOn(&run.step);
    }
}
