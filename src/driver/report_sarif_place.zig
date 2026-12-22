//! Where a SARIF result points (decision 61). GitHub marks a line of a file that the repository
//! holds, and needs a path from the root of the repository and the end of the line. So a check in
//! Zig's standard library, or in a package, points to the innermost call in a file of the project.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const locate = @import("locate.zig");
const Locator = locate.Locator;
const manifest = @import("manifest.zig");
const report_place = @import("report_place.zig");
const Place = report_place.Place;
const sarif = @import("sarif.zig");

pub const Places = struct {
    arena: Allocator,
    locator: *Locator,
    /// The directory of the build, whose files a result can point to.
    project: []const u8,
    /// The root of the repository that holds the project, which each path starts from.
    repository: []const u8,
    /// The proof file, which holds the line of each proof.
    proof_file: []const u8,

    /// Each path is absolute, or starts at `cwd`, which is absolute.
    pub fn init(arena: Allocator, io: Io, locator: *Locator, cwd: []const u8, project: []const u8, proof_file: []const u8) !Places {
        const root = try std.fs.path.resolve(arena, &.{ cwd, project });
        return .{
            .arena = arena,
            .locator = locator,
            .project = root,
            .repository = try repository_of(arena, io, root),
            .proof_file = try std.fs.path.resolve(arena, &.{ cwd, proof_file }),
        };
    }

    /// The place of `property` in the project: its place in the text report, or the innermost call
    /// in a file of the project, or else the line of the proof.
    pub fn of_property(places: Places, proof: manifest.Proof, property: cbmc.Property) !Place {
        const place = try report_place.place_of(places.locator, property);
        if (places.holds(place)) return place;
        var buffer: [report_place.calls_max]report_place.Call = undefined;
        const calls = report_place.active_calls(property.trace, &buffer);
        // The calls outside the function of an automatic proof are sapo's own.
        const first = report_place.first_call(property.trace);
        var index = calls.len;
        while (index > first + 1) {
            index -= 1;
            const call: Place = .{ .path = calls[index].path, .line = calls[index].line, .column = 0 };
            if (places.holds(call)) return call;
        }
        return places.of_proof(proof);
    }

    /// The line of `proof` in the proof file: of its function, or of the set of an automatic
    /// proof. A proof file that takes its proofs from another file gives line 1.
    pub fn of_proof(places: Places, proof: manifest.Proof) !Place {
        const name = if (proof.automatic_set.len > 0) proof.automatic_set else proof.name;
        const names = [_][]const u8{ proof.namespace, name };
        const line = try places.locator.declaration_line(places.proof_file, if (proof.namespace.len == 0) names[1..] else &names);
        return .{ .path = places.proof_file, .line = line orelse 1, .column = 0 };
    }

    /// Whether `place` is a line of a Zig file of the project.
    pub fn holds(places: Places, place: Place) bool {
        return place.line > 0 and std.mem.endsWith(u8, place.path, ".zig") and path_inside(places.project, place.path) != null;
    }

    /// `place` as a location of SARIF, from its column to the end of its line. A place with no
    /// column takes the whole line. A file outside the repository gets a `file:` URI.
    pub fn location(places: Places, place: Place, message: ?sarif.Message) !sarif.Location {
        const inside = path_inside(places.repository, place.path);
        var uri: Io.Writer.Allocating = .init(places.arena);
        if (inside == null) try uri.writer.writeAll("file://");
        try std.Uri.Component.percentEncode(&uri.writer, inside orelse place.path, is_path_byte);
        const text = try places.line_of(place);
        const start = characters(text[0..@min(place.column -| 1, text.len)]) + 1;
        return .{
            .physicalLocation = .{
                .artifactLocation = .{ .uri = uri.written() },
                .region = .{ .startLine = place.line, .startColumn = start, .endLine = place.line, .endColumn = @max(start, characters(text)) + 1 },
            },
            .message = message,
        };
    }

    /// The text of the line of `place`, or none when the driver cannot read the file.
    fn line_of(places: Places, place: Place) ![]const u8 {
        // The locator keeps the path, and the driver frees the results of CBMC after each proof.
        const source = try places.locator.source_of(try places.arena.dupe(u8, place.path)) orelse return "";
        var lines = std.mem.splitScalar(u8, source.tree.source, '\n');
        for (1..place.line) |_| _ = lines.next() orelse return "";
        return std.mem.trimEnd(u8, lines.next() orelse "", "\r");
    }
};

