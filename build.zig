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
const checks = @import("build/checks.zig");
const tables = @import("build/tables.zig");

/// What `add_proofs` proves, and how.
pub const ProofOptions = struct {
    /// The proof file: each public `fn () void` whose name starts with `proof_` is a proof. When
    /// the file declares `pub const proofs`, a struct, its functions are the proofs in place of
    /// the file's, and they can call the file's private functions (decision 18).
    root_source_file: std.Build.LazyPath,
    /// The modules the proof file imports. Each must take its target from the module that
    /// imports it, so the build compiles it to C with the proofs (decision 7).
    imports: []const std.Build.Module.Import = &.{},
    /// The proofs to prove; empty proves each proof of the file.
    proofs: []const []const u8 = &.{},
    /// The architecture the build compiles the proofs for, which CBMC models too (decision 7). Code
    /// that differs by architecture needs a run of `add_proofs` for each one.
    architecture: Architecture = .x86_64,
    /// The CBMC program, a name on PATH or a path. Null takes cbmc from PATH, or, when PATH holds
    /// none, from the bundle that sapo's build fetches for the host (decision 23).
    cbmc: ?[]const u8 = null,
    /// The Kissat program, a name on PATH or a path. CBMC runs it for each proof whose solver is
    /// Kissat (decision 13). Null takes Kissat from the bundle when the build takes CBMC from it,
    /// and else from PATH.
    kissat: ?[]const u8 = null,
    /// The bits of a pointer that CBMC gives to the object number; null keeps the driver's, 16.
    object_bits: ?u32 = null,
    /// The seconds CBMC may run on one proof, 0 for no limit; null keeps the driver's, 600.
    timeout_seconds: ?u32 = null,
    /// The SAT solver of each proof whose options choose none; null keeps the driver's, MiniSat.
    solver: ?Solver = null,
    /// The proofs CBMC proves at once; null keeps the driver's, the number of CPUs.
    jobs: ?u32 = null,
    /// The MiB of memory one run of CBMC may hold, for each proof whose options set no
    /// `.memory_mib`; null keeps the driver's, 4096 (decision 19).
    memory_mib: ?u32 = null,
    /// The MiB of memory that the runs of CBMC may hold at once; null keeps the driver's, half of
    /// the machine's memory.
    memory_total_mib: ?u32 = null,
    /// Whether the report also gives the lines that each proof reaches (decision 30). It takes a
    /// second run of CBMC for each proof. The driver writes the lines to an LCOV file,
    /// `zig-out/coverage/<proof file>.<architecture>.lcov`.
    coverage: bool = false,
    /// Whether the driver keeps the result of each run of CBMC in the project's Zig cache, and
    /// gives it to a proof whose C and CBMC's arguments did not change (decision 36).
    cache: bool = true,
};

/// The SAT solvers of `--solver`, as `sapo.Solver` names them.
pub const Solver = enum { minisat, cadical, kissat };

/// The architectures that sapo builds proofs for, by their Zig names.
pub const Architecture = enum { x86_64, aarch64 };

/// The parts of sapo that `add_proofs` uses: from sapo's own build, or from a dependency on it.
const Parts = struct {
    /// sapo's own build, whose build.zig.zon names the bundles.
    owner: *std.Build,
    module: *std.Build.Module,
    proof_root: std.Build.LazyPath,
    driver: *std.Build.Step.Compile,
};

/// Adds a run of the sapo driver over the proofs of `options.root_source_file`, and returns it.
/// The run fails when a proof does not give the result it expects.
pub fn add_proofs(b: *std.Build, dependency: *std.Build.Dependency, options: ProofOptions) *std.Build.Step.Run {
    return add_proofs_with(b, .{
        .owner = dependency.builder,
        .module = dependency.module("sapo"),
        .proof_root = dependency.path("src/root.zig"),
        .driver = dependency.artifact("sapo"),
    }, options);
}

/// Adds a run of the tests of `options.root_source_file`, built for the host in Debug, and
/// returns it. A replay test that a report printed runs there, and fails as the proof failed,
/// with Zig's own panic, until the code changes (decision 14).
pub fn add_replays(b: *std.Build, dependency: *std.Build.Dependency, options: ProofOptions) *std.Build.Step.Run {
    return add_replays_with(b, dependency.module("sapo"), options);
}

fn add_replays_with(b: *std.Build, module: *std.Build.Module, options: ProofOptions) *std.Build.Step.Run {
    const run = b.addRunArtifact(replay_tests(b, module, options, &.{}));
    run.setName("sapo replay");
    return run;
}

