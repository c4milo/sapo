//! The tree of the JSON values in CBMC's report, read with stdx's json decoder (decision 17).
//!
//! `cbmc.zig` reads the properties and the trace from this tree. stdx's decoder gives one token
//! a call and keeps no value, so this file builds the tree from the tokens, with no recursion. It
//! leaves out the traces of the reach checks: they are most of a report, and Sapo writes none.

const std = @import("std");
const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const checks = @import("checks.zig");
const stdx = @import("stdx");
const json = stdx.encoding.json;
const CpuFeatures = stdx.platform.CpuFeatures;

/// One JSON value (RFC 8259 §3). Each string, name and number is a copy in the arena that
/// `parse` takes, so the tree stays valid after the report's text goes.
pub const Value = union(enum) {
    object: []const Member,
    array: []const Value,
    string: []const u8,
    /// The number's text, as the report writes it.
    number: []const u8,
    boolean: bool,
    null,

    /// The value of the member `name`, or null when `value` is not an object or has no member of
    /// that name. Of two members with one name, the first wins.
    pub fn get(value: Value, name: []const u8) ?Value {
        if (value != .object) return null;
        for (value.object) |member| {
            if (std.mem.eql(u8, member.name, name)) return member.value;
        }
        return null;
    }
};

pub const Member = struct {
    name: []const u8,
    value: Value,
};

/// A refusal of the text by stdx's decoder, or an arena that is full.
pub const Error = json.TextReader.Error || Allocator.Error;

/// An object or an array that `parse` reads, with the members or the values it has read so far.
const Open = struct {
    is_object: bool,
    members: std.ArrayList(Member) = .empty,
    values: std.ArrayList(Value) = .empty,
    /// The name of the member whose value comes next, in an object.
    name: []const u8 = "",
};

/// The tree of `text`, the report of CBMC. `features` are the CPU features that the program read
/// once when it started. CBMC copies the bytes of a message as they are, and JSON takes no control
/// byte in a string and no byte that is not UTF-8. So `parse` reads a report that JSON refuses again,
/// with each such byte as text, as in `\xff`.
pub fn parse(arena: Allocator, text: []const u8, features: CpuFeatures) Error!Value {
    return read(arena, text, features) catch |failure| {
        if (failure == error.OutOfMemory) return failure;
        const legal = try with_legal_bytes(arena, text);
        return if (legal.len == text.len) failure else read(arena, legal, features);
    };
}

/// `text` with each byte that JSON refuses in a string as the JSON of `\xNN`. A line break and a
/// tab stay, since JSON takes them between its values, and CBMC escapes them in a string.
fn with_legal_bytes(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < text.len) {
        const len = legal_len(text[index..]);
        if (len == 0) try out.print(arena, "\\\\x{x:0>2}", .{text[index]}) else try out.appendSlice(arena, text[index..][0..len]);
        index += @max(len, 1);
    }
    return out.items;
}

/// The bytes of the character that starts `text`, or 0 when JSON refuses its first byte.
fn legal_len(text: []const u8) usize {
    switch (text[0]) {
        '\n', '\r', '\t', ' '...0x7f => return 1,
        else => {},
    }
    const len = std.unicode.utf8ByteSequenceLength(text[0]) catch return 0;
    if (len == 1 or len > text.len) return 0;
    _ = std.unicode.utf8Decode(text[0..len]) catch return 0;
    return len;
}

/// The tree of `text`, one JSON text (RFC 8259 §2).
fn read(arena: Allocator, text: []const u8, features: CpuFeatures) Error!Value {
    // An unescaped string is never longer than the text that holds it.
    const storage = try arena.alloc(u8, text.len);
    var reader: json.TextReader = .init(text, storage, .text, features);
    // A reader of one text always starts it.
    const started = reader.next_text();
    assert(started);
    var open: std.ArrayList(Open) = .empty;
    var root: ?Value = null;
    // The objects and arrays that are open inside a trace that the tree leaves out.
    var left_out: usize = 0;
    while (try reader.next()) |item| {
        if (left_out > 0 or (item == .begin_array and starts_unread_trace(open.items))) {
            switch (item) {
                .begin_object, .begin_array => left_out += 1,
                .end_object, .end_array => left_out -= 1,
                else => {},
            }
            continue;
        }
        const value = try take(arena, &open, item) orelse continue;
        if (open.items.len == 0) {
            root = value;
        } else {
            try add(arena, &open.items[open.items.len - 1], value);
        }
    }
    // The decoder refuses a text that ends before its value does.
    return root.?;
}

/// Whether the value that comes next is the trace of a reach check. CBMC writes the description of a
/// property before its trace.
fn starts_unread_trace(open: []const Open) bool {
    if (open.len == 0) return false;
    const top = open[open.len - 1];
    if (!top.is_object or !std.mem.eql(u8, top.name, "trace")) return false;
    const property: Value = .{ .object = top.members.items };
    const named = checks.described(string_of(property, "description") orelse return false) orelse return false;
    return checks.is_reach(named[0]);
}

