//! Writes the line coverage of the proofs (decision 30). After each proof, the report gives a line
//! for each file, the count of its lines that some input reaches, and then each line that no input
//! reaches. After the last proof, the driver writes the lines of each proof to an LCOV file.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const coverage = @import("coverage.zig");
const report = @import("report.zig");

/// The files whose lines the report gives: each `.zig` file outside Zig's standard library and
/// outside sapo's own directory.
pub const Scope = struct {
    /// The directory of Zig's standard library.
    library: []const u8,
    /// The directory of sapo's library, which holds `sapo.zig`, or empty when the driver has none.
    sapo: []const u8,

    pub fn holds(scope: Scope, path: []const u8) bool {
        if (!std.mem.endsWith(u8, path, ".zig")) return false;
        return !under(path, scope.library) and !under(path, scope.sapo);
    }
};

/// The basename of the root file of sapo's library. Its directory holds each file of sapo that a
/// proof build reaches.
pub const sapo_root = "sapo.zig";

/// The directory of sapo's library: the directory of the module whose root is `sapo.zig`, or
/// empty when no module has that root.
pub fn sapo_directory(modules: []const []const u8) []const u8 {
    for (modules) |module| {
        if (!std.mem.eql(u8, std.fs.path.basename(module), sapo_root)) continue;
        return std.fs.path.dirname(module) orelse "";
    }
    return "";
}

/// Whether `path` is a file under `directory`, at any depth.
fn under(path: []const u8, directory: []const u8) bool {
    if (directory.len == 0 or !std.mem.startsWith(u8, path, directory)) return false;
    return path.len > directory.len and path[directory.len] == std.fs.path.sep;
}

/// The lines of the proof `name`, which the LCOV file holds.
pub const Proof = struct {
    name: []const u8,
    lines: []const coverage.Line,
};

/// The lines of `lines` whose file `scope` holds, copied into `arena`, so that they stay after the
/// arena of the proof's run goes.
pub fn in_scope(arena: Allocator, scope: Scope, lines: []const coverage.Line) Allocator.Error![]const coverage.Line {
    var kept: std.ArrayList(coverage.Line) = .empty;
    var path: []const u8 = "";
    for (lines) |line| {
        if (!scope.holds(line.path)) continue;
        if (!std.mem.eql(u8, path, line.path)) path = try arena.dupe(u8, line.path);
        try kept.append(arena, .{ .path = path, .line = line.line, .reached = line.reached });
    }
    return kept.items;
}

/// Writes the coverage of the proof `name`: for each file of `lines`, the count of the lines that
/// some input reaches, then each line that no input reaches. A run that gave no goals writes why.
pub fn write_proof(out: *Io.Writer, cwd: []const u8, name: []const u8, covered: coverage.Coverage, lines: []const coverage.Line) !void {
    if (!covered.complete) {
        const reason = if (covered.errors.len > 0) first_line(covered.errors[0]) else "CBMC gave no goals";
        try out.print("sapo: {s}: the run of coverage gave no result: {s}\n", .{ name, reason });
        return;
    }
    var start: usize = 0;
    while (start < lines.len) {
        const end = file_end(lines, start);
        try write_file(out, cwd, lines[start..end]);
        start = end;
    }
}

/// Writes the count of the reached lines of one file, then each line that no input reaches.
fn write_file(out: *Io.Writer, cwd: []const u8, lines: []const coverage.Line) !void {
    std.debug.assert(lines.len > 0);
    const path = report.shortened(cwd, lines[0].path);
    try out.print("{s}: {d} of {d} lines reached\n", .{ path, reached_count(lines), lines.len });
    for (lines) |line| {
        if (line.reached) continue;
        try out.print("{s}:{d}: note: [coverage] no input reaches this line\n", .{ path, line.line });
    }
}

/// Writes the coverage of the proof `name`, and keeps its lines in `covered` for the LCOV file.
/// The lines are copied into `arena`, since the arena of the proof's run goes once the report
/// holds it.
pub fn keep_proof(
    arena: Allocator,
    out: *Io.Writer,
    scope: Scope,
    cwd: []const u8,
    name: []const u8,
    covered: coverage.Coverage,
    proofs: *std.ArrayList(Proof),
) !void {
    const kept = try in_scope(arena, scope, covered.lines);
    try write_proof(out, cwd, name, covered, kept);
    try proofs.append(arena, .{ .name = name, .lines = kept });
}

