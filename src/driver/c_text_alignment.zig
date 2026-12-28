//! The alignment that the C backend writes in a declaration, `zig_align(64)` or
//! `zig_under_align(1)`, which a reader of the declaration's type leaves out. It is a piece of
//! `c_text.zig`.

const std = @import("std");

/// Whether `text` starts with an alignment. A type can start with `zig_` too: `zig_f64`, and the
/// struct `zig_limits_Pair_1151` of a file `zig_limits.zig`.
pub fn starts_with_alignment(text: []const u8) bool {
    return std.mem.startsWith(u8, text, "zig_align(") or std.mem.startsWith(u8, text, "zig_under_align(");
}

/// `text` without the alignment that is its first or its last word.
pub fn without_alignment(text: []const u8) []const u8 {
    const last = if (std.mem.lastIndexOfScalar(u8, text, ' ')) |space| space + 1 else 0;
    if (starts_with_alignment(text[last..])) return std.mem.trimEnd(u8, text[0..last], " ");
    if (!starts_with_alignment(text)) return text;
    const space = std.mem.indexOfScalar(u8, text, ' ').?;
    return std.mem.trimStart(u8, text[space..], " ");
}

const testing = std.testing;

test "without_alignment removes an alignment at each end, and keeps a type that starts with zig_" {
    try testing.expectEqualStrings("uint32_t", without_alignment("zig_align(64) uint32_t"));
    try testing.expectEqualStrings("struct Pair_1 aligned__1_Pair_1", without_alignment("zig_under_align(1) struct Pair_1 aligned__1_Pair_1"));
    try testing.expectEqualStrings("struct Pair_1", without_alignment("struct Pair_1 zig_align(64)"));
    for ([_][]const u8{ "struct zig_limits_Pair_1151", "zig_f64", "uint8_t *", "" }) |type_name| {
        try testing.expectEqualStrings(type_name, without_alignment(type_name));
    }
}