/// Takes one token. Returns the value that the token ends, or null when the token opens an object
/// or an array, or names a member.
fn take(arena: Allocator, open: *std.ArrayList(Open), item: json.TextReader.Item) Allocator.Error!?Value {
    switch (item) {
        .begin_object, .begin_array => {
            try open.append(arena, .{ .is_object = item == .begin_object });
            // The decoder refuses a text that nests deeper than its limit.
            assert(open.items.len <= json.constants.depth_max);
            return null;
        },
        .name => |octets| {
            open.items[open.items.len - 1].name = try arena.dupe(u8, octets);
            return null;
        },
        // The decoder ends only an object or an array that it opened.
        .end_object => return .{ .object = open.pop().?.members.items },
        .end_array => return .{ .array = open.pop().?.values.items },
        .string => |octets| return .{ .string = try arena.dupe(u8, octets) },
        .number => |octets| return .{ .number = try arena.dupe(u8, octets) },
        .true => return .{ .boolean = true },
        .false => return .{ .boolean = false },
        .null => return .null,
    }
}

/// Adds `value` to the object or the array that holds it. In an object, the last name names it.
fn add(arena: Allocator, container: *Open, value: Value) Allocator.Error!void {
    if (container.is_object) {
        try container.members.append(arena, .{ .name = container.name, .value = value });
    } else {
        try container.values.append(arena, value);
    }
}

/// The string of member `key` of `value`, or null when it holds no string.
pub fn string_of(value: Value, key: []const u8) ?[]const u8 {
    const field = value.get(key) orelse return null;
    return if (field == .string) field.string else null;
}

/// The number that the string of member `key` of `value` writes, or 0 when it holds none.
pub fn number_of(value: Value, key: []const u8) u32 {
    const text = string_of(value, key) orelse return 0;
    return std.fmt.parseInt(u32, text, 10) catch 0;
}

/// Whether member `key` of `value` is the boolean true.
pub fn bool_of(value: Value, key: []const u8) bool {
    const field = value.get(key) orelse return false;
    return field == .boolean and field.boolean;
}

// Tests.

const testing = std.testing;

test "parse reads each kind of value, and get finds a member by its name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text =
        \\[{"name": "sapo", "count": 12, "on": true, "off": false, "none": null, "": "blank",
        \\  "list": ["a", {"inner": []}], "empty": {}}]
        \\
    ;
    const root = try parse(arena_state.allocator(), text, .{});
    try testing.expectEqual(1, root.array.len);
    const object = root.array[0];
    try testing.expectEqualStrings("sapo", object.get("name").?.string);
    try testing.expectEqualStrings("12", object.get("count").?.number);
    try testing.expect(object.get("on").?.boolean);
    try testing.expect(!object.get("off").?.boolean);
    try testing.expectEqual(.null, std.meta.activeTag(object.get("none").?));
    const list = object.get("list").?.array;
    try testing.expectEqual(2, list.len);
    try testing.expectEqualStrings("a", list[0].string);
    try testing.expectEqual(0, list[1].get("inner").?.array.len);
    try testing.expectEqual(0, object.get("empty").?.object.len);
    try testing.expectEqualStrings("blank", object.get("").?.string);
    try testing.expectEqual(null, object.get("missing"));
    try testing.expectEqual(null, list[0].get("name"));
}

test "parse leaves out the trace of a reach check alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const root = try parse(arena_state.allocator(),
        \\[{"description": "reach|5|hi", "trace": [{"steps": [1, [2]]}, []], "status": "FAILURE"},
        \\ {"description": "cover|5|hi", "trace": [{"steps": []}], "status": "FAILURE"},
        \\ {"trace": [3], "description": "reach|5|hi"}, {"description": "reach|5|hi", "trace": 4}]
    , .{});
    try testing.expectEqual(null, root.array[0].get("trace"));
    try testing.expectEqualStrings("FAILURE", root.array[0].get("status").?.string);
    try testing.expectEqual(1, root.array[1].get("trace").?.array.len);
    try testing.expectEqual(1, root.array[2].get("trace").?.array.len);
    try testing.expectEqualStrings("4", root.array[3].get("trace").?.number);
}

test "parse copies an escaped name and an escaped string out of the decoder's storage" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const root = try parse(arena_state.allocator(), "{\"x\\ty\": \"a\\nb\", \"second\": \"c\\td\"}", .{});
    try testing.expectEqualStrings("x\ty", root.object[0].name);
    try testing.expectEqualStrings("a\nb", root.get("x\ty").?.string);
    try testing.expectEqualStrings("c\td", root.get("second").?.string);
}

test "parse keeps a string almost as long as the text" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const root = try parse(arena_state.allocator(), "\"a\\tbcdefgh\"", .{});
    try testing.expectEqualStrings("a\tbcdefgh", root.string);
}

test "parse gives each byte of a string that JSON refuses as text, and keeps each character" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const root = try parse(arena_state.allocator(), "[\n\t\"a\xffb \x01 \xc3\xba \xe2\x82 \x7f\\n \xed\xa0\x80\", \"\xc3\"]\r\n", .{});
    try testing.expectEqualStrings("a\\xffb \\x01 \u{fa} \\xe2\\x82 \x7f\n \\xed\\xa0\\x80", root.array[0].string);
    try testing.expectEqualStrings("\\xc3", root.array[1].string);
}

test "parse refuses a text that is empty, cut short or not JSON" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try expect_refused(arena, "");
    try expect_refused(arena, "[{\"a\": 1}");
    try expect_refused(arena, "CBMC version 6.11.0");
    try expect_refused(arena, "[] []");
    // A report that ends inside a character.
    try expect_refused(arena, "[\"\xe2\x82");
}

fn expect_refused(arena: Allocator, text: []const u8) !void {
    if (parse(arena, text, .{})) |_| return error.TestExpectedError else |_| {}
}
