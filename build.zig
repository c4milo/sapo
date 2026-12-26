//! Sapo's build. A project that proves its code with Sapo calls `add_proofs` from its own build:
//!
//! ```zig
//! const Sapo = @import("sapo");
//!
//! pub fn build(b: *std.Build) void {
//!     const verify = b.step("verify", "Prove the Sapo proofs");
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
const names = @import("build/names.zig");
const objects = @import("build/objects.zig");
const programs = @import("build/programs.zig");
const settings = @import("build/settings.zig");
const many_proofs = @import("build/many_proofs.zig");
const proof_imports = @import("build/imports.zig");
const proof_open = @import("build/open.zig");
const rewrite_remainder = @import("src/driver/rewrite_remainder.zig");

/// What `add_proofs` proves, and how.
pub const ProofOptions = struct {
    /// The proof file: each public `fn () void` whose name starts with `proof_` is a proof. When
    /// the file declares `pub const proofs`, a struct, its functions are the proofs in place of
    /// the file's, and they can call the file's private functions (decision 18).
    root_source_file: std.Build.LazyPath,
    /// The modules the proof file imports. The proofs build each one, and each module that it
    /// imports, for `architecture` in Debug, and the replay tests for the host in Debug, whatever
    /// target and mode the module names (decision 48).
    imports: []const std.Build.Module.Import = &.{},
    /// The names of `imports` whose private declarations the proofs read with `sapo.private`
    /// (decision 51). The proofs and the replay tests build each one from a copy of its folder, in
    /// which each `.zig` file ends with an accessor of its own declarations.
    private_imports: []const []const u8 = &.{},
    /// The proofs to prove; empty proves each proof of the file.
    proofs: []const []const u8 = &.{},
    /// The architecture the build compiles the proofs for, which CBMC models too (decision 7). Code
    /// that differs by architecture needs a run of `add_proofs` for each one.
    architecture: Architecture = .x86_64,
    /// The CBMC program, a name on PATH or a path. Null takes cbmc from PATH, or, when PATH holds
    /// none, from the bundle that Sapo's build fetches for the host (decision 23).
    cbmc: ?[]const u8 = null,
    /// The Kissat and the Z3 program, each a name on PATH or a path. CBMC runs one for each proof
    /// that chose it (decisions 13 and 60). Null takes it from the bundle when CBMC comes from it,
    /// else from PATH, else from the bundle (decision 23).
    kissat: ?[]const u8 = null,
    z3: ?[]const u8 = null,
    /// The bits of a pointer that CBMC gives to the object number; null keeps the driver's, 16.
    object_bits: ?u32 = null,
    /// The seconds CBMC may run on one proof, 0 for no limit; null keeps the driver's, 600.
    timeout_seconds: ?u32 = null,
    /// The solver of each proof whose options choose none; null keeps the driver's, MiniSat.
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
    /// Whether the driver also writes what fails the build to a SARIF file, which GitHub shows as
    /// alerts (decision 61): `zig-out/sarif/<proof file>.<architecture>.sarif`.
    sarif: bool = false,
    /// Whether the driver keeps the result of each run of CBMC in the project's Zig cache, and
    /// gives it to a proof whose C and CBMC's arguments did not change (decision 36).
    cache: bool = true,
    /// Whether a read of undefined memory fails each proof whose options set no
    /// `.undefined_reads` and that has no loop invariants (decision 58).
    undefined_reads: bool = false,
};

/// The solvers of `--solver`, as `sapo.Solver` names them.
pub const Solver = enum { minisat, cadical, kissat, z3 };

/// The architectures that Sapo builds proofs for, by their Zig names.
pub const Architecture = enum { x86_64, aarch64 };

/// The parts of Sapo that `add_proofs` uses: from Sapo's own build, or from a dependency on it.
const Parts = struct {
    /// Sapo's own build, whose build.zig.zon names the bundles.
    owner: *std.Build,
    module: *std.Build.Module,
    proof_root: std.Build.LazyPath,
    driver: *std.Build.Step.Compile,
    /// The parts of a name that narrow the proofs: the arguments after `--` of `zig build`
    /// (decision 37). Sapo's own examples take none, but the checks of the names.
    names: ?names.Names,
};

