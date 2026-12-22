//! Reads the statements of the C where a safety check of Zig can be missing (decision 63). It is a
//! piece of `missing_checks.zig`.

const std = @import("std");
const c_text = @import("c_text.zig");

pub const Statement = union(enum) {
    /// `zig_switch_4_loop:`, on the line before a labeled switch, less the `:`.
    switch_label: []const u8,
    /// `switch (t1) {`: the name of the variable that it reads.
    switch_start: []const u8,
    /// `goto zig_switch_4_loop;`: a `continue` of a labeled switch, whose operand has its new value.
    switch_again: []const u8,
    /// `t2 = zig_tagName_a_Day__7(t1);`, with the name of the variable that it gives.
    tag_name: []const u8,
    /// A statement that gives the whole of a local a value that no other check of Zig covers. The
    /// source is the variable that the statement copies, or empty for another expression.
    copy: struct { target: []const u8, source: []const u8 },
};

const loop_suffix = "_loop";

/// The statement of `text`, a line of C with no indent, or null for another one.
pub fn read(text: []const u8) ?Statement {
    const start = "switch (";
    if (std.mem.startsWith(u8, text, start)) return .{ .switch_start = identifier_at(text, start.len) };
    if (std.mem.startsWith(u8, text, "zig_switch_") and std.mem.endsWith(u8, text, loop_suffix ++ ":")) {
        return .{ .switch_label = text[0 .. text.len - 1] };
    }
    if (std.mem.indexOf(u8, text, "goto zig_switch_")) |at| {
        const label = identifier_at(text, at + "goto ".len);
        return if (std.mem.endsWith(u8, label, loop_suffix)) .{ .switch_again = label } else null;
    }
    if (std.mem.indexOf(u8, text, "zig_tagName_")) |at| {
        const open = at + identifier_at(text, at).len + 1;
        return if (open < text.len) .{ .tag_name = identifier_at(text, open) } else null;
    }
    return read_copy(text);
}

/// `t1 = a0;`, `t1 = (enum__a_Day_5)a0;`, `t1 = (enum__a_Day_5)zig_lo_u128(a0);` or
/// `memcpy(&t1, &a0, 4);`.
///
/// A constant is no copy: the compiler checked it. Nor is a value that comes from memory or from a
/// function, since Zig checks a value where the program makes it from a number, and not later.
fn read_copy(text: []const u8) ?Statement {
    const copy = "memcpy(&";
    if (std.mem.startsWith(u8, text, copy)) {
        const target = identifier_at(text, copy.len);
        const second = copy.len + target.len + ", &".len;
        if (!std.mem.startsWith(u8, text[copy.len + target.len ..], ", &") or second >= text.len) return null;
        return copy_of(target, identifier_at(text, second));
    }
    const target = identifier_at(text, 0);
    const equals = " = ";
    if (!std.mem.startsWith(u8, text[target.len..], equals) or !std.mem.endsWith(u8, text, ";")) return null;
    var source = text[target.len + equals.len .. text.len - 1];
    const has_cast = std.mem.startsWith(u8, source, "(enum__");
    if (has_cast) source = source[(std.mem.indexOfScalar(u8, source, ')') orelse return null) + 1 ..];
    const low = "zig_lo_u128(";
    if (has_cast and std.mem.startsWith(u8, source, low)) source = source[low.len .. source.len - 1];
    if (identifier_at(source, 0).len != source.len) return if (has_cast) copy_of(target, "") else null;
    return copy_of(target, source);
}

/// The copy to `target`, when it is a local, of `source`, when that is a variable or empty.
fn copy_of(target: []const u8, source: []const u8) ?Statement {
    if (!c_text.is_local_name(target)) return null;
    if (source.len > 0 and !c_text.is_local_name(source) and !c_text.is_parameter_name(source)) return null;
    return .{ .copy = .{ .target = target, .source = source } };
}

/// The identifier that starts at `at`, or an empty text.
fn identifier_at(text: []const u8, at: usize) []const u8 {
    var end = at;
    while (end < text.len and c_text.is_identifier_byte(text[end])) end += 1;
    return text[at..end];
}

const testing = std.testing;

test "read takes the statements whose check the C can lack" {
    try testing.expectEqualDeep(Statement{ .switch_start = "t1" }, read("switch (t1) {").?);
    try testing.expectEqualDeep(Statement{ .switch_label = "zig_switch_34_loop" }, read("zig_switch_34_loop:").?);
    try testing.expectEqualDeep(Statement{ .switch_again = "zig_switch_34_loop" }, read("goto zig_switch_34_loop;").?);
    try testing.expectEqualDeep(Statement{ .tag_name = "t1" }, read("t2 = zig_tagName_s_Day__181(t1);").?);
    for ([_][]const u8{ "t1 = a0;", "t1 = (enum__s_Day_7)a0;", "t1 = (enum__s_Day_7)zig_lo_u128(a0);", "memcpy(&t1, &a0, 4);" }) |text| {
        try testing.expectEqualDeep(Statement{ .copy = .{ .target = "t1", .source = "a0" } }, read(text).?);
    }
    try testing.expectEqualDeep(Statement{ .copy = .{ .target = "t1", .source = "" } }, read("t1 = (enum__s_Day_7)zig_lo_i128(a0);").?);
}

test "read takes no constant, no load, no call and no write to a part or to memory" {
    for ([_][]const u8{
        "t1 = UINT8_C(1);",               "t1 = zig_error_One;", "t1 = (*t0);", "t1 = t2.payload;",          "t1 = s_f__3(a0);",    "t1.error = t2;",
        "(*t1) = t2;",                    "a0 = t1;",            "return t1;",  "memcpy(t1, t2, 4);",        "memcpy(&t1, t2, 4);", "goto zig_block_1;",
        "goto zig_switch_11_dispatch_1;", "}",                   "",            "zig_switch_3_dispatch_0:;",
    }) |text| try testing.expectEqual(null, read(text));
}
