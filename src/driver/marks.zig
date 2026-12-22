//! Reads the marks that the C backend writes between the statements of a function (decision 5): the
//! comments that give a place or start an inline block, and the labels that end a block.

const std = @import("std");

pub const Mark = union(enum) {
    /// `/* file:<line>:<column> */`, whose line counts from the declaration of the function.
    place: Place,
    /// `/* inline:<name> */`: the fully qualified name of the inline function.
    inline_block: []const u8,
    /// `zig_block_<id>:;`.
    label: u32,
    /// A mark of one of these forms that holds no number where it must.
    malformed,
};

pub const Place = struct { line: u32 = 0, column: u32 = 0 };

/// The mark that `statement`, a line of C with no indent, is, or null for another line.
pub fn read(statement: []const u8) ?Mark {
    if (between(statement, "/* file:", " */")) |numbers| {
        const place = place_of(numbers) orelse return .malformed;
        return .{ .place = place };
    }
    if (between(statement, "/* inline:", " */")) |name| return .{ .inline_block = name };
    const digits = between(statement, "zig_block_", ":;") orelse return null;
    return .{ .label = std.fmt.parseInt(u32, digits, 10) catch return .malformed };
}

/// The id of the block of a `goto zig_block_<id>;` in `statement`, or null when it holds none.
pub fn goto_id(statement: []const u8) ?u32 {
    const jump = "goto zig_block_";
    const at = std.mem.indexOf(u8, statement, jump) orelse return null;
    const rest = statement[at + jump.len ..];
    const end = std.mem.indexOfScalar(u8, rest, ';') orelse rest.len;
    return std.fmt.parseInt(u32, rest[0..end], 10) catch null;
}

/// The text between `prefix` and `suffix`, when `text` is the three of them.
pub fn between(text: []const u8, prefix: []const u8, suffix: []const u8) ?[]const u8 {
    if (text.len < prefix.len + suffix.len) return null;
    if (!std.mem.startsWith(u8, text, prefix) or !std.mem.endsWith(u8, text, suffix)) return null;
    return text[prefix.len .. text.len - suffix.len];
}

fn place_of(numbers: []const u8) ?Place {
    const colon = std.mem.indexOfScalar(u8, numbers, ':') orelse return null;
    const line = std.fmt.parseInt(u32, numbers[0..colon], 10) catch return null;
    const column = std.fmt.parseInt(u32, numbers[colon + 1 ..], 10) catch return null;
    return .{ .line = line, .column = column };
}

const testing = std.testing;

test "read takes the marks of the C backend and nothing else" {
    try testing.expectEqualDeep(Mark{ .place = .{ .line = 2, .column = 14 } }, read("/* file:2:14 */").?);
    try testing.expectEqualDeep(Mark{ .inline_block = "text.word" }, read("/* inline:text.word */").?);
    try testing.expectEqualDeep(Mark{ .label = 3 }, read("zig_block_3:;").?);
    for ([_][]const u8{ "/* file:2 */", "/* file:a:1 */", "/* file:1: */", "zig_block_x:;" }) |text| try testing.expectEqual(.malformed, read(text).?);
    for ([_][]const u8{ "", "t1 = t2;", "/* dbg_arg_inline:v */", "zig_loop_18:", "goto zig_block_3;", "/* file:*/" }) |text| {
        try testing.expectEqual(null, read(text));
    }
}

test "goto_id finds the block that a line of code jumps to" {
    try testing.expectEqual(12, goto_id("goto zig_block_12;").?);
    try testing.expectEqual(4, goto_id("if (t1) goto zig_block_4; t2 = t3;").?);
    for ([_][]const u8{ "t1 = t2;", "goto zig_switch_4_loop;", "goto zig_block_;" }) |text| try testing.expectEqual(null, goto_id(text));
}
