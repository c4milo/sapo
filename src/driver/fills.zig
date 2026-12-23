//! The loops of Sapo's fills (decision 53). `sapo.any_slice`, `sapo.any_sentinel_slice`,
//! `sapo.any_new_slice`, `sapo.any_new_sentinel_slice` and `sapo.any` of an array or a vector give
//! each element of their storage any value through `fill` of `sapo_composite.zig`, a function of
//! its own. An automatic proof gives the elements that hold slices theirs through `fill` of
//! `sapo_automatic_value.zig` (decision 62). CBMC numbers the loops of each C function from 0, in
//! the order of their jumps back. So each loop of a C function of `fill` has a CBMC name,
//! `<function>.<index>`, and the driver gives each one a bound of its own. A fill then runs each
//! pass whatever `.unwind` says.

const std = @import("std");
const Allocator = std.mem.Allocator;
const locate = @import("locate.zig");
const Locator = locate.Locator;
const c_reader = @import("c_text.zig");

/// The most passes of one loop of a fill. A storage of more elements fails at `[unwind]`: a proof
/// over that much memory is past what CBMC checks in reasonable time. The bound also ends a fill
/// whose storage has a length that the proof sets at run time.
pub const passes_max = 4096;

/// The files and the name of the Zig functions that fill a storage.
const fill_files = [_][]const u8{ "sapo_composite.zig", "sapo_automatic_value.zig" };
pub const fill_name = "fill";

/// The CBMC names of the loops of each C function of `c_text` whose Zig function is `fill`, each
/// with the bound `passes_max` and its one more pass, as `--unwindset` takes them.
pub fn unwindset(arena: Allocator, locator: *Locator, c_text: []const u8) ![]const []const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var function: ?[]const u8 = null;
    var loops: u32 = 0;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (function) |name| {
            if (std.mem.eql(u8, line, "}")) {
                for (0..loops) |index| try parts.append(arena, try std.fmt.allocPrint(arena, "{s}.{d}:{d}", .{ name, index, passes_max + 1 }));
                function = null;
            } else if (is_loop(line)) {
                loops += 1;
            }
            continue;
        }
        const name = c_reader.function_name(line) orelse continue;
        const found = try locator.of_c_name(name) orelse continue;
        if (!is_fill(found)) continue;
        function = name;
        loops = 0;
    }
    return parts.items;
}

/// Whether `function` is a Zig function that fills a storage.
pub fn is_fill(function: locate.Function) bool {
    if (!std.mem.eql(u8, function.name, fill_name)) return false;
    for (fill_files) |file| {
        if (std.mem.eql(u8, std.fs.path.basename(function.path), file)) return true;
    }
    return false;
}

/// Whether `line` starts a loop: the label of a loop of Zig, `zig_loop_11:`, or a C `for` loop.
fn is_loop(line: []const u8) bool {
    const statement = std.mem.trim(u8, line, " ");
    if (std.mem.startsWith(u8, statement, "zig_loop_") and std.mem.endsWith(u8, statement, ":")) return true;
    return std.mem.startsWith(u8, statement, "for (");
}

// Tests.

const testing = std.testing;

test "unwindset names each loop of a fill, and no loop of another function" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sapo.zig", .data = "pub fn scan() void {}\n" });
    for (fill_files) |file| try tmp.dir.writeFile(testing.io, .{ .sub_path = file, .data = "pub fn fill(comptime T: type, storage: []T) void {\n    _ = storage;\n}\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var locator: Locator = try .init(arena, testing.io, &.{root});
    const c_text =
        \\static void sapo_composite_fill__anon_12__34(struct slice_u8_1 const a0) {
        \\ zig_loop_7:
        \\ for (t1 = (uintptr_t)0ul; t1 < (uintptr_t)2000ul; t1 += (uintptr_t)1ul) {
        \\ }
        \\ goto zig_loop_7;
        \\}
        \\static void sapo_automatic_value_fill__anon_13__35(struct slice_u8_1 const a0) {
        \\ zig_loop_8:
        \\ goto zig_loop_8;
        \\}
        \\static void sapo_scan__5(void) {
        \\ zig_loop_9:
        \\ goto zig_loop_9;
        \\}
    ;
    const set = try unwindset(arena, &locator, c_text);
    try testing.expectEqual(3, set.len);
    try testing.expectEqualStrings("sapo_composite_fill__anon_12__34.0:4097", set[0]);
    try testing.expectEqualStrings("sapo_composite_fill__anon_12__34.1:4097", set[1]);
    try testing.expectEqualStrings("sapo_automatic_value_fill__anon_13__35.0:4097", set[2]);
}

test "is_fill takes fill of sapo_composite.zig alone" {
    const source: *const locate.Source = undefined;
    const fill: locate.Function = .{ .name = fill_name, .path = "/s/src/" ++ fill_files[0], .decl_line = 1, .last_line = 3, .source = source, .node = undefined };
    try testing.expect(is_fill(fill));
    var other_file = fill;
    other_file.path = "/p/fill.zig";
    try testing.expect(!is_fill(other_file));
    var other_name = fill;
    other_name.name = "any_array";
    try testing.expect(!is_fill(other_name));
}
