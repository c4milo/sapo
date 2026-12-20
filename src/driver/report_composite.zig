//! The composite inputs of a failure (decision 46). `sapo.any` marks the shape of a value of a
//! composite type with calls of functions whose names start with `sapo_input_`, around the nondet
//! calls that give its parts. A begin mark names the kind and the type. A field mark names the
//! field of the next part, and a name mark names an enum's tag or an error. The end mark ends the
//! value. This file reads the marks and the parts, and writes each composite input as a Zig value,
//! as `.{ .x = -5, .y = 7 }`, `.triangle`, `null` or `"GET"`.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The prefix of the name of each mark, as `sapo_composite.zig` names them.
const mark_prefix = "sapo_input_";
/// The prefix of a field mark. The field's name follows in hexadecimal.
const field_prefix = mark_prefix ++ "field_";
/// The prefix of a name mark. The name follows in hexadecimal.
const name_prefix = mark_prefix ++ "name_";
/// The name of the end mark.
const end_name = mark_prefix ++ "end";

/// The kind of a composite value. A begin mark is `sapo_input_<kind>_`, then the name of the type
/// in hexadecimal. `sapo_composite.Kind` says what parts each kind takes.
pub const Kind = enum {
    @"struct",
    list,
    bytes,
    slice,
    byte_slice,
    optional,
    error_union,
    error_set,
    @"enum",
    @"union",
    @"packed",
    custom,
};

/// An input of a failure: its type, its value as text, and the bits of a scalar in hexadecimal.
pub const Value = struct {
    type_name: []const u8,
    value: []const u8,
    hex: ?[]const u8,
};

/// What a begin mark names.
pub const Begin = struct {
    kind: Kind,
    type_name: []const u8,
};

/// A mark that a call of the trace makes.
pub const Mark = union(enum) {
    begin: Begin,
    field: []const u8,
    name: []const u8,
    end,
};

/// The mark that a call of `function` makes, or null for a function that is no mark.
pub fn mark_of(arena: Allocator, function: []const u8) Allocator.Error!?Mark {
    if (!std.mem.startsWith(u8, function, mark_prefix)) return null;
    if (std.mem.eql(u8, function, end_name)) return .end;
    if (std.mem.startsWith(u8, function, field_prefix)) {
        return .{ .field = try decode(arena, function[field_prefix.len..]) orelse return null };
    }
    if (std.mem.startsWith(u8, function, name_prefix)) {
        return .{ .name = try decode(arena, function[name_prefix.len..]) orelse return null };
    }
    inline for (comptime std.enums.values(Kind)) |kind| {
        const prefix = mark_prefix ++ @tagName(kind) ++ "_";
        if (std.mem.startsWith(u8, function, prefix)) {
            const type_name = try decode(arena, function[prefix.len..]) orelse return null;
            return .{ .begin = .{ .kind = kind, .type_name = type_name } };
        }
    }
    return null;
}

/// The bytes that `hex` holds in pairs of hexadecimal digits, or null for other text.
fn decode(arena: Allocator, hex: []const u8) Allocator.Error!?[]const u8 {
    if (hex.len == 0 or hex.len % 2 != 0) return null;
    const bytes = try arena.alloc(u8, hex.len / 2);
    return std.fmt.hexToBytes(bytes, hex) catch null;
}

/// A part of a composite value: the field that its mark names, and its value.
const Part = struct {
    field: ?[]const u8,
    value: Value,
};

/// A composite value whose end mark has not come yet.
const Node = struct {
    kind: Kind,
    type_name: []const u8,
    /// The field of the last field mark, which the next part fills. A struct marks each field.
    field: ?[]const u8 = null,
    /// The name of an enum's tag or of an error.
    name: ?[]const u8 = null,
    parts: std.ArrayList(Part) = .empty,
};

/// Builds the composite values of a trace from its marks and its scalar inputs, in their order.
pub const Builder = struct {
    open: std.ArrayList(Node) = .empty,

    /// How many composite values are open, the outermost one included.
    pub fn depth(builder: *const Builder) usize {
        return builder.open.items.len;
    }

    /// Reads `mark`, and returns the input that it ends, when it ends the outermost value.
    pub fn read(builder: *Builder, arena: Allocator, mark: Mark) Allocator.Error!?Value {
        switch (mark) {
            .begin => |begin| try builder.open.append(arena, .{ .kind = begin.kind, .type_name = begin.type_name }),
            .field => |field| if (builder.top()) |node| {
                node.field = field;
            },
            .name => |name| if (builder.top()) |node| {
                node.name = name;
            },
            .end => if (builder.open.pop()) |node| return builder.take(arena, try value_of(arena, node)),
        }
        return null;
    }

    /// Adds `value` to the open value, or returns it when no value is open.
    pub fn take(builder: *Builder, arena: Allocator, value: Value) Allocator.Error!?Value {
        const node = builder.top() orelse return value;
        try node.parts.append(arena, .{ .field = node.field, .value = value });
        return null;
    }

    /// Ends each value that is open where the trace ends, and returns the outermost one. A slice
    /// whose length has not come yet writes each element that came.
    pub fn finish(builder: *Builder, arena: Allocator) Allocator.Error!?Value {
        while (builder.open.pop()) |node| {
            var cut = node;
            cut.kind = switch (node.kind) {
                .slice => .list,
                .byte_slice => .bytes,
                else => node.kind,
            };
            if (try builder.take(arena, try value_of(arena, cut))) |value| return value;
        }
        return null;
    }

    fn top(builder: *Builder) ?*Node {
        if (builder.open.items.len == 0) return null;
        return &builder.open.items[builder.open.items.len - 1];
    }
};