/// Writes the LCOV file of the proofs' lines to `path`, and says so on `out`. False when the
/// driver cannot, after it wrote why on `errors`.
pub fn write_lcov_file(
    arena: Allocator,
    io: Io,
    out: *Io.Writer,
    errors: *Io.Writer,
    path: []const u8,
    proofs: []const Proof,
) !bool {
    var text: Io.Writer.Allocating = .init(arena);
    try write_lcov(&text.writer, proofs);
    const directory = std.fs.path.dirname(path) orelse ".";
    Io.Dir.cwd().createDirPath(io, directory) catch |failure| {
        try errors.print("sapo: cannot make the directory {s}: {s}\n", .{ directory, @errorName(failure) });
        return false;
    };
    Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text.written() }) catch |failure| {
        try errors.print("sapo: cannot write the coverage to {s}: {s}\n", .{ path, @errorName(failure) });
        return false;
    };
    try out.print("sapo: wrote the coverage to {s}\n", .{path});
    return true;
}

/// Writes the lines of each proof in LCOV's form: a record for each file of each proof, named by
/// the proof, with a count of 1 for each line that some input reaches and 0 for each other line.
pub fn write_lcov(out: *Io.Writer, proofs: []const Proof) !void {
    for (proofs) |proof| {
        var start: usize = 0;
        while (start < proof.lines.len) {
            const end = file_end(proof.lines, start);
            try write_record(out, proof.name, proof.lines[start..end]);
            start = end;
        }
    }
}

fn write_record(out: *Io.Writer, name: []const u8, lines: []const coverage.Line) !void {
    std.debug.assert(lines.len > 0);
    try out.print("TN:{s}\nSF:{s}\n", .{ name, lines[0].path });
    for (lines) |line| try out.print("DA:{d},{d}\n", .{ line.line, @intFromBool(line.reached) });
    try out.print("LF:{d}\nLH:{d}\nend_of_record\n", .{ lines.len, reached_count(lines) });
}

/// One past the last line of `lines` from `start` on that has the path of line `start`.
fn file_end(lines: []const coverage.Line, start: usize) usize {
    std.debug.assert(start < lines.len);
    var end = start + 1;
    while (end < lines.len and std.mem.eql(u8, lines[end].path, lines[start].path)) end += 1;
    return end;
}

fn reached_count(lines: []const coverage.Line) usize {
    var count: usize = 0;
    for (lines) |line| count += @intFromBool(line.reached);
    return count;
}

fn first_line(text: []const u8) []const u8 {
    const trimmed = std.mem.trim(u8, text, " \n");
    const end = std.mem.indexOfScalar(u8, trimmed, '\n') orelse trimmed.len;
    return trimmed[0..end];
}

// Tests.

const testing = std.testing;

const test_lines = [_]coverage.Line{
    .{ .path = "/lib/std/mem.zig", .line = 4, .reached = true },
    .{ .path = "/w/a.zig", .line = 3, .reached = true },
    .{ .path = "/w/p.zig", .line = 16, .reached = true },
    .{ .path = "/w/p.zig", .line = 17, .reached = false },
    .{ .path = "/w/p.zig", .line = 18, .reached = true },
    .{ .path = "/w/proofs.sapo.c", .line = 9, .reached = false },
    .{ .path = "/w/sapo/src/root.zig", .line = 12, .reached = false },
    .{ .path = "/w/sapo/src/sapo.zig", .line = 30, .reached = true },
};

const test_scope: Scope = .{ .library = "/lib/std", .sapo = "/w/sapo/src" };