fn replay_tests(
    b: *std.Build,
    module: *std.Build.Module,
    options: ProofOptions,
    filters: []const []const u8,
) *std.Build.Step.Compile {
    tables.add_shapes(b, module, options.root_source_file, options.imports);
    return b.addTest(.{ .filters = filters, .root_module = b.createModule(.{
        .root_source_file = options.root_source_file,
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = with_sapo(b, options.imports, module),
    }) });
}

fn with_sapo(b: *std.Build, imports: []const std.Build.Module.Import, module: *std.Build.Module) []const std.Build.Module.Import {
    return std.mem.concat(b.allocator, std.Build.Module.Import, &.{
        imports,
        &.{.{ .name = "sapo", .module = module }},
    }) catch @panic("OOM");
}

/// The directory of the slots of memory that the runs of every driver share (decision 20). Every
/// build of the user shares Zig's global cache, so every driver shares these slots.
fn memory_slots_path(b: *std.Build) []const u8 {
    return b.graph.global_cache_root.join(b.allocator, &.{ "sapo", "memory-slots" }) catch @panic("OOM");
}

/// The directory of the results that the driver keeps, in the project's Zig cache (decision 36).
fn results_path(b: *std.Build) []const u8 {
    return b.cache_root.join(b.allocator, &.{ "sapo", "results" }) catch @panic("OOM");
}

fn add_proofs_with(b: *std.Build, parts: Parts, options: ProofOptions) *std.Build.Step.Run {
    tables.add_shapes(b, parts.module, options.root_source_file, options.imports);
    const cpu_arch: std.Target.Cpu.Arch = switch (options.architecture) {
        .x86_64 => .x86_64,
        .aarch64 => .aarch64,
    };
    const c_target = b.resolveTargetQuery(.{ .cpu_arch = cpu_arch, .os_tag = .freestanding, .abi = .none, .ofmt = .c });
    const proofs = b.createModule(.{
        .root_source_file = options.root_source_file,
        .imports = with_sapo(b, options.imports, parts.module),
    });
    tables.add_refusals(b, parts.module, proofs, @tagName(options.architecture));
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
    // The driver's gcc runs this zig's zig cc on the C (decision 25).
    run.addArg(b.fmt("--zig={s}", .{b.graph.zig_exe}));
    run.addArg(b.fmt("--memory-slots={s}", .{memory_slots_path(b)}));
    run.addPrefixedFileArg("--module=", options.root_source_file);
    run.addPrefixedFileArg("--module=", parts.proof_root);
    if (parts.module.root_source_file) |path| run.addPrefixedFileArg("--module=", path);
    for (options.imports) |import| {
        if (import.module.root_source_file) |path| run.addPrefixedFileArg("--module=", path);
    }
    for (options.proofs) |name| run.addArg(b.fmt("--proof={s}", .{name}));
    add_programs(b, parts.owner, run, options);
    if (options.object_bits) |bits| run.addArg(b.fmt("--object-bits={d}", .{bits}));
    if (options.timeout_seconds) |seconds| run.addArg(b.fmt("--timeout={d}", .{seconds}));
    if (options.solver) |solver| run.addArg(b.fmt("--solver={s}", .{@tagName(solver)}));
    if (options.jobs) |jobs| run.addArg(b.fmt("--jobs={d}", .{jobs}));
    if (options.memory_mib) |mib| run.addArg(b.fmt("--memory={d}", .{mib}));
    if (options.memory_total_mib) |mib| run.addArg(b.fmt("--memory-total={d}", .{mib}));
    if (options.cache) run.addArg(b.fmt("--cache={s}", .{results_path(b)}));
    if (options.coverage) {
        const lcov = b.fmt("coverage/{s}.{t}.lcov", .{ std.fs.path.stem(options.root_source_file.getDisplayName()), options.architecture });
        run.addArg(b.fmt("--coverage={s}", .{b.getInstallPath(.prefix, lcov)}));
    }
    _ = run.addPrefixedOutputDirectoryArg("--work=", "sapo");
    return run;
}

/// Where the build takes a program of the proofs from (decision 23).
const Source = enum { options, path, bundle };

/// The name that build.zig.zon gives the bundle of CBMC and Kissat for a host, or null for a host
/// with no bundle (decision 23). The Linux bundles need glibc.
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

/// Where the build takes Kissat from: the options' `.kissat`, else the bundle when CBMC comes from
/// it, else PATH.
fn kissat_source(kissat: ?[]const u8, cbmc: Source) Source {
    if (kissat != null) return .options;
    return if (cbmc == .bundle) .bundle else .path;
}

