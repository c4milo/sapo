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

fn add_proofs_with(b: *std.Build, parts: Parts, options: ProofOptions) *std.Build.Step.Run {
    const cpu_arch: std.Target.Cpu.Arch = switch (options.architecture) {
        .x86_64 => .x86_64,
        .aarch64 => .aarch64,
    };
    const c_target = b.resolveTargetQuery(.{ .cpu_arch = cpu_arch, .os_tag = .freestanding, .abi = .none, .ofmt = .c });
    const proofs = b.createModule(.{
        .root_source_file = options.root_source_file,
        .imports = with_sapo(b, options.imports, parts.module),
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
    // The driver's gcc runs this zig's zig cc on the C (decision 25).
    run.addArg(b.fmt("--zig={s}", .{b.graph.zig_exe}));
    // Every build of the user shares Zig's global cache, so every driver shares these slots.
    const slots = b.graph.global_cache_root.join(b.allocator, &.{ "sapo", "memory-slots" }) catch @panic("OOM");
    run.addArg(b.fmt("--memory-slots={s}", .{slots}));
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

/// The proof files of `src/sapo_refused_test.zig`, and the error that sapo gives each one.
const refused_cases = [_]struct { name: []const u8, error_text: []const u8 }{
    .{ .name = "memory_zero", .error_text = "sapo: proof proof_a sets .memory_mib to 0; give it the MiB that CBMC may hold, or null" },
    .{ .name = "proofs_and_file", .error_text = "sapo: the proof file declares proof_a outside pub const proofs; keep each proof of the file in the struct" },
    .{ .name = "proofs_not_struct", .error_text = "sapo: pub const proofs of the proof file must be a struct of proofs" },
    .{ .name = "proofs_not_struct_type", .error_text = "sapo: pub const proofs of the proof file must be a struct of proofs" },
    .{ .name = "stub_twice", .error_text = "sapo: proof proof_a stubs one function twice" },
    .{ .name = "contract_unchecked", .error_text = "sapo: proof proof_a stubs a contract that no proof of the file checks; give the proof that calls its check the option .contract" },
    .{ .name = "spec_empty", .error_text = "sapo.Contract: the spec declares no clause; declare pub fn requires, ensures, modifies or old" },
    .{ .name = "spec_other", .error_text = "sapo.Contract: the spec declares require; a spec declares only requires, ensures, modifies and old" },
    .{ .name = "stub_inline", .error_text = "sapo: a stub replaces a function with Zig's calling convention" },
    .{ .name = "object_bits_zero", .error_text = "sapo: proof proof_a sets .object_bits to 0; CBMC takes 1 to 63" },
    .{ .name = "invariants_many", .error_text = "sapo: proof proof_a has more than 16 loop invariants" },
    .{ .name = "invariant_values", .error_text = "sapo: the holds of a loop invariant takes 2 values, and .values names 3" },
    .{ .name = "invariant_not_bool", .error_text = "sapo: the holds of a loop invariant gives a bool" },
    .{ .name = "invariant_name", .error_text = "sapo: .values of a loop invariant names 'the index', which is not a Zig identifier" },
    .{ .name = "invariant_name_twice", .error_text = "sapo: .values of a loop invariant names index twice" },
    .{ .name = "invariant_modifies_many", .error_text = "sapo: .modifies of a loop invariant names more than 16 values" },
    .{ .name = "contract_old_without_ensures", .error_text = "sapo.Contract: old gives a value to ensures, and the spec declares no ensures" },
    .{ .name = "contract_old_type", .error_text = "sapo.Contract: ensures takes the value of old after the result, a u32" },
    .{ .name = "contract_place_const", .error_text = "sapo.Contract: a place of modifies is a mutable pointer or slice, not a *const u32" },
    .{ .name = "contract_places_not_tuple", .error_text = "sapo.Contract: modifies gives a tuple of pointers and slices, not a *u32" },
    .{ .name = "contract_places_many", .error_text = "sapo.Contract: modifies gives more than 16 places" },
    .{ .name = "contract_clause_parameters", .error_text = "sapo.Contract: modifies of the spec has 0 parameters, and must have 1" },
    .{ .name = "contract_requires_not_bool", .error_text = "sapo.Contract: requires of the spec gives a bool" },
};

/// CLAUDE.md, Conventions: the cognitive-complexity threshold. Never raised: a function over it is
/// split.
const cognitive_complexity_max = "15";

/// Each directory that `zig build lint` scores and `zig build test` formats, with build.zig.
const source_directories = [_][]const u8{ "src", "examples", "tools" };

/// The examples of common tasks, as the README's table lists them. Each names the line of each
/// failure that a proof with `.should_fail` expects, so that a proof that fails at another check
/// fails the step, and the count of the file's proofs.
const task_examples = [_]struct { file: []const u8, proofs: u32, failures: []const []const u8 }{
    .{ .file = "examples/bounds.zig", .proofs = 6, .failures = &.{
        "examples/bounds.zig:14:19: note: [integer_overflow] integer overflow\n",
        "examples/bounds.zig:68:16: note: [assert] the check agrees with the wide sum\n",
        "examples/bounds.zig:116:16: note: [assert] the total holds each record\n",
    } },
    .{ .file = "examples/align.zig", .proofs = 4, .failures = &.{
        "examples/align.zig:21:21: note: [integer_overflow] integer overflow\n",
        "examples/align.zig:27:21: note: [assert] assertion failed\n",
    } },
    .{ .file = "examples/parse_integer.zig", .proofs = 3, .failures = &.{
        "examples/parse_integer.zig:88:16: note: [assert] the parser agrees with the reference\n",
    } },
    .{ .file = "examples/varint.zig", .proofs = 3, .failures = &.{
        "examples/varint.zig:92:16: note: [assert] the value has no longer form\n",
    } },
    .{ .file = "examples/binary_search.zig", .proofs = 2, .failures = &.{
        "examples/binary_search.zig:34: note: [unwind] a loop here can run more times than the proof's .unwind allows\n",
    } },
    .{ .file = "examples/ring_buffer.zig", .proofs = 2, .failures = &.{
        "examples/ring_buffer.zig:76:24: note: [assert] the ring refuses a push when the model does\n",
    } },
    .{ .file = "examples/constant_time.zig", .proofs = 2, .failures = &.{
        "examples/constant_time.zig:55:16: note: [assert] the comparison agrees with std.mem.eql\n",
    } },
    .{ .file = "examples/state_machine.zig", .proofs = 2, .failures = &.{
        "examples/state_machine.zig:64:24: note: [assert] data comes only after the handshake\n",
    } },
};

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

    // Each step below is sapo's own. A project that depends on sapo stops here, before the lint
    // asks for pepegrillo.
    if (b.pkg_hash.len != 0) return;

    const test_step = b.step("test", "Run the lint, the unit tests and the format check");
    if (b.lazyDependency("pepegrillo", .{})) |pepegrillo| {
        test_step.dependOn(add_lint_step(b, pepegrillo.module("pepegrillo")));
        test_step.dependOn(add_lint_tests(b, pepegrillo.module("pepegrillo")));
    }
    const library_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/sapo.zig"),
        .target = b.graph.host,
    }) });
    test_step.dependOn(&b.addRunArtifact(library_tests).step);
    const driver_tests = b.addTest(.{ .root_module = b.createModule(.{
        .root_source_file = b.path("src/driver/main.zig"),
        .target = b.graph.host,
        .imports = &.{.{ .name = "stdx", .module = stdx }},
    }) });
    test_step.dependOn(&b.addRunArtifact(driver_tests).step);
    for (refused_cases) |case| {
        const options = b.addOptions();
        options.addOption([]const u8, "case", case.name);
        const refused = b.addObject(.{ .name = b.fmt("refused_{s}", .{case.name}), .root_module = b.createModule(.{
            .root_source_file = b.path("src/sapo_refused_test.zig"),
            .target = b.graph.host,
            .imports = &.{
                .{ .name = "sapo", .module = module },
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
    for ([_][]const u8{ "examples/basic.zig", "examples/replay.zig" }) |example| {
        const run = add_proofs_with(b, parts, .{ .root_source_file = b.path(example), .architecture = architecture });
        examples_step.dependOn(&run.step);
    }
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
    add_task_examples(b, parts, examples_step, architecture);
    // The report must put a failed clause of a contract outside sapo's contract code, and a write
    // that modifies does not name at its Zig line.
    const contract = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/contract.zig"), .architecture = architecture });
    contract.addCheck(.{ .expect_stdout_match = "examples/contract.zig:39: note: [requires] the arguments meet the requires of the contract\n" });
    contract.addCheck(.{ .expect_stdout_match = "examples/contract.zig:111: note: [ensures] the result meets the ensures of the contract\n" });
    contract.addCheck(.{ .expect_stdout_match = "examples/contract.zig:188: note: [modifies] the code writes memory that modifies does not name\n" });
    contract.addCheck(.{ .expect_stdout_match = "examples/contract.zig:245: note: [modifies] the code writes memory that modifies does not name\n" });
    contract.addCheck(.{ .expect_stdout_match = "examples/contract.zig:187: note: [contract] the proof calls the function under its contract more than once; check one call in each proof\n" });
    contract.addCheck(.{ .expect_stdout_match = "sapo: 18 of 18 proofs gave the result they expect\n" });
    examples_step.dependOn(&contract.step);
    // The report names a failed loop invariant and a write outside .modifies at their Zig lines.
    const loop_invariant = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/loop_invariant.zig"), .architecture = architecture });
    loop_invariant.addCheck(.{ .expect_stdout_match = "examples/loop_invariant.zig:15:15: note: [integer_overflow] integer overflow\n" });
    loop_invariant.addCheck(.{ .expect_stdout_match = "examples/loop_invariant.zig:14: note: [invariant] a pass of the loop breaks the loop invariant\n" });
    loop_invariant.addCheck(.{ .expect_stdout_match = "examples/loop_invariant.zig:91: note: [modifies] the code writes memory that modifies does not name\n" });
    loop_invariant.addCheck(.{ .expect_stdout_match = "sapo: 7 of 7 proofs gave the result they expect\n" });
    examples_step.dependOn(&loop_invariant.step);
    // A proof in the struct `proofs` reaches a private function, and the report names its line.
    const private = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/private.zig"), .architecture = architecture });
    private.addCheck(.{ .expect_stdout_match = "examples/private.zig:17:14: note: [integer_overflow] integer overflow\n" });
    private.addCheck(.{ .expect_stdout_match = "    in sum_narrow at examples/private.zig:17\n" });
    private.addCheck(.{ .expect_stdout_match = "sapo: 2 of 2 proofs gave the result they expect\n" });
    examples_step.dependOn(&private.step);
    // A proof that allocates reaches the builtins of zig.h for an address (decision 27). A copy
    // between two objects passes Zig's check of an overlap, and one inside an object fails it
    // (decision 28).
    const memory = add_proofs_with(b, parts, .{ .root_source_file = b.path("examples/memory.zig"), .architecture = architecture });
    memory.addCheck(.{ .expect_stdout_match = "examples/memory.zig:71:35: note: [memcpy_alias] @memcpy arguments alias\n" });
    memory.addCheck(.{ .expect_stdout_match = "sapo: 7 of 7 proofs gave the result they expect\n" });
    examples_step.dependOn(&memory.step);
}

/// Adds a run of the proofs of each file of `task_examples` to `examples_step`, with its checks.
fn add_task_examples(b: *std.Build, parts: Parts, examples_step: *std.Build.Step, architecture: Architecture) void {
    for (task_examples) |example| {
        const run = add_proofs_with(b, parts, .{ .root_source_file = b.path(example.file), .architecture = architecture });
        for (example.failures) |failure| run.addCheck(.{ .expect_stdout_match = failure });
        const summary = b.fmt("sapo: {d} of {d} proofs gave the result they expect\n", .{ example.proofs, example.proofs });
        run.addCheck(.{ .expect_stdout_match = summary });
        examples_step.dependOn(&run.step);
    }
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
