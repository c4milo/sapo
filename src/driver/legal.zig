//! The legal values of what a loop invariant takes (decision 62). C keeps a `bool`, an enum and an
//! integer of an odd width in 8, 16, 32 or 64 bits, and CBMC frees each bit of a local that the
//! loop writes. So the invariant also holds the values that the Zig type has. The library names
//! them in the manifest: for each value of `.values`, its ranges `<low>:<high>` joined by `+`, or
//! nothing for a type that has a value for each pattern of its bits.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ManifestMalformed} || Allocator.Error;

/// The values from `low` to `high`, both in the range. Each one fits in 64 bits.
pub const Range = struct {
    low: i128,
    high: i128,
};

/// The ranges of each of `count` values, from the manifest's text of them, joined by commas.
pub fn parse(arena: Allocator, text: []const u8, count: usize) Error![]const []const Range {
    const legal = try arena.alloc([]const Range, count);
    if (count == 0) return if (text.len == 0) legal else error.ManifestMalformed;
    var parts = std.mem.splitScalar(u8, text, ',');
    for (legal) |*ranges| ranges.* = try parse_ranges(arena, parts.next() orelse return error.ManifestMalformed);
    if (parts.next() != null) return error.ManifestMalformed;
    return legal;
}

fn parse_ranges(arena: Allocator, text: []const u8) Error![]const Range {
    if (text.len == 0) return &.{};
    var ranges: std.ArrayList(Range) = .empty;
    var parts = std.mem.splitScalar(u8, text, '+');
    while (parts.next()) |part| {
        const colon = std.mem.indexOfScalar(u8, part, ':') orelse return error.ManifestMalformed;
        const range: Range = .{ .low = try parse_value(part[0..colon]), .high = try parse_value(part[colon + 1 ..]) };
        if (range.low > range.high) return error.ManifestMalformed;
        try ranges.append(arena, range);
    }
    return ranges.items;
}

fn parse_value(text: []const u8) Error!i128 {
    const value = std.fmt.parseInt(i128, text, 10) catch return error.ManifestMalformed;
    if (value < std.math.minInt(i64) or value > std.math.maxInt(u64)) return error.ManifestMalformed;
    return value;
}

/// The C condition that `c_name` holds a value of `ranges`, after ` && `, or nothing for no range.
pub fn clause(arena: Allocator, c_name: []const u8, ranges: []const Range) Allocator.Error![]const u8 {
    if (ranges.len == 0) return "";
    return std.mem.concat(arena, u8, &.{ " && ", try condition(arena, c_name, ranges) });
}

/// The C condition, in parentheses, that `c_name` holds a value of `ranges`, which is not empty.
pub fn condition(arena: Allocator, c_name: []const u8, ranges: []const Range) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (ranges, 0..) |range, index| {
        try text.appendSlice(arena, if (index == 0) "(" else " || ");
        try text.print(arena, "({s} >= {s} && {s} <= {s})", .{ c_name, try literal(arena, range.low), c_name, try literal(arena, range.high) });
    }
    try text.append(arena, ')');
    return text.items;
}

/// `value` as a C literal of 64 bits. C has no literal of the lowest `long long`: the minus sign of
/// `-9223372036854775808LL` comes after a literal that is too large.
fn literal(arena: Allocator, value: i128) Allocator.Error![]const u8 {
    if (value == std.math.minInt(i64)) return "(-9223372036854775807LL - 1)";
    if (value > std.math.maxInt(i64)) return std.fmt.allocPrint(arena, "{d}ULL", .{value});
    return std.fmt.allocPrint(arena, "{d}LL", .{value});
}

const testing = std.testing;

test "parse gives the ranges of each value, and none for a value of any bits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const legal = try parse(arena, ",0:1,-3:-3+0:0+100:100", 3);
    try testing.expectEqual(0, legal[0].len);
    try testing.expectEqualDeep(&[_]Range{.{ .low = 0, .high = 1 }}, legal[1]);
    try testing.expectEqualDeep(&[_]Range{ .{ .low = -3, .high = -3 }, .{ .low = 0, .high = 0 }, .{ .low = 100, .high = 100 } }, legal[2]);
    try testing.expectEqual(0, (try parse(arena, "", 0)).len);
    try testing.expectEqual(0, (try parse(arena, "", 1))[0].len);
    for ([_]struct { []const u8, usize }{
        .{ "0:1", 0 },  .{ "0:1", 2 }, .{ "0:1,,", 2 }, .{ "0", 1 },                      .{ "1:0", 1 },
        .{ "0:1+", 1 }, .{ "a:1", 1 }, .{ "0:b", 1 },   .{ "0:18446744073709551616", 1 }, .{ "-9223372036854775809:0", 1 },
    }) |refused| try testing.expectError(error.ManifestMalformed, parse(arena, refused[0], refused[1]));
}

test "clause compares the C name with each range, in literals of 64 bits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("", try clause(arena, "t1", &.{}));
    try testing.expectEqualStrings(" && ((t1 >= 0LL && t1 <= 1LL))", try clause(arena, "t1", &.{.{ .low = 0, .high = 1 }}));
    try testing.expectEqualStrings(
        " && ((a0 >= (-9223372036854775807LL - 1) && a0 <= -2LL) || (a0 >= 5LL && a0 <= 9223372036854775807LL))",
        try clause(arena, "a0", &.{ .{ .low = std.math.minInt(i64), .high = -2 }, .{ .low = 5, .high = std.math.maxInt(i64) } }),
    );
    try testing.expectEqualStrings(
        " && ((a0 >= 9223372036854775808ULL && a0 <= 18446744073709551615ULL))",
        try clause(arena, "a0", &.{.{ .low = 1 << 63, .high = std.math.maxInt(u64) }}),
    );
}