/// Gives the driver the CBMC and the Kissat that the proofs run (decision 23). The driver finds
/// goto-cc and goto-instrument beside cbmc.
fn add_programs(b: *std.Build, owner: *std.Build, run: *std.Build.Step.Run, options: ProofOptions) void {
    const host = b.graph.host.result;
    const name = bundle_name(host.cpu.arch, host.os.tag, host.abi);
    const on_path = if (b.findProgram(&.{"cbmc"}, &.{})) |_| true else |_| false;
    const cbmc = cbmc_source(options.cbmc, on_path, name != null);
    // Null while Zig has not fetched the bundle: the build runner then fetches it and runs the
    // build again.
    const bundle = if (cbmc == .bundle) owner.lazyDependency(name.?, .{}) else null;
    add_program(b, run, .{ .prefix = "--cbmc=", .name = "cbmc", .named = options.cbmc }, cbmc, bundle);
    const kissat = kissat_source(options.kissat, cbmc);
    add_program(b, run, .{ .prefix = "--kissat=", .name = "kissat", .named = options.kissat }, kissat, bundle);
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

test "kissat_source takes the options first, then the bundle when CBMC comes from it, then PATH" {
    try std.testing.expectEqual(Source.options, kissat_source("/opt/kissat", .bundle));
    try std.testing.expectEqual(Source.bundle, kissat_source(null, .bundle));
    try std.testing.expectEqual(Source.path, kissat_source(null, .path));
    try std.testing.expectEqual(Source.path, kissat_source(null, .options));
}

/// CLAUDE.md, Conventions: the cognitive-complexity threshold. Never raised: a function over it is
/// split.
const cognitive_complexity_max = "15";

/// Each directory that `zig build lint` scores and `zig build test` formats, with build.zig.
const source_directories = [_][]const u8{ "build", "src", "examples", "tools" };

pub fn build(b: *std.Build) void {
    const module = b.addModule("sapo", .{ .root_source_file = b.path("src/sapo.zig") });
    // The driver reads CBMC's report with stdx's json decoder (decision 17).
    const stdx = b.dependency("stdx", .{ .target = b.graph.host, .release = true }).module("stdx");

    // The driver runs on the machine that runs the build, whatever target a dependent builds for.
    const driver = b.addExecutable(.{
        .name = "sapo",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/driver/main.zig"),
            .target = b.graph.host,
            .optimize = .ReleaseSafe,
            .imports = &.{.{ .name = "stdx", .module = stdx }},
        }),
    });
    b.installArtifact(driver);
    module.addImport(tables.shapes_import, tables.shapes_module(b, driver));
    module.addImport(tables.refusals_import, tables.refusals_module(b, driver, memory_slots_path(b)));

    // Each step below is sapo's own. A project that depends on sapo stops here, before the lint
    // asks for pepegrillo.
    if (b.pkg_hash.len != 0) return;

    const test_step = b.step("test", "Run the lint, the unit tests and the format check");
    if (b.lazyDependency("pepegrillo", .{})) |pepegrillo| {
        test_step.dependOn(add_lint_step(b, pepegrillo.module("pepegrillo")));
        test_step.dependOn(add_lint_tests(b, pepegrillo.module("pepegrillo")));
    }
    // The library's tests and the refused proof files read no table of a build.
    const empty_tables = b.createModule(.{ .root_source_file = b.path("src/sapo_tables_empty.zig") });
    const table_imports: []const std.Build.Module.Import = &.{
        .{ .name = tables.shapes_import, .module = empty_tables },
        .{ .name = tables.refusals_import, .module = empty_tables },
    };
    const library_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/sapo.zig"),
        .target = b.graph.host,
        .imports = table_imports,
    }) });
    const untabled = b.createModule(.{ .root_source_file = b.path("src/sapo.zig"), .imports = table_imports });
    test_step.dependOn(&b.addRunArtifact(library_tests).step);
    const driver_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/driver/main.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "stdx", .module = stdx }},
    }) });
    test_step.dependOn(&b.addRunArtifact(driver_tests).step);
    for (checks.refused_cases) |case| {
        const options = b.addOptions();
        options.addOption([]const u8, "case", case.name);
        const refused = b.addObject(.{ .name = b.fmt("refused_{s}", .{case.name}), .root_module = b.createModule(.{
            .root_source_file = b.path("src/sapo_refused_test.zig"),
            .target = b.graph.host,
            .imports = &.{
                .{ .name = "sapo", .module = untabled },
                .{ .name = "refused", .module = options.createModule() },
            },
        }) });
        refused.expect_errors = .{ .contains = case.error_text };
        test_step.dependOn(&refused.step);
    }
    // The tests of this file: where the build takes CBMC and Kissat from (decision 23).
    const build_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("build.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(build_tests).step);
    test_step.dependOn(tables.add_copy_check(b));
    test_step.dependOn(add_excerpt_tests(b));
    const format = b.addFmt(.{
        .paths = &(.{"build.zig"} ++ source_directories),
        .exclude_paths = &.{"tools/bundle_check/zig-pkg"},
        .check = true,
    });
    test_step.dependOn(&format.step);

    const examples_step = b.step("examples", "Prove the example proofs under CBMC, for each architecture");
    const parts: Parts = .{ .owner = b, .module = module, .proof_root = b.path("src/root.zig"), .driver = driver };
    for (std.enums.values(Architecture)) |architecture| add_example_proofs(b, parts, examples_step, architecture);
    // Each replay must stop at the failure that its proof found. A test runs with no build
    // protocol, so its panic reaches stderr.
    const replays = [_]struct { file: []const u8, test_name: []const u8, panic: []const u8 }{
        .{ .file = "examples/replay.zig", .test_name = "replay proof_midpoint_naive_overflows", .panic = "panic: integer overflow" },
        .{ .file = "examples/replay.zig", .test_name = "replay proof_value_is_not_seven", .panic = "panic: sapo.assert: the value is not 7" },
        .{ .file = "examples/replay.zig", .test_name = "replay proof_midpoint_below_high_fails", .panic = "panic: sapo.Contract: the result meets the ensures of the contract" },
        .{ .file = "examples/private.zig", .test_name = "replay proof_sum_narrow_overflows", .panic = "panic: integer overflow" },
        .{ .file = "examples/automatic.zig", .test_name = "replay automatic_average", .panic = "panic: integer overflow" },
        .{ .file = "examples/type_values.zig", .test_name = "replay automatic_narrow", .panic = "panic: sapo: narrow breaks the invariant of argument 1" },
        .{ .file = "examples/type_methods.zig", .test_name = "replay automatic_Counter_add", .panic = "panic: sapo: Counter.add breaks the invariant of argument 1" },
        .{ .file = "examples/generic.zig", .test_name = "replay automatic_last_u8", .panic = "panic: integer overflow" },
    };
    for (replays) |replay| {
        const tests = replay_tests(b, module, .{ .root_source_file = b.path(replay.file) }, &.{replay.test_name});
        const run = std.Build.Step.Run.create(b, b.fmt("sapo {s}", .{replay.test_name}));
        run.addArtifactArg(tests);
        run.addCheck(.{ .expect_stderr_match = replay.panic });
        run.addCheck(.{ .expect_term = .{ .signal = .ABRT } });
        examples_step.dependOn(&run.step);
    }
}