/// Adds a run of the Sapo driver over the proofs of `options.root_source_file`, and returns it.
/// The run fails when a proof does not give the result it expects. The arguments after `--` of
/// `zig build` narrow the proofs to those whose names hold one of them (decision 37).
pub fn add_proofs(b: *std.Build, dependency: *std.Build.Dependency, options: ProofOptions) *std.Build.Step.Run {
    return add_proofs_with(b, .{
        .owner = dependency.builder,
        .module = dependency.module("sapo"),
        .proof_root = dependency.path("src/root.zig"),
        .driver = dependency.artifact("sapo"),
        .names = names.of_build(b, dependency.artifact("sapo"), b.args),
    }, options);
}

/// Adds a run of the tests of `options.root_source_file`, built for the host in Debug, and
/// returns it. A replay test that a report printed runs there, and fails as the proof failed,
/// with Zig's own panic, until the code changes (decision 14). The arguments after `--` of
/// `zig build` are the filters of the tests, as for `add_proofs` (decisions 37 and 54).
pub fn add_replays(b: *std.Build, dependency: *std.Build.Dependency, options: ProofOptions) *std.Build.Step.Run {
    const filters = names.replay_filters(b.allocator, b.args orelse &.{});
    const run = b.addRunArtifact(replay_tests(b, dependency.module("sapo"), dependency.artifact("sapo"), options, filters));
    run.setName("sapo replay");
    return run;
}

fn replay_tests(
    b: *std.Build,
    module: *std.Build.Module,
    driver: *std.Build.Step.Compile,
    options: ProofOptions,
    filters: []const []const u8,
) *std.Build.Step.Compile {
    const copies = proof_imports.copies(b, options.imports, module);
    tables.add_shapes(b, module, options.root_source_file, copies);
    proof_open.open(b, driver, copies, options.private_imports);
    return b.addTest(.{ .filters = filters, .root_module = b.createModule(.{
        .root_source_file = options.root_source_file,
        .target = b.graph.host,
        .optimize = .Debug,
        .imports = with_sapo(b, copies, module),
    }) });
}

fn with_sapo(b: *std.Build, imports: []const std.Build.Module.Import, module: *std.Build.Module) []const std.Build.Module.Import {
    return std.mem.concat(b.allocator, std.Build.Module.Import, &.{
        imports,
        &.{.{ .name = "sapo", .module = module }},
    }) catch @panic("OOM");
}

