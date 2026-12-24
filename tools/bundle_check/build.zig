//! A project that depends on Sapo as the README's Install section says, for
//! `tools/bundle_check.sh` (decision 23). `build.zig.zon` names Sapo with `.lazy = true`, and the
//! README quotes `build` and `add_verify_step` as they are. Its options name no CBMC, no Kissat
//! and no Z3, so the build takes them from PATH, or from the bundle of the host.

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const codec = b.addModule("codec", .{
        .root_source_file = b.path("src/codec.zig"),
        .target = target,
        .optimize = optimize,
    });
    add_verify_step(b, codec);
}

/// `zig build verify`: the proofs of `src/codec_proofs.zig`, and the replay tests in that file.
fn add_verify_step(b: *std.Build, codec: *std.Build.Module) void {
    const verify = b.step("verify", "Prove the Sapo proofs");
    // Until Zig has fetched Sapo, each call gives null: Zig fetches it and runs `build` again.
    const sapo = b.lazyImport(@This(), "sapo") orelse return;
    const dependency = b.lazyDependency("sapo", .{}) orelse return;
    // The proofs build `codec` for the architecture that CBMC models, and the replay tests build
    // it for the host. Both build it in Debug, whatever target and mode it names (decision 48).
    const proofs: sapo.ProofOptions = .{
        .root_source_file = b.path("src/codec_proofs.zig"),
        .imports = &.{.{ .name = "codec", .module = codec }},
    };
    verify.dependOn(&sapo.add_proofs(b, dependency, proofs).step);
    verify.dependOn(&sapo.add_replays(b, dependency, proofs).step);
}