/// The input that `node` holds. A packed struct keeps the bits of its backing integer.
fn value_of(arena: Allocator, node: Node) Allocator.Error!Value {
    const parts = node.parts.items;
    const hex = if (node.kind == .@"packed" and parts.len == 1) parts[0].value.hex else null;
    return .{ .type_name = node.type_name, .value = try text_of(arena, node), .hex = hex };
}

/// The Zig value of `node`.
fn text_of(arena: Allocator, node: Node) Allocator.Error![]const u8 {
    const parts = node.parts.items;
    return switch (node.kind) {
        .@"struct", .list => list_text(arena, parts),
        .bytes => bytes_text(arena, parts),
        .slice => list_text(arena, slice_parts(parts)),
        .byte_slice => bytes_text(arena, slice_parts(parts)),
        .optional => if (parts.len > 0 and is_true(parts[0].value)) payload_text(parts) else "null",
        .error_union => payload_text(parts),
        .error_set => if (node.name) |name| std.fmt.allocPrint(arena, "error.{f}", .{std.zig.fmtId(name)}) else list_text(arena, parts),
        .@"enum" => enum_text(arena, node),
        .@"union" => union_text(arena, parts),
        .@"packed" => if (parts.len > 0) zig_text(parts[0].value) else ".{}",
        .custom => custom_text(arena, parts),
    };
}

/// The value of a scalar or a composite as Zig writes it: a bool is `true` or `false`.
fn zig_text(value: Value) []const u8 {
    if (!std.mem.eql(u8, value.type_name, "bool")) return value.value;
    return if (is_true(value)) "true" else "false";
}

fn is_true(value: Value) bool {
    return std.mem.eql(u8, value.value, "TRUE");
}

/// A struct's fields, `.{ .x = 1, .y = 2 }`, or the elements of a list, `.{ 1, 2 }`.
fn list_text(arena: Allocator, parts: []const Part) Allocator.Error![]const u8 {
    if (parts.len == 0) return ".{}";
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, ".{");
    for (parts, 0..) |part, index| {
        try text.appendSlice(arena, if (index == 0) " " else ", ");
        if (part.field) |field| try text.print(arena, ".{f} = ", .{std.zig.fmtId(field)});
        try text.appendSlice(arena, zig_text(part.value));
    }
    try text.appendSlice(arena, " }");
    return text.items;
}

/// Bytes as a Zig string literal, as `"GET\r\n"`.
fn bytes_text(arena: Allocator, parts: []const Part) Allocator.Error![]const u8 {
    const bytes = try arena.alloc(u8, parts.len);
    for (parts, bytes) |part, *byte| {
        const hex = part.value.hex orelse return list_text(arena, parts);
        byte.* = std.fmt.parseInt(u8, hex, 16) catch return list_text(arena, parts);
    }
    return std.fmt.allocPrint(arena, "\"{f}\"", .{std.zig.fmtString(bytes)});
}

/// The elements of a slice up to its length, the last part.
fn slice_parts(parts: []const Part) []const Part {
    if (parts.len == 0) return parts;
    const elements = parts[0 .. parts.len - 1];
    const len = std.fmt.parseInt(usize, parts[parts.len - 1].value.value, 10) catch return elements;
    return elements[0..@min(len, elements.len)];
}

/// The part after the bool of an optional or an error union. A payload of no bits takes no part,
/// and is `{}`.
fn payload_text(parts: []const Part) []const u8 {
    if (parts.len < 2) return "{}";
    return zig_text(parts[1].value);
}

/// An enum's tag, as `.triangle`, or `@enumFromInt(7)` for a tag that names no field.
fn enum_text(arena: Allocator, node: Node) Allocator.Error![]const u8 {
    if (node.name) |name| return std.fmt.allocPrint(arena, ".{f}", .{std.zig.fmtId(name)});
    if (node.parts.items.len == 0) return "@enumFromInt(0)";
    return std.fmt.allocPrint(arena, "@enumFromInt({s})", .{node.parts.items[0].value.value});
}