/// Adds a run of the proofs of each example, built for `architecture`, to `examples_step`, with
/// the checks of each run.
fn add_example_proofs(b: *std.Build, parts: Parts, examples_step: *std.Build.Step, architecture: Architecture) void {
    const basic = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/basic.zig"), .architecture = architecture });
    examples_step.dependOn(&basic.step);
    const replay = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/replay.zig"), .architecture = architecture });
    examples_step.dependOn(&replay.step);
    // A second run of the same proofs reads each result from the cache that the first run filled
    // (decision 36). Its checks give it another work directory.
    const again = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/basic.zig"), .architecture = architecture });
    again.step.dependOn(&basic.step);
    // The line of the proof before `proof_inline_twice_overflows` ends with the mark.
    again.addCheck(.{ .expect_stdout_match = ", from the cache\nsapo: proof_inline_twice_overflows: FAILED, as should_fail expects in " });
    again.addCheck(.{ .expect_stdout_match = "sapo: 9 of 9 proofs gave the result they expect\n" });
    examples_step.dependOn(&again.step);
    // The build compiles the proofs for the architecture: each one fails at its own instruction.
    const assembly = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/assembly.zig"), .architecture = architecture });
    assembly.addCheck(.{ .expect_stdout_match = switch (architecture) {
        .x86_64 => "examples/assembly.zig:27:5: note: [assembly] inline assembly that sapo cannot model\n",
        .aarch64 => "examples/assembly.zig:35:5: note: [assembly] inline assembly that sapo cannot model\n",
    } });
    examples_step.dependOn(&assembly.step);
    // CBMC must model the `char` of the architecture that the proofs build for.
    const target = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/architecture.zig"), .architecture = architecture });
    target.addCheck(.{ .expect_stdout_match = "sapo: 2 of 2 proofs gave the result they expect\n" });
    examples_step.dependOn(&target.step);
    add_checked_examples(b, parts, examples_step, architecture, &checks.task_examples);
    add_checked_examples(b, parts, examples_step, architecture, &checks.feature_examples);
}

