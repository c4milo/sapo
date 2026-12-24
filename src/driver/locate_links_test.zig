//! The locator reads a source file that is a symbolic link, as the compiler does.

const std = @import("std");
const Locator = @import("locate.zig").Locator;
const testing = std.testing;

test "the locator reads a linked file, and passes over a linked directory and a link to nothing" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "module");
    try tmp.dir.createDirPath(testing.io, "other");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "other/shared.zig", .data = "\nfn parse(payload: []const u8) void {}\n" });
    try tmp.dir.symLink(testing.io, "../other/shared.zig", "module/linked.zig", .{});
    try tmp.dir.symLink(testing.io, "../other", "module/folder", .{ .is_directory = true });
    try tmp.dir.symLink(testing.io, "../other", "module/named.zig", .{ .is_directory = true });
    try tmp.dir.symLink(testing.io, "../other/missing.zig", "module/dead.zig", .{});
    var locator: Locator = try .init(arena, testing.io, &.{try tmp.dir.realPathFileAlloc(testing.io, "module", arena)});

    const parse = (try locator.of_c_name("linked_parse__7")).?;
    try testing.expectEqual(2, parse.decl_line);
    try testing.expectEqualStrings("payload", (try parse.parameter_names(arena))[0]);
    try testing.expectEqual(null, try locator.of_c_name("folder_shared_parse__7"));
    try testing.expectEqual(null, try locator.of_c_name("named_shared_parse__7"));
    try testing.expectEqual(null, try locator.of_c_name("named_parse__7"));
    try testing.expectEqual(null, try locator.of_c_name("dead_parse__7"));
}
