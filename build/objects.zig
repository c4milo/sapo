//! The two compiles of a proof file: to C, which CBMC reads, and to LLVM IR, which holds the safety
//! checks that the C leaves out (decision 63).

const std = @import("std");

/// The proofs in C, and in LLVM IR.
pub const Outputs = struct { c: std.Build.LazyPath, ir: std.Build.LazyPath };

/// Compiles `proof_root`, which imports `imports`, for `cpu_arch` in Debug.
pub fn add(b: *std.Build, driver: *std.Build.Step.Compile, proof_root: std.Build.LazyPath, cpu_arch: std.Target.Cpu.Arch, imports: []const std.Build.Module.Import) Outputs {
    const c = b.addObject(.{ .name = "proofs", .root_module = root_module(b, proof_root, cpu_arch, .c, imports) });
    const ir = b.addObject(.{
        .name = "proofs",
        .use_llvm = true,
        .zig_lib_dir = zig_lib(b, driver),
        .root_module = root_module(b, proof_root, cpu_arch, null, imports),
    });
    return .{ .c = c.getEmittedBin(), .ir = ir.getEmittedLlvmIr() };
}

fn root_module(b: *std.Build, proof_root: std.Build.LazyPath, cpu_arch: std.Target.Cpu.Arch, format: ?std.Target.ObjectFormat, imports: []const std.Build.Module.Import) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = proof_root,
        .target = b.resolveTargetQuery(.{ .cpu_arch = cpu_arch, .os_tag = .freestanding, .abi = .none, .ofmt = format }),
        .optimize = .Debug,
        .imports = imports,
    });
}

/// The library that the compile to LLVM IR reads, which `sapo zig-lib` writes. Code that asks for
/// its backend gets the C backend's name there, so the two compiles hold the same code.
fn zig_lib(b: *std.Build, driver: *std.Build.Step.Compile) std.Build.LazyPath {
    const library = b.graph.zig_lib_directory.path orelse ".";
    const run = b.addRunArtifact(driver);
    run.setName("sapo zig-lib");
    run.addArg("zig-lib");
    run.addArg(b.fmt("--zig-lib={s}", .{library}));
    // The rest of the output is links, so this file alone makes the step run again.
    run.addFileInput(.{ .cwd_relative = b.pathJoin(&.{ library, "std", "builtin.zig" }) });
    return run.addPrefixedOutputDirectoryArg("--output=", "zig_lib");
}
