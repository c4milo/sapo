//! The settings that `add_proofs` gives the driver, and the directories and the files that they name.

const std = @import("std");
const ProofOptions = @import("../build.zig").ProofOptions;
const parent_watch = @import("parent_watch.zig");

/// The directory of the slots of memory that the runs of every driver share (decision 20). Every
/// build of the user shares Zig's global cache, so every driver shares these slots.
pub fn memory_slots_path(b: *std.Build) []const u8 {
    return b.graph.global_cache_root.join(b.allocator, &.{ "sapo", "memory-slots" }) catch @panic("OOM");
}

/// The directory of the results that the driver keeps, in the project's Zig cache (decision 36).
fn results_path(b: *std.Build) []const u8 {
    return b.cache_root.join(b.allocator, &.{ "sapo", "results" }) catch @panic("OOM");
}

/// Gives `run` the settings of `options` that are not their default.
pub fn add(b: *std.Build, run: *std.Build.Step.Run, options: ProofOptions) void {
    // The driver ends with this build, and this build with its `zig` (decision 75).
    run.addArg("--stop-with-build");
    run.step.dependOn(parent_watch.add(b));
    if (options.object_bits) |bits| run.addArg(b.fmt("--object-bits={d}", .{bits}));
    if (options.timeout_seconds) |seconds| run.addArg(b.fmt("--timeout={d}", .{seconds}));
    if (options.solver) |solver| run.addArg(b.fmt("--solver={s}", .{@tagName(solver)}));
    if (options.jobs) |jobs| run.addArg(b.fmt("--jobs={d}", .{jobs}));
    if (options.memory_mib) |mib| run.addArg(b.fmt("--memory={d}", .{mib}));
    if (options.memory_total_mib) |mib| run.addArg(b.fmt("--memory-total={d}", .{mib}));
    if (options.cache) run.addArg(b.fmt("--cache={s}", .{results_path(b)}));
    if (options.undefined_reads) run.addArg("--undefined-reads");
    if (options.coverage) run.addArg(b.fmt("--coverage={s}", .{install_path(b, options, "coverage", "lcov")}));
    if (options.sarif) {
        run.addArg(b.fmt("--sarif={s}", .{install_path(b, options, "sarif", "sarif")}));
        run.addArg(b.fmt("--project={s}", .{b.pathFromRoot(".")}));
    }
}

/// The path of a file that the driver writes for the proofs of `options`:
/// `zig-out/<directory>/<proof file>.<architecture>.<extension>`.
pub fn install_path(b: *std.Build, options: ProofOptions, directory: []const u8, extension: []const u8) []const u8 {
    const stem = std.fs.path.stem(options.root_source_file.getDisplayName());
    return b.getInstallPath(.prefix, b.fmt("{s}/{s}.{t}.{s}", .{ directory, stem, options.architecture, extension }));
}
