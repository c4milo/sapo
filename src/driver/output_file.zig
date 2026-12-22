//! Writes a file that the build asked for beside the report: the LCOV file of the coverage
//! (decision 30) and the SARIF file of the failures (decision 61).

const std = @import("std");
const Io = std.Io;

/// Writes `data` to `path`, and makes its directory. `what` names the content in the line that
/// tells where it is. Returns false when the driver cannot write it, after it wrote why.
pub fn write(io: Io, out: *Io.Writer, errors: *Io.Writer, what: []const u8, path: []const u8, data: []const u8) !bool {
    const directory = std.fs.path.dirname(path) orelse ".";
    Io.Dir.cwd().createDirPath(io, directory) catch |failure| {
        try errors.print("sapo: cannot make the directory {s}: {s}\n", .{ directory, @errorName(failure) });
        return false;
    };
    Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = data }) catch |failure| {
        try errors.print("sapo: cannot write the {s} to {s}: {s}\n", .{ what, path, @errorName(failure) });
        return false;
    };
    try out.print("sapo: wrote the {s} to {s}\n", .{ what, path });
    return true;
}

const testing = std.testing;

test "write makes the directory, and says where the file is or why there is none" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var path_buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const root = path_buffer[0..try tmp.dir.realPath(testing.io, &path_buffer)];
    const path = try std.fs.path.join(testing.allocator, &.{ root, "sarif", "a.sarif" });
    defer testing.allocator.free(path);
    var out: Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var errors: Io.Writer.Allocating = .init(testing.allocator);
    defer errors.deinit();
    try testing.expect(try write(testing.io, &out.writer, &errors.writer, "SARIF file", path, "text"));
    var data: [8]u8 = undefined;
    try testing.expectEqualStrings("text", try tmp.dir.readFile(testing.io, "sarif/a.sarif", &data));
    try testing.expect(std.mem.startsWith(u8, out.written(), "sapo: wrote the SARIF file to /"));
    try testing.expectEqualStrings("", errors.written());
    const below = try std.fs.path.join(testing.allocator, &.{ path, "b.sarif" });
    defer testing.allocator.free(below);
    try testing.expect(!try write(testing.io, &out.writer, &errors.writer, "SARIF file", below, "text"));
    try testing.expect(std.mem.startsWith(u8, errors.written(), "sapo: cannot make the directory /"));
}
