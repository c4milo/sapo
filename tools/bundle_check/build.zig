//! A project that depends on sapo as the README's Install section says, for
//! `tools/bundle_check.sh` (decision 23). `build.zig.zon` names sapo with `.lazy = true`, and the
//! README quotes `add_verify_step` as it is. Its options name no CBMC and no Kissat, so the build
//! takes them from PATH, or from the bundle of the host.

const std = @import("std");

pub fn build(b: *std.Build) void {
    add_verify_step(b);
}

/// `zig build verify`: the proofs of `src/codec_proofs.zig`, and the replay tests in that file.
fn add_verify_step(b: *std.Build) void {
    const verify = b.step("verify", "Prove the sapo proofs");
    // Until Zig has fetched sapo, each call gives null: Zig fetches it and runs `build` again.
    const sapo = b.lazyImport(@This(), "sapo") orelse return;
    const dependency = b.lazyDependency("sapo", .{}) orelse return;
    // A module that a proof file imports names no target: it takes the target of the module that
    // imports it, which is C for the proofs and the host for the replay tests.
    const codec = b.createModule(.{ .root_source_file = b.path("src/codec.zig") });
    const proofs: sapo.ProofOptions = .{
        .root_source_file = b.path("src/codec_proofs.zig"),
        .imports = &.{.{ .name = "codec", .module = codec }},
    };
    verify.dependOn(&sapo.add_proofs(b, dependency, proofs).step);
    verify.dependOn(&sapo.add_replays(b, dependency, proofs).step);
}
