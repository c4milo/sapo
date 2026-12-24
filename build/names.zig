//! The step of Sapo's build that checks the names of the command line (decision 37):
//! `zig build verify -- <part>` stops before any run of CBMC when a part matches no proof of any
//! proof file of the build. The step is one run of the driver, `sapo names`, which each run of
//! `add_proofs` in the build gives its C and its proof file to. A part matches a proof's name, or
//! the stem of its file, a dot and its name (decision 54).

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

/// Names of their own, with a check of their own, as a check of Sapo's own examples takes them.
pub fn make(b: *std.Build, driver: *std.Build.Step.Compile, parts: []const []const u8) Names {
    std.debug.assert(parts.len > 0);
    const check = b.addRunArtifact(driver);
    check.setName("sapo names");
    check.addArg("names");
    for (parts) |part| check.addArg(b.fmt("--name={s}", .{part}));
    return .{ .parts = parts, .check = check };
}

/// Gives the parts of `names` to `run`, a run of the driver over the C `c` of the proof file
/// `file`, and makes `run` wait for the check. The check reads the proofs of `c` that `proofs`, the
/// run's `.proofs`, selects, and the stem of `file`.
pub fn add_run(b: *std.Build, names: Names, c: std.Build.LazyPath, file: std.Build.LazyPath, proofs: []const []const u8, run: *std.Build.Step.Run) void {
    for (names.parts) |part| run.addArg(b.fmt("--name={s}", .{part}));
    names.check.addPrefixedFileArg("--c=", c);
    names.check.addPrefixedFileArg("--file=", file);
    for (proofs) |name| names.check.addArg(b.fmt("--proof={s}", .{name}));
    run.step.dependOn(&names.check.step);
}

/// The filters of Zig's test runner for the replay tests of `parts`. Zig matches a filter to a
/// test's whole name, `<stem>.test.replay <proof>`. So a part that holds a `.` between a stem and a
/// proof's name, which a proof's name never holds, takes `test.replay ` after its last `.`
/// (decision 54). Each other part stays as it is.
pub fn replay_filters(allocator: std.mem.Allocator, parts: []const []const u8) []const []const u8 {
    const filters = allocator.alloc([]const u8, parts.len) catch @panic("OOM");
    for (parts, filters) |part, *filter| {
        const dot = std.mem.lastIndexOfScalar(u8, part, '.') orelse {
            filter.* = part;
            continue;
        };
        filter.* = std.mem.concat(allocator, u8, &.{ part[0 .. dot + 1], replay_prefix, part[dot + 1 ..] }) catch @panic("OOM");
    }
    return filters;
}

/// What Zig's test runner writes between a file's stem and its `.` and the name of a replay test.
const replay_prefix = "test.replay ";

test "replay_filters writes a part of a stem and a name as Zig names the replay test" {
    const allocator = std.testing.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const filters = replay_filters(arena_state.allocator(), &.{ "midpoint", "wire_proofs", "wire_proofs.proof_enc", "proofs.", "a.b.proof_c" });
    try std.testing.expectEqualStrings("midpoint", filters[0]);
    try std.testing.expectEqualStrings("wire_proofs", filters[1]);
    try std.testing.expectEqualStrings("wire_proofs.test.replay proof_enc", filters[2]);
    try std.testing.expectEqualStrings("proofs.test.replay ", filters[3]);
    // A stem of a file name that holds a dot keeps it, since a proof's name holds none.
    try std.testing.expectEqualStrings("a.b.test.replay proof_c", filters[4]);
}
