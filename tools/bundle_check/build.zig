//! A project that depends on sapo as a user's project does, for `tools/bundle_check.sh`
//! (decision 23). Its options name no CBMC and no Kissat, so the build takes them from PATH, or
//! from the bundle of the host.

const std = @import("std");
const sapo = @import("sapo");

pub fn build(b: *std.Build) void {
    const verify = b.step("verify", "Prove the proofs of proofs.zig");
    const dependency = b.lazyDependency("sapo", .{}) orelse return;
    const run = sapo.add_proofs(b, dependency, .{ .root_source_file = b.path("proofs.zig") });
    verify.dependOn(&run.step);
}