fn add_proofs_with(b: *std.Build, parts: Parts, options: ProofOptions) *std.Build.Step.Run {
    const copies = proof_imports.copies(b, options.imports, parts.module);
    // The shapes step and the driver read the module folders of the project, so a report names
    // the project's files. Each opened copy holds the same lines, with the accessors after them.
    tables.add_shapes(b, parts.module, options.root_source_file, copies);
    const roots = proof_imports.graph_roots(b, copies, parts.module);
    proof_open.open(b, parts.driver, copies, options.private_imports);
    const cpu_arch: std.Target.Cpu.Arch = switch (options.architecture) {
        .x86_64 => .x86_64,
        .aarch64 => .aarch64,
    };
    const proofs = b.createModule(.{
        .root_source_file = options.root_source_file,
        .imports = with_sapo(b, copies, parts.module),
    });
    tables.add_refusals(b, parts.module, proofs, @tagName(options.architecture));
    const outputs = objects.add(b, parts.driver, parts.proof_root, cpu_arch, &.{
        .{ .name = "sapo", .module = parts.module },
        .{ .name = "proofs", .module = proofs },
    });

    const run = b.addRunArtifact(parts.driver);
    run.setName("sapo verify");
    run.has_side_effects = true;
    run.addArg("verify");
    run.addPrefixedFileArg("--c=", outputs.c);
    run.addPrefixedFileArg("--ir=", outputs.ir);
    run.addPrefixedDirectoryArg("--zig-lib=", .{ .cwd_relative = b.graph.zig_lib_directory.path orelse "." });
    // The driver's gcc runs this zig's zig cc on the C (decision 25).
    run.addArg(b.fmt("--zig={s}", .{b.graph.zig_exe}));
    run.addArg(b.fmt("--memory-slots={s}", .{settings.memory_slots_path(b)}));
    run.addPrefixedFileArg("--module=", options.root_source_file);
    run.addPrefixedFileArg("--module=", parts.proof_root);
    if (parts.module.root_source_file) |path| run.addPrefixedFileArg("--module=", path);
    for (roots) |path| run.addPrefixedFileArg("--module=", path);
    for (options.proofs) |name| run.addArg(b.fmt("--proof={s}", .{name}));
    if (parts.names) |given| names.add_run(b, given, outputs.c, options.root_source_file, options.proofs, run);
    programs.add(b, parts.owner, run, .{ .cbmc = options.cbmc, .kissat = options.kissat, .z3 = options.z3 });
    settings.add(b, run, options);
    _ = run.addPrefixedOutputDirectoryArg("--work=", "sapo");
    return run;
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
    module.addImport(tables.refusals_import, tables.refusals_module(b, driver, settings.memory_slots_path(b)));

    // Each step below is Sapo's own. A project that depends on Sapo stops here, before the lint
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
    // The tests start each program through the driver, as the driver does (decision 75).
    const test_programs = b.addOptions();
    test_programs.addOptionPath("driver", driver.getEmittedBin());
    driver_tests.root_module.addOptions("test_programs", test_programs);
    // The remainder's bodies, compiled natively, which a test holds to Zig's @rem (decision 45).
    driver_tests.root_module.addCSourceFile(.{ .file = b.addWriteFiles().add("sapo_remainder.c", rewrite_remainder.native_source) });
    test_step.dependOn(&b.addRunArtifact(driver_tests).step);
    // The refused proof files also read an opened module, for the refusals of its accessors
    // (decision 51).
    const text = b.createModule(.{ .root_source_file = b.path("examples/private_import/text.zig") });
    const opened = proof_imports.copies(b, &.{.{ .name = "text", .module = text }}, untabled);
    proof_open.open(b, driver, opened, &.{"text"});
    for (checks.refused_cases) |case| {
        const options = b.addOptions();
        options.addOption([]const u8, "case", case.name);
        const refused = b.addObject(.{ .name = b.fmt("refused_{s}", .{case.name}), .root_module = b.createModule(.{
            .root_source_file = b.path("src/sapo_refused_test.zig"),
            .target = b.graph.host,
            .imports = &.{
                .{ .name = "sapo", .module = untabled },
                .{ .name = "refused", .module = options.createModule() },
                opened[0],
            },
        }) });
        refused.expect_errors = .{ .contains = case.error_text };
        test_step.dependOn(&refused.step);
    }
    many_proofs.add(b, test_step, driver, settings.memory_slots_path(b));
    // The tests of this file and of build/: where the build takes CBMC, Kissat and Z3 from (decision 23).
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
    const parts: Parts = .{ .owner = b, .module = module, .proof_root = b.path("src/root.zig"), .driver = driver, .names = null };
    for (std.enums.values(Architecture)) |architecture| add_example_proofs(b, parts, examples_step, architecture);
    for (checks.replays) |replay| {
        const tests = replay_tests(b, module, driver, .{
            .root_source_file = b.path(replay.file),
            .imports = example_imports(b, replay.module),
            .private_imports = replay.private_imports,
        }, names.replay_filters(b.allocator, &.{checks.replay_part(b.allocator, replay)}));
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
        .x86_64 => "examples/assembly.zig:27:5: note: [assembly] inline assembly that Sapo cannot model\n",
        .aarch64 => "examples/assembly.zig:35:5: note: [assembly] inline assembly that Sapo cannot model\n",
    } });
    examples_step.dependOn(&assembly.step);
    // CBMC must model the `char` of the architecture that the proofs build for.
    const target = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/architecture.zig"), .architecture = architecture });
    target.addCheck(.{ .expect_stdout_match = "sapo: 2 of 2 proofs gave the result they expect\n" });
    examples_step.dependOn(&target.step);
    // The names of the command line narrow the proofs of each file, and a file whose proofs hold
    // none runs no CBMC (decision 37). Each run asks for the names, as each run of `add_proofs`
    // does, and the runs share one check.
    const named = add_proofs_with(b, with_names(b, parts), .{ .root_source_file = b.path("examples/basic.zig"), .architecture = architecture });
    named.addCheck(.{ .expect_stdout_match = "sapo: 3 of 3 proofs gave the result they expect\n" });
    examples_step.dependOn(&named.step);
    const unnamed = add_proofs_with(b, with_names(b, parts), .{ .root_source_file = b.path("examples/architecture.zig"), .architecture = architecture });
    unnamed.addCheck(.{ .expect_stdout_exact = "sapo: no proof of examples/architecture.zig matches midpoint\n" });
    examples_step.dependOn(&unnamed.step);
    // A part names a file by its stem, then a dot and a part of a proof's name (decision 54).
    var stem_parts = parts;
    stem_parts.names = names.make(b, parts.driver, &.{"basic.proof_midpoint"});
    const stem_named = add_proofs_with(b, stem_parts, .{ .root_source_file = b.path("examples/basic.zig"), .architecture = architecture });
    stem_named.addCheck(.{ .expect_stdout_match = "sapo: 3 of 3 proofs gave the result they expect\n" });
    const stem_unnamed = add_proofs_with(b, stem_parts, .{ .root_source_file = b.path("examples/architecture.zig"), .architecture = architecture });
    stem_unnamed.addCheck(.{ .expect_stdout_exact = "sapo: no proof of examples/architecture.zig matches basic.proof_midpoint\n" });
    examples_step.dependOn(&stem_named.step);
    examples_step.dependOn(&stem_unnamed.step);
    // The check of the names stops the build when a part matches only a proof that `.proofs`
    // leaves out. The step asks for the check alone.
    var refused_parts = parts;
    refused_parts.names = names.make(b, parts.driver, &.{"naive"});
    _ = add_proofs_with(b, refused_parts, .{ .root_source_file = b.path("examples/basic.zig"), .architecture = architecture, .proofs = &.{"proof_midpoint_stays_between"} });
    refused_parts.names.?.check.addCheck(.{ .expect_stderr_exact = "sapo: no proof of the build matches naive\n" });
    refused_parts.names.?.check.addCheck(.{ .expect_term = .{ .exited = 2 } });
    examples_step.dependOn(&refused_parts.names.?.check.step);
    // A file whose set proves nothing says so, after a line for the type with no rule (decision 62).
    const no_proofs = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/no_proofs.zig"), .architecture = architecture });
    no_proofs.addCheck(.{ .expect_stdout_exact = "sapo: automatic_Rectangle: skipped, since the type declares no sapo_invariant and no sapo_any, so its function takes no proof\n" });
    no_proofs.addCheck(.{ .expect_stderr_match = "sapo: the proof file declares no proof: " });
    no_proofs.addCheck(.{ .expect_term = .{ .exited = 2 } });
    examples_step.dependOn(&no_proofs.step);
    add_checked_examples(b, parts, examples_step, architecture, &checks.task_examples);
    add_checked_examples(b, parts, examples_step, architecture, &checks.feature_examples);
}