/// Adds a run of the proofs of each file of `examples` to `examples_step`, with its checks.
fn add_checked_examples(b: *std.Build, parts: Parts, examples_step: *std.Build.Step, architecture: Architecture, examples: []const checks.CheckedExample) void {
    for (examples) |example| {
        const run = add_proofs_with(b, parts, .{ .root_source_file = b.path(example.file), .architecture = architecture, .coverage = example.coverage.len > 0 });
        for (example.failures) |failure| run.addCheck(.{ .expect_stdout_match = failure });
        for (example.coverage) |line| run.addCheck(.{ .expect_stdout_match = line });
        const summary = b.fmt("sapo: {d} of {d} proofs gave the result they expect\n", .{ example.proofs - example.failed, example.proofs });
        run.addCheck(.{ .expect_stdout_match = summary });
        if (example.failed > 0) run.addCheck(.{ .expect_term = .{ .exited = 1 } });
        examples_step.dependOn(&run.step);
        if (example.cached.len == 0) continue;
        const again = add_proofs_with(b, parts, .{ .root_source_file = b.path(example.file), .architecture = architecture });
        again.step.dependOn(&run.step);
        again.addCheck(.{ .expect_stdout_match = example.cached });
        again.addCheck(.{ .expect_stdout_match = summary });
        if (example.failed > 0) again.addCheck(.{ .expect_term = .{ .exited = 1 } });
        examples_step.dependOn(&again.step);
    }
}

/// The test that holds each Zig block of the README and the guide to the file it quotes. The build
/// gives each document and each file to the test as an anonymous import, so a change to one of
/// them runs the test again.
fn add_excerpt_tests(b: *std.Build) *std.Build.Step {
    const lists = b.addOptions();
    lists.addOption([]const []const u8, "documents", &checks.excerpt_documents);
    lists.addOption([]const []const u8, "sources", &checks.excerpt_sources);
    const module = b.createModule(.{
        .root_source_file = b.path("tools/document_excerpts.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "excerpts", .module = lists.createModule() }},
    });
    for (checks.excerpt_documents ++ checks.excerpt_sources) |path| {
        module.addAnonymousImport(path, .{ .root_source_file = b.path(path) });
    }
    const tests = b.addTest(.{ .name = "document_excerpts", .root_module = module });
    return &b.addRunArtifact(tests).step;
}

/// `zig build lint`: pepegrillo's cognitive-complexity score of each function and `test` block, at
/// the threshold of CLAUDE.md, and its count of the lines of each file (decision 16).
fn add_lint_step(b: *std.Build, pepegrillo: *std.Build.Module) *std.Build.Step {
    const step = b.step("lint", "Score the cognitive complexity of each function, and count the lines of each file");
    const complexity = b.addRunArtifact(tool(b, pepegrillo, "cognitive_complexity"));
    complexity.addArgs(&.{ "--max", cognitive_complexity_max });
    const file_length = b.addRunArtifact(tool(b, pepegrillo, "file_length"));
    for ([_]*std.Build.Step.Run{ complexity, file_length }) |run| {
        // Zig keeps the packages of tools/bundle_check in its zig-pkg.
        run.addArgs(&.{ "--skip-directory", "zig-pkg" });
        run.addFileArg(b.path("build.zig"));
        for (source_directories) |directory| run.addDirectoryArg(b.path(directory));
        step.dependOn(&run.step);
    }
    return step;
}

/// The tests of `tools/file_length.zig`, which pin the limit and the files the rule reads.
fn add_lint_tests(b: *std.Build, pepegrillo: *std.Build.Module) *std.Build.Step {
    const tests = b.addTest(.{ .root_module = tool_module(b, pepegrillo, "file_length") });
    return &b.addRunArtifact(tests).step;
}

/// The program `tools/<name>.zig`, which pepegrillo's code runs.
fn tool(b: *std.Build, pepegrillo: *std.Build.Module, comptime name: []const u8) *std.Build.Step.Compile {
    return b.addExecutable(.{ .name = name, .root_module = tool_module(b, pepegrillo, name) });
}

fn tool_module(b: *std.Build, pepegrillo: *std.Build.Module, comptime name: []const u8) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path("tools/" ++ name ++ ".zig"),
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = &.{.{ .name = "pepegrillo", .module = pepegrillo }},
    });
}