/// A union's tag and payload, as `.{ .circle = 3 }`. A payload of no bits leaves the tag alone.
fn union_text(arena: Allocator, parts: []const Part) Allocator.Error![]const u8 {
    if (parts.len == 0) return ".{}";
    const tag = zig_text(parts[0].value);
    if (parts.len == 1) return tag;
    return std.fmt.allocPrint(arena, ".{{ {s} = {s} }}", .{ tag, zig_text(parts[1].value) });
}

/// The inputs that a type's `sapo_any` took, as `sapo_any(3, 9)`.
fn custom_text(arena: Allocator, parts: []const Part) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, "sapo_any(");
    for (parts, 0..) |part, index| {
        if (index > 0) try text.appendSlice(arena, ", ");
        try text.appendSlice(arena, zig_text(part.value));
    }
    try text.append(arena, ')');
    return text.items;
}

const testing = std.testing;

/// A scalar input of `type_name` with the text `value` and the bits `hex`.
fn scalar(type_name: []const u8, value: []const u8, hex: ?[]const u8) Value {
    return .{ .type_name = type_name, .value = value, .hex = hex };
}

/// Builds the value that `marks` and the scalars between them give, where a null mark takes the
/// next scalar.
fn built(arena: Allocator, marks: []const ?Mark, scalars: []const Value) !?Value {
    var builder: Builder = .{};
    var next: usize = 0;
    var last: ?Value = null;
    for (marks) |entry| {
        const value = if (entry) |mark| try builder.read(arena, mark) else value: {
            next += 1;
            break :value try builder.take(arena, scalars[next - 1]);
        };
        if (value) |done| last = done;
    }
    return last orelse try builder.finish(arena);
}

fn begin_mark(kind: Kind, type_name: []const u8) ?Mark {
    return .{ .begin = .{ .kind = kind, .type_name = type_name } };
}

test "mark_of reads each mark from the name of its function" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualDeep(Mark{ .begin = .{ .kind = .@"struct", .type_name = "p.Q" } }, (try mark_of(arena, "sapo_input_struct_702e51")).?);
    try testing.expectEqualDeep(Mark{ .begin = .{ .kind = .byte_slice, .type_name = "[]u8" } }, (try mark_of(arena, "sapo_input_byte_slice_5b5d7538")).?);
    try testing.expectEqualDeep(Mark{ .begin = .{ .kind = .slice, .type_name = "[]u8" } }, (try mark_of(arena, "sapo_input_slice_5b5d7538")).?);
    try testing.expectEqualDeep(Mark{ .begin = .{ .kind = .error_set, .type_name = "E" } }, (try mark_of(arena, "sapo_input_error_set_45")).?);
    try testing.expectEqualDeep(Mark{ .field = "x" }, (try mark_of(arena, "sapo_input_field_78")).?);
    try testing.expectEqualDeep(Mark{ .name = "on" }, (try mark_of(arena, "sapo_input_name_6f6e")).?);
    try testing.expectEqualDeep(Mark.end, (try mark_of(arena, "sapo_input_end")).?);
    try testing.expectEqual(null, try mark_of(arena, "sapo_nondet_u8"));
    try testing.expectEqual(null, try mark_of(arena, "sapo_input_field_7"));
    try testing.expectEqual(null, try mark_of(arena, "sapo_input_field_zz"));
    try testing.expectEqual(null, try mark_of(arena, "sapo_input_other_78"));
}

test "a struct names each field, and a nested list and enum give Zig values" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const marks = [_]?Mark{
        begin_mark(.@"struct", "p.Point"),
        .{ .field = "x" },
        null,
        .{ .field = "ok" },
        null,
        .{ .field = "type" },
        begin_mark(.@"enum", "p.Shape"),
        null,
        .{ .name = "triangle" },
        .end,
        .{ .field = "pair" },
        begin_mark(.list, "[2]u16"),
        null,
        null,
        .end,
        .{ .field = "none" },
        .end,
    };
    const scalars = [_]Value{ scalar("i16", "-5", "fffb"), scalar("bool", "TRUE", null), scalar("u8", "2", "2"), scalar("u16", "1", "1"), scalar("u16", "300", "12c") };
    const value = (try built(arena_state.allocator(), &marks, &scalars)).?;
    try testing.expectEqualStrings("p.Point", value.type_name);
    try testing.expectEqualStrings(".{ .x = -5, .ok = true, .@\"type\" = .triangle, .pair = .{ 1, 300 } }", value.value);
    try testing.expectEqual(null, value.hex);
}