/// The nearest directory that holds `project` and a `.git`, or `project` when there is none.
fn repository_of(arena: Allocator, io: Io, project: []const u8) ![]const u8 {
    var directory: ?[]const u8 = project;
    while (directory) |path| : (directory = std.fs.path.dirname(path)) {
        Io.Dir.cwd().access(io, try std.fs.path.join(arena, &.{ path, ".git" }), .{}) catch continue;
        return path;
    }
    return project;
}

/// `path` from `directory`, or null when it is outside, or inside a folder of built files or of
/// fetched packages, which no repository holds.
fn path_inside(directory: []const u8, path: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, path, directory)) return null;
    const rest = path[directory.len..];
    if (rest.len < 2 or rest[0] != std.fs.path.sep) return null;
    var folders = std.mem.splitScalar(u8, std.fs.path.dirname(rest[1..]) orelse "", std.fs.path.sep);
    while (folders.next()) |folder| {
        if (std.mem.startsWith(u8, folder, ".") or locate.is_skipped_directory(folder)) return null;
    }
    return rest[1..];
}

/// Whether a path of a URI holds `byte` as it is (RFC 3986 §3.3).
fn is_path_byte(byte: u8) bool {
    return switch (byte) {
        'a'...'z', 'A'...'Z', '0'...'9', '/', '-', '.', '_', '~' => true,
        else => false,
    };
}

/// The characters of `text`, which the columns of the file count. Text that is not UTF-8 counts
/// its bytes.
fn characters(text: []const u8) u32 {
    return @intCast(std.unicode.utf8CountCodepoints(text) catch text.len);
}

const testing = std.testing;

/// A repository with one project in a folder of it, and the places of the project.
const TestTree = struct {
    arena_state: std.heap.ArenaAllocator,
    tmp: testing.TmpDir,
    locator: Locator,
    root: []const u8,

    const proof_text = "// é\n\npub const proofs = struct {\n    pub const set = automatic();\n\n    pub fn proof_a() void {}\n    pub fn proof_ab() void {}\n};\n";

    fn init(tree: *TestTree) !void {
        tree.arena_state = .init(testing.allocator);
        tree.tmp = testing.tmpDir(.{});
        const arena = tree.arena_state.allocator();
        try tree.tmp.dir.createDirPath(testing.io, "a b/src");
        try tree.tmp.dir.createDirPath(testing.io, ".git");
        try tree.tmp.dir.writeFile(testing.io, .{ .sub_path = "a b/src/p.zig", .data = proof_text });
        try tree.tmp.dir.writeFile(testing.io, .{ .sub_path = "a b/src/q.zig", .data = "const é = \"éé\"; f();\r\n" });
        tree.root = try tree.tmp.dir.realPathFileAlloc(testing.io, ".", arena);
        tree.locator = try .init(arena, testing.io, &.{});
    }

    fn deinit(tree: *TestTree) void {
        tree.tmp.cleanup();
        tree.arena_state.deinit();
    }

    fn places(tree: *TestTree) !Places {
        return .init(tree.arena_state.allocator(), testing.io, &tree.locator, tree.root, "a b", "a b/src/p.zig");
    }

    fn path(tree: *TestTree, relative: []const u8) ![]const u8 {
        return std.fs.path.join(tree.arena_state.allocator(), &.{ tree.root, relative });
    }
};

fn expect_region(expected: [4]u32, location: sarif.Location) !void {
    const region = location.physicalLocation.region;
    try testing.expectEqual(expected, .{ region.startLine, region.startColumn, region.endLine, region.endColumn });
}

test "location gives a path from the repository, and a region in characters to the end of the line" {
    var tree: TestTree = undefined;
    try tree.init();
    defer tree.deinit();
    const places = try tree.places();
    const path = try tree.path("a b/src/q.zig");
    // The f is at byte 20 of the line, and at its character 17. The line ends with a carriage return.
    const called = try places.location(.{ .path = path, .line = 1, .column = 20 }, .{ .text = "m" });
    try testing.expectEqualStrings("a%20b/src/q.zig", called.physicalLocation.artifactLocation.uri);
    try testing.expectEqualStrings("m", called.message.?.text);
    try expect_region(.{ 1, 17, 1, 21 }, called);
    try expect_region(.{ 1, 1, 1, 21 }, try places.location(.{ .path = path, .line = 1, .column = 0 }, null));
    // A line that is empty, past the end or in a file that the driver cannot read has one character.
    try expect_region(.{ 2, 1, 2, 2 }, try places.location(.{ .path = path, .line = 2, .column = 0 }, null));
    try expect_region(.{ 9, 1, 9, 2 }, try places.location(.{ .path = path, .line = 9, .column = 0 }, null));
    const outside = try places.location(.{ .path = "/no such/std/mem.zig", .line = 3, .column = 5 }, null);
    try testing.expectEqualStrings("file:///no%20such/std/mem.zig", outside.physicalLocation.artifactLocation.uri);
    try expect_region(.{ 3, 1, 3, 2 }, outside);
}

