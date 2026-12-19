//! The step of sapo's build that checks the names of the command line (decision 37):
//! `zig build verify -- <part>` stops before any run of CBMC when a part matches no proof of any
//! proof file of the build. The step is one run of the driver, `sapo names`, which each run of
//! `add_proofs` in the build gives its C to.

const std = @import("std");

/// The parts of a name that narrow the proofs of a run, and the step that checks them.
pub const Names = struct {
    parts: []const []const u8,
    check: *std.Build.Step.Run,
};

/// The names of each build that takes names, by the build. Each run of `add_proofs` in a build
/// takes the same names, the arguments after `--` of `zig build`, so the first run makes them.
var builds: std.AutoArrayHashMapUnmanaged(*std.Build, Names) = .empty;

/// The names of `b`, or null when `given` holds none. `add_proofs` gives `b.args`, and each call
/// for one build gives the same parts and takes one check.
pub fn of_build(b: *std.Build, driver: *std.Build.Step.Compile, given: ?[]const []const u8) ?Names {
    const parts = given orelse return null;
    if (parts.len == 0) return null;
    const entry = builds.getOrPut(b.allocator, b) catch @panic("OOM");
    if (!entry.found_existing) entry.value_ptr.* = make(b, driver, parts);
    return entry.value_ptr.*;
}

/// Names of their own, with a check of their own, as a check of sapo's own examples takes them.
pub fn make(b: *std.Build, driver: *std.Build.Step.Compile, parts: []const []const u8) Names {
    std.debug.assert(parts.len > 0);
    const check = b.addRunArtifact(driver);
    check.setName("sapo names");
    check.addArg("names");
    for (parts) |part| check.addArg(b.fmt("--name={s}", .{part}));
    return .{ .parts = parts, .check = check };
}

/// Gives the parts of `names` to `run`, a run of the driver over the C `c`, and makes `run` wait
/// for the check. The check reads the proofs of `c` that `proofs`, the run's `.proofs`, selects.
pub fn add_run(b: *std.Build, names: Names, c: std.Build.LazyPath, proofs: []const []const u8, run: *std.Build.Step.Run) void {
    for (names.parts) |part| run.addArg(b.fmt("--name={s}", .{part}));
    names.check.addPrefixedFileArg("--c=", c);
    for (proofs) |name| names.check.addArg(b.fmt("--proof={s}", .{name}));
    run.step.dependOn(&names.check.step);
}