test "bytes are a string literal, and a slice holds its elements up to its length" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = [_]Value{ scalar("u8", "71", "47"), scalar("u8", "10", "a"), scalar("u8", "128", "80"), scalar("u8", "34", "22") };
    const array = [_]?Mark{ begin_mark(.bytes, "[4]u8"), null, null, null, null, .end };
    try testing.expectEqualStrings("\"G\\n\\x80\\\"\"", (try built(arena, &array, &bytes)).?.value);
    const cut = [_]?Mark{ begin_mark(.byte_slice, "[]u8"), null, null, null, null, null, .end };
    const with_len = bytes ++ [_]Value{scalar("u64", "2", "2")};
    try testing.expectEqualStrings("\"G\\n\"", (try built(arena, &cut, &with_len)).?.value);
    const elements = [_]?Mark{ begin_mark(.slice, "[]i8"), null, null, null, .end };
    const signed = [_]Value{ scalar("i8", "-1", "ff"), scalar("i8", "4", "4"), scalar("u64", "9", "9") };
    try testing.expectEqualStrings(".{ -1, 4 }", (try built(arena, &elements, &signed)).?.value);
    const empty = [_]?Mark{ begin_mark(.bytes, "[0]u8"), .end };
    try testing.expectEqualStrings("\"\"", (try built(arena, &empty, &.{})).?.value);
}

test "an optional, an error union and an error give their payload, null, or the error's name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const optional = [_]?Mark{ begin_mark(.optional, "?u8"), null, null, .end };
    try testing.expectEqualStrings("9", (try built(arena, &optional, &.{ scalar("bool", "TRUE", null), scalar("u8", "9", "9") })).?.value);
    const absent = [_]?Mark{ begin_mark(.optional, "?u8"), null, .end };
    try testing.expectEqualStrings("null", (try built(arena, &absent, &.{scalar("bool", "FALSE", null)})).?.value);
    const nothing = [_]?Mark{ begin_mark(.error_union, "error{Full}!void"), null, .end };
    try testing.expectEqualStrings("{}", (try built(arena, &nothing, &.{scalar("bool", "TRUE", null)})).?.value);
    const failed = [_]?Mark{ begin_mark(.error_union, "error{Full}!u8"), null, begin_mark(.error_set, "error{Full}"), null, .{ .name = "Full" }, .end, .end };
    try testing.expectEqualStrings("error.Full", (try built(arena, &failed, &.{ scalar("bool", "FALSE", null), scalar("u64", "0", "0") })).?.value);
}

test "a union gives its tag and payload, an enum with no name its tag, and a packed struct its bits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const tag = [_]?Mark{ begin_mark(.@"enum", "p.Tag"), null, .{ .name = "circle" }, .end };
    const circle = [_]?Mark{begin_mark(.@"union", "p.Shape")} ++ tag ++ [_]?Mark{ null, .end };
    try testing.expectEqualStrings(".{ .circle = 3 }", (try built(arena, &circle, &.{ scalar("u8", "0", "0"), scalar("u32", "3", "3") })).?.value);
    const none = [_]?Mark{begin_mark(.@"union", "p.Shape")} ++ tag ++ [_]?Mark{.end};
    try testing.expectEqualStrings(".circle", (try built(arena, &none, &.{scalar("u8", "0", "0")})).?.value);
    const unnamed = [_]?Mark{ begin_mark(.@"enum", "p.Open"), null, .end };
    try testing.expectEqualStrings("@enumFromInt(7)", (try built(arena, &unnamed, &.{scalar("u8", "7", "7")})).?.value);
    const flags = [_]?Mark{ begin_mark(.@"packed", "p.Flags"), null, .end };
    const packed_value = (try built(arena, &flags, &.{scalar("u8", "5", "5")})).?;
    try testing.expectEqualStrings("5", packed_value.value);
    try testing.expectEqualStrings("5", packed_value.hex.?);
}

test "a custom value gives the inputs of its sapo_any, and finish ends what the trace leaves open" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const custom = [_]?Mark{ begin_mark(.custom, "p.Range"), null, null, .end };
    try testing.expectEqualStrings("sapo_any(3, 9)", (try built(arena, &custom, &.{ scalar("u8", "3", "3"), scalar("u8", "9", "9") })).?.value);
    const open = [_]?Mark{ begin_mark(.@"struct", "p.Pair"), .{ .field = "data" }, begin_mark(.byte_slice, "[]u8"), null, null };
    const value = (try built(arena, &open, &.{ scalar("u8", "65", "41"), scalar("u8", "66", "42") })).?;
    try testing.expectEqualStrings(".{ .data = \"AB\" }", value.value);
    try testing.expectEqual(null, try built(arena, &.{}, &.{}));
}