test "of_property gives the innermost call in the project for a check outside it, or the proof" {
    var tree: TestTree = undefined;
    try tree.init();
    defer tree.deinit();
    const places = try tree.places();
    const proof: manifest.Proof = .{ .name = "proof_ab", .namespace = "proofs", .unwind = null, .should_fail = false };
    const source = try tree.path("a b/src/q.zig");
    const package = try tree.path("a b/zig-pkg/x/x.zig");
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "sapo_proof", .path = "", .line = 0 },
        .{ .kind = .call, .function = "f", .path = source, .line = 4 },
        .{ .kind = .call, .function = "g", .path = source, .line = 5 },
        .{ .kind = .call, .function = "h", .path = package, .line = 6 },
        .{ .kind = .failure, .function = "h", .path = package, .line = 7 },
    };
    var property: cbmc.Property = .{ .id = "h.1", .check = "integer_overflow", .column = 3, .message = "m", .path = package, .line = 7, .function = "h", .status = .failure, .trace = &trace };
    try testing.expectEqualDeep(Place{ .path = source, .line = 5, .column = 0 }, try places.of_property(proof, property));
    // A check that CBMC did not decide has no calls.
    property.trace = &.{};
    try testing.expectEqualDeep(Place{ .path = places.proof_file, .line = 7, .column = 0 }, try places.of_property(proof, property));
    property.path = source;
    try testing.expectEqualDeep(Place{ .path = source, .line = 7, .column = 3 }, try places.of_property(proof, property));
    // Neither a place with no line nor one in C is a line of a Zig file.
    try testing.expect(!places.holds(.{ .path = source, .line = 0, .column = 0 }));
    try testing.expect(!places.holds(.{ .path = try tree.path("a b/src/q.c"), .line = 7, .column = 0 }));
}

test "of_property passes over the call that sapo makes of the function of an automatic proof" {
    var tree: TestTree = undefined;
    try tree.init();
    defer tree.deinit();
    const places = try tree.places();
    const proof: manifest.Proof = .{ .name = "automatic_f", .namespace = "proofs", .automatic_set = "set", .automatic_function = "f", .unwind = null, .should_fail = false };
    // In sapo's own repository, the code that calls the function is in the project too.
    const automatic = try tree.path("a b/src/sapo_automatic.zig");
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = report_place.call_marker, .path = automatic, .line = 9 },
        .{ .kind = .@"return", .function = report_place.call_marker, .path = automatic, .line = 9 },
        .{ .kind = .call, .function = "f", .path = automatic, .line = 10 },
        .{ .kind = .failure, .function = "f", .path = "/lib/std/mem.zig", .line = 7 },
    };
    const property: cbmc.Property = .{ .id = "f.1", .check = "integer_overflow", .column = 3, .message = "m", .path = "/lib/std/mem.zig", .line = 7, .function = "f", .status = .failure, .trace = &trace };
    try testing.expectEqualDeep(Place{ .path = places.proof_file, .line = 4, .column = 0 }, try places.of_property(proof, property));
}

test "of_proof gives the line of a proof, of the set of an automatic proof, or line 1" {
    var tree: TestTree = undefined;
    try tree.init();
    defer tree.deinit();
    const places = try tree.places();
    var proof: manifest.Proof = .{ .name = "proof_a", .namespace = "proofs", .unwind = null, .should_fail = false };
    try testing.expectEqual(6, (try places.of_proof(proof)).line);
    proof.name = "proof_a_b";
    try testing.expectEqual(1, (try places.of_proof(proof)).line);
    proof.automatic_set = "set";
    try testing.expectEqual(4, (try places.of_proof(proof)).line);
    proof.namespace = "";
    try testing.expectEqual(1, (try places.of_proof(proof)).line);
}

test "path_inside passes over built files, packages and a directory whose name starts the same" {
    try testing.expectEqualStrings("src/a.zig", path_inside("/w", "/w/src/a.zig").?);
    try testing.expectEqualStrings(".a.zig", path_inside("/w", "/w/.a.zig").?);
    for ([_][]const u8{ "/w", "/w/", "/ws/a.zig", "/v/a.zig", "/w/.zig-cache/a.zig", "/w/x/zig-pkg/y/a.zig", "/w/zig-out/a.zig" }) |path| {
        try testing.expectEqual(null, path_inside("/w", path));
    }
}

test "init takes the project for a repository when no directory above it holds a .git" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings("/no such/project", try repository_of(arena_state.allocator(), testing.io, "/no such/project"));
}