/// The import of `module`, built for its target in its mode, or no import.
fn example_imports(b: *std.Build, module: ?checks.ExampleModule) []const std.Build.Module.Import {
    const given = module orelse return &.{};
    return b.allocator.dupe(std.Build.Module.Import, &.{.{ .name = given.name, .module = example_module(b, given) }}) catch @panic("OOM");
}

/// The module of `given`, with the modules that it imports.
fn example_module(b: *std.Build, given: checks.ExampleModule) *std.Build.Module {
    const module = b.createModule(.{
        .root_source_file = b.path(given.file),
        .target = b.resolveTargetQuery(given.target),
        .optimize = given.optimize,
    });
    for (given.imports) |imported| module.addImport(imported.name, example_module(b, imported));
    return module;
}

/// `parts` with the names that the examples' runs by name take, from a call of `names.of_build`.
fn with_names(b: *std.Build, parts: Parts) Parts {
    var named = parts;
    named.names = names.of_build(b, parts.driver, &.{"midpoint"});
    return named;
}

/// Adds a run of the proofs of each file of `examples` to `examples_step`, with its checks.
fn add_checked_examples(b: *std.Build, parts: Parts, examples_step: *std.Build.Step, architecture: Architecture, examples: []const checks.CheckedExample) void {
    for (examples) |example| {
        const imports = example_imports(b, example.module);
        const options: ProofOptions = .{
            .root_source_file = b.path(example.file),
            .imports = imports,
            .private_imports = example.private_imports,
            .architecture = architecture,
            .coverage = example.coverage.len > 0,
            .sarif = example.sarif.len > 0,
        };
        const run = add_proofs_with(b, parts, options);
        if (options.sarif) {
            const written = b.addCheckFile(.{ .cwd_relative = settings.install_path(b, options, "sarif", "sarif") }, .{ .expected_matches = example.sarif });
            written.step.dependOn(&run.step);
            examples_step.dependOn(&written.step);
        }
        for (example.failures) |failure| run.addCheck(.{ .expect_stdout_match = failure });
        for (example.coverage) |line| run.addCheck(.{ .expect_stdout_match = line });
        const summary = b.fmt("sapo: {d} of {d} proofs gave the result they expect\n", .{ example.proofs - example.failed, example.proofs });
        run.addCheck(.{ .expect_stdout_match = summary });
        if (example.failed > 0) run.addCheck(.{ .expect_term = .{ .exited = 1 } });
        examples_step.dependOn(&run.step);
        if (example.cached.len == 0) continue;
        const again = add_proofs_with(b, parts, .{ .root_source_file = b.path(example.file), .imports = imports, .private_imports = example.private_imports, .architecture = architecture });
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
/// the threshold of CLAUDE.md, its count of the lines of each file, and its rule on
/// made-up words in names (decision 16).
fn add_lint_step(b: *std.Build, pepegrillo: *std.Build.Module) *std.Build.Step {
    const step = b.step("lint", "Score the cognitive complexity of each function, and count the lines of each file, and check the names");
    const complexity = b.addRunArtifact(tool(b, pepegrillo, "cognitive_complexity"));
    complexity.addArgs(&.{ "--max", cognitive_complexity_max });
    const file_length = b.addRunArtifact(tool(b, pepegrillo, "file_length"));
    const standard_terms = b.addRunArtifact(tool(b, pepegrillo, "standard_terms"));
    for ([_]*std.Build.Step.Run{ complexity, file_length, standard_terms }) |run| {
        // Zig keeps the packages of tools/bundle_check in its zig-pkg.
        run.addArgs(&.{ "--skip-directory", "zig-pkg" });
        run.addFileArg(b.path("build.zig"));
        for (source_directories) |directory| run.addDirectoryArg(b.path(directory));
        step.dependOn(&run.step);
    }
    return step;
}

/// The tests of `tools/file_length.zig`, which pin the limit and the files the rule reads, and of
/// `tools/standard_terms.zig`.
fn add_lint_tests(b: *std.Build, pepegrillo: *std.Build.Module) *std.Build.Step {
    const step = b.allocator.create(std.Build.Step) catch @panic("OOM");
    step.* = .init(.{ .id = .custom, .name = "lint tests", .owner = b });
    inline for (.{ "file_length", "standard_terms" }) |name| {
        const tests = b.addTest(.{ .name = name, .root_module = tool_module(b, pepegrillo, name) });
        step.dependOn(&b.addRunArtifact(tests).step);
    }
    return step;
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

test {
    _ = names;
    _ = programs;
    _ = proof_imports;
    _ = proof_open;
}