test "in_scope keeps the .zig files outside the standard library and sapo" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const kept = try in_scope(arena_state.allocator(), test_scope, &test_lines);
    try testing.expectEqual(4, kept.len);
    try testing.expectEqualStrings("/w/a.zig", kept[0].path);
    try testing.expectEqualStrings("/w/p.zig", kept[3].path);
    try testing.expect(!test_scope.holds("/w/sapo/src/driver/main.zig"));
    try testing.expect(test_scope.holds("/w/sapo/srcs/x.zig"));
    try testing.expect(test_scope.holds("/lib/stdx/x.zig"));
    try testing.expect((Scope{ .library = "/lib/std", .sapo = "" }).holds("/w/sapo/src/sapo.zig"));
}

test "write_proof gives the count of each file, then each line that no input reaches" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const kept = try in_scope(arena_state.allocator(), test_scope, &test_lines);
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_proof(&out, "/w", "proof_a", .{ .lines = &test_lines, .errors = &.{}, .complete = true }, kept);
    try testing.expectEqualStrings(
        \\a.zig: 1 of 1 lines reached
        \\p.zig: 2 of 3 lines reached
        \\p.zig:17: note: [coverage] no input reaches this line
        \\
    , out.buffered());
}

test "write_proof says why a run of coverage gave no result" {
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_proof(&out, "/w", "proof_a", .{ .lines = &.{}, .errors = &.{"no result before the time limit\nmore"}, .complete = false }, &.{});
    try write_proof(&out, "/w", "proof_b", .{ .lines = &.{}, .errors = &.{}, .complete = false }, &.{});
    try testing.expectEqualStrings(
        \\sapo: proof_a: the run of coverage gave no result: no result before the time limit
        \\sapo: proof_b: the run of coverage gave no result: CBMC gave no goals
        \\
    , out.buffered());
}

test "write_lcov writes a record for each file of each proof" {
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_lcov(&out, &.{
        .{ .name = "proof_a", .lines = test_lines[1..5] },
        .{ .name = "proof_b", .lines = &.{} },
    });
    try testing.expectEqualStrings(
        \\TN:proof_a
        \\SF:/w/a.zig
        \\DA:3,1
        \\LF:1
        \\LH:1
        \\end_of_record
        \\TN:proof_a
        \\SF:/w/p.zig
        \\DA:16,1
        \\DA:17,0
        \\DA:18,1
        \\LF:3
        \\LH:2
        \\end_of_record
        \\
    , out.buffered());
}

test "sapo_directory gives the directory of the module whose root is sapo.zig" {
    try testing.expectEqualStrings("/s/src", sapo_directory(&.{ "/w/proofs.zig", "/s/src/root.zig", "/s/src/sapo.zig" }));
    try testing.expectEqualStrings("", sapo_directory(&.{"/w/proofs.zig"}));
}

test "write_lcov_file makes the file's directory, writes the file, and says where" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const path = try std.fs.path.join(arena, &.{ root, "coverage", "p.lcov" });
    var out_buffer: [512]u8 = undefined;
    var errors_buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    try testing.expect(try write_lcov_file(arena, testing.io, &out, &errors, path, &.{.{ .name = "proof_a", .lines = test_lines[1..2] }}));
    const text = try tmp.dir.readFileAlloc(testing.io, "coverage/p.lcov", arena, .limited(1024));
    try testing.expectEqualStrings("TN:proof_a\nSF:/w/a.zig\nDA:3,1\nLF:1\nLH:1\nend_of_record\n", text);
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "sapo: wrote the coverage to {s}\n", .{path}), out.buffered());
    // A directory that a file holds the name of cannot be made.
    const blocked = try std.fs.path.join(arena, &.{ root, "coverage", "p.lcov", "q.lcov" });
    try testing.expect(!try write_lcov_file(arena, testing.io, &out, &errors, blocked, &.{}));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: cannot make the directory ");
}

test "keep_proof writes the coverage of a proof, and keeps its lines in scope" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var proofs: std.ArrayList(Proof) = .empty;
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try keep_proof(arena_state.allocator(), &out, test_scope, "/w", "proof_a", .{ .lines = &test_lines, .errors = &.{}, .complete = true }, &proofs);
    try testing.expectEqual(1, proofs.items.len);
    try testing.expectEqualStrings("proof_a", proofs.items[0].name);
    try testing.expectEqual(4, proofs.items[0].lines.len);
    try testing.expectStringStartsWith(out.buffered(), "a.zig: 1 of 1 lines reached\n");
}
