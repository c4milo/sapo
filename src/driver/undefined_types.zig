//! The C types of the places that the marks of undefined bytes read and write (decision 58): the
//! fields of each struct and union, and the typedefs, as the C backend writes them (design §3).

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");
const c_text_alignment = @import("c_text_alignment.zig");

/// The most nested types that the reader follows from one type: a typedef of a typedef, or a
/// struct inside a union inside a struct.
const depth_max = 16;

/// A field of a struct or a union. An array field, `uintptr_t array[5];`, has the type of one
/// element.
pub const Field = struct {
    name: []const u8,
    type_name: []const u8,
    array: bool,
};

/// The types of a C file.
pub const Types = struct {
    /// The fields of each struct and union, by `struct <name>` or `union <name>`, and of each
    /// struct or union with no name, by `anonymous <n>`.
    aggregates: std.StringHashMapUnmanaged([]const Field) = .empty,
    /// The type that each typedef names, by the typedef's name.
    typedefs: std.StringHashMapUnmanaged([]const u8) = .empty,

    /// Whether a value of `type_name` is one scalar: an integer, a float, a bool or a pointer.
    pub fn is_scalar(types: *const Types, type_name: []const u8) bool {
        var name = bare(type_name);
        for (0..depth_max) |_| {
            if (std.mem.endsWith(u8, name, "*")) return true;
            if (is_aggregate_name(name)) return false;
            name = bare(types.typedefs.get(name) orelse return true);
        }
        return true;
    }

    /// The field `field_name` of the struct or union `type_name`, through its typedefs, or null.
    pub fn field(types: *const Types, type_name: []const u8, field_name: []const u8) ?Field {
        const fields = types.aggregates.get(types.resolved(type_name)) orelse return null;
        for (fields) |candidate| {
            if (std.mem.eql(u8, candidate.name, field_name)) return candidate;
        }
        return null;
    }

    /// `type_name` without its qualifiers, through its typedefs.
    pub fn resolved(types: *const Types, type_name: []const u8) []const u8 {
        var name = bare(type_name);
        for (0..depth_max) |_| name = bare(types.typedefs.get(name) orelse return name);
        return name;
    }
};

/// The type that a pointer of `type_name` points at, or null for a type that is no pointer.
pub fn pointee(type_name: []const u8) ?[]const u8 {
    const name = bare(type_name);
    if (!std.mem.endsWith(u8, name, "*")) return null;
    return bare(name[0 .. name.len - 1]);
}

/// Whether `name` names a struct or a union, with or without a name of its own.
fn is_aggregate_name(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "struct ") or std.mem.startsWith(u8, name, "union ") or
        std.mem.startsWith(u8, name, anonymous_prefix);
}

/// The start of the name that the reader gives a struct or a union with no name of its own.
pub const anonymous_prefix = "anonymous ";

/// `type_name` without spaces at its ends, and without `const` and `volatile` before or after it.
fn bare(type_name: []const u8) []const u8 {
    var name = std.mem.trim(u8, type_name, " ");
    for (0..depth_max) |_| {
        const before = name;
        inline for (.{ "const", "volatile" }) |qualifier| {
            if (std.mem.startsWith(u8, name, qualifier ++ " ")) name = std.mem.trimStart(u8, name[qualifier.len..], " ");
            if (std.mem.endsWith(u8, name, " " ++ qualifier) or std.mem.endsWith(u8, name, "*" ++ qualifier))
                name = std.mem.trimEnd(u8, name[0 .. name.len - qualifier.len], " ");
        }
        if (name.ptr == before.ptr and name.len == before.len) break;
    }
    return name;
}

/// Reads each struct, union and typedef of `c_text`.
pub fn read(arena: Allocator, c_text: []const u8) Allocator.Error!Types {
    var types: Types = .{};
    var reader: Reader = .{ .arena = arena, .types = &types };
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| try reader.line(line);
    return types;
}

/// The state of `read` from one line to the next: the open struct or union, and the ones with no
/// name inside it.
const Reader = struct {
    arena: Allocator,
    types: *Types,
    /// The fields of each open struct or union, the outer one first.
    open: [depth_max]std.ArrayList(Field) = @splat(.empty),
    /// The names of the open structs and unions, the outer one first.
    names: [depth_max][]const u8 = @splat(""),
    depth: usize = 0,
    anonymous_count: u32 = 0,

    fn line(reader: *Reader, text: []const u8) Allocator.Error!void {
        if (reader.depth == 0) return reader.top_line(text);
        const trimmed = std.mem.trim(u8, text, " ");
        if (std.mem.eql(u8, trimmed, "};")) return reader.close(null);
        if (std.mem.startsWith(u8, trimmed, "} ") and std.mem.endsWith(u8, trimmed, ";")) return reader.close(trimmed[2 .. trimmed.len - 1]);
        if (std.mem.eql(u8, trimmed, "union {") or std.mem.eql(u8, trimmed, "struct {")) {
            if (reader.depth == depth_max) return;
            reader.anonymous_count += 1;
            reader.names[reader.depth] = try std.fmt.allocPrint(reader.arena, anonymous_prefix ++ "{d}", .{reader.anonymous_count});
            reader.open[reader.depth] = .empty;
            reader.depth += 1;
            return;
        }
        if (field_of(trimmed)) |found| try reader.open[reader.depth - 1].append(reader.arena, found);
    }

    /// Reads a line outside each struct: a typedef, or the start of a struct or a union.
    fn top_line(reader: *Reader, text: []const u8) Allocator.Error!void {
        if (typedef_of(text)) |typedef| return reader.types.typedefs.put(reader.arena, typedef.name, typedef.type_name);
        const name = aggregate_start(text) orelse return;
        reader.names[0] = name;
        reader.open[0] = .empty;
        reader.depth = 1;
        // A struct of one line, `struct arr_5_usize_515 { uintptr_t array[5]; };`.
        const open = std.mem.indexOf(u8, text, "{").?;
        const end = std.mem.lastIndexOf(u8, text, "};") orelse return;
        var members = std.mem.splitScalar(u8, text[open + 1 .. end], ';');
        while (members.next()) |member| {
            const trimmed = std.mem.trim(u8, member, " ");
            if (trimmed.len == 0) continue;
            if (field_of(try std.mem.concat(reader.arena, u8, &.{ trimmed, ";" }))) |found| try reader.open[0].append(reader.arena, found);
        }
        try reader.close(null);
    }

    /// Ends the innermost open struct or union. One with no name is the type of the field
    /// `field_name` of the struct around it.
    fn close(reader: *Reader, field_name: ?[]const u8) Allocator.Error!void {
        reader.depth -= 1;
        const name = reader.names[reader.depth];
        try reader.types.aggregates.put(reader.arena, name, reader.open[reader.depth].items);
        if (reader.depth == 0) return;
        const inner = field_name orelse return;
        try reader.open[reader.depth - 1].append(reader.arena, .{ .name = inner, .type_name = name, .array = false });
    }
};

/// The name of the struct or union whose definition starts on `text`: `struct slice_u8_51` for
/// `struct slice_u8_51 { /* [:0]const u8 */`, or null.
fn aggregate_start(text: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, "struct ") and !std.mem.startsWith(u8, text, "union ")) return null;
    const open = std.mem.indexOf(u8, text, " {") orelse return null;
    const name = text[0..open];
    if (std.mem.indexOfAny(u8, name, "(;=") != null) return null;
    const space = std.mem.indexOfScalar(u8, name, ' ').?;
    for (name[space + 1 ..]) |byte| {
        if (!c_reader.is_identifier_byte(byte)) return null;
    }
    return name;
}

/// The name that a typedef declares, and the C type that it names.
pub const Typedef = struct { name: []const u8, type_name: []const u8 };

/// The typedef of a line `typedef uint8_t enum__builtin_OutputMode_147; /* ... */`, or null. A
/// typedef of a function type names no value, so the reader leaves it out. The target of an
/// `align(1)` pointer has a typedef with an alignment, `typedef zig_under_align(1) uint32_t
/// aligned__1_u32_8;`. Its `type_name` leaves the alignment out.
pub fn typedef_of(text: []const u8) ?Typedef {
    if (!std.mem.startsWith(u8, text, "typedef ")) return null;
    const end = std.mem.indexOfScalar(u8, text, ';') orelse return null;
    const declaration = c_text_alignment.without_alignment(text["typedef ".len..end]);
    if (std.mem.indexOfScalar(u8, declaration, '(') != null) return null;
    var start = declaration.len;
    while (start > 0 and c_reader.is_identifier_byte(declaration[start - 1])) start -= 1;
    if (start == 0 or start == declaration.len) return null;
    return .{ .name = declaration[start..], .type_name = std.mem.trim(u8, declaration[0..start], " ") };
}

/// What the C backend writes before a name that is a word of C, as `zig_e_register`.
pub const escaped_prefix = "zig_e_";

/// The field of a member line `uint8_t const *ptr zig_nonstring;` or `uintptr_t array[5];`, or
/// null for a line that declares no field.
fn field_of(member: []const u8) ?Field {
    if (!std.mem.endsWith(u8, member, ";")) return null;
    var text = std.mem.trim(u8, member[0 .. member.len - 1], " ");
    while (std.mem.lastIndexOfScalar(u8, text, ' ')) |space| {
        const word = text[space + 1 ..];
        if (!std.mem.startsWith(u8, word, "zig_") or std.mem.startsWith(u8, word, escaped_prefix)) break;
        text = std.mem.trimEnd(u8, text[0..space], " ");
    }
    var array = false;
    if (std.mem.endsWith(u8, text, "]")) {
        const open = std.mem.lastIndexOfScalar(u8, text, '[') orelse return null;
        text = text[0..open];
        array = true;
    }
    var start = text.len;
    while (start > 0 and c_reader.is_identifier_byte(text[start - 1])) start -= 1;
    if (start == 0 or start == text.len) return null;
    const type_name = c_text_alignment.without_alignment(std.mem.trim(u8, text[0..start], " "));
    if (type_name.len == 0 or std.mem.indexOfAny(u8, type_name, "(){}=") != null) return null;
    return .{ .name = text[start..], .type_name = type_name, .array = array };
}

// Tests.

const testing = std.testing;

const sample =
    \\struct slice_u8_51 { /* [:0]const u8 */
    \\ uint8_t const *ptr zig_nonstring;
    \\ size_t len;
    \\};
    \\typedef uint8_t enum__Target_Os_Tag_516; /* Target.Os.Tag */
    \\typedef struct slice_u8_51 alias_slice;
    \\typedef zig_under_align(1) struct slice_u8_51 aligned__1_slice_u8_51; /* align(1) [:0]const u8 */
    \\typedef zig_under_align(1) uint32_t aligned__1_u32_8; /* align(1) u32 */
    \\typedef struct tuple_2 fn__Popt_ptr(void *, int32_t); /* fn */
    \\struct arr_5_usize_515 { uintptr_t array[5]; }; /* [5]usize */
    \\struct Target_Os_VersionRange_518 { /* Target.Os.VersionRange */
    \\ union {
    \\  struct arr_5_usize_515 semver;
    \\  uint32_t windows;
    \\ } payload;
    \\ enum__Target_Os_Tag_516 tag;
    \\};
    \\union Io_Address_4177 { /* Io.Address */
    \\ zig_align(16) uint64_t any;
    \\ struct slice_u8_51 in;
    \\};
    \\static struct slice_u8_51 demo_last__3(struct slice_u8_51 const a0) {
    \\ return a0;
    \\}
;

test "read gives the fields of each struct and union, and of each one with no name inside it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const types = try read(arena_state.allocator(), sample);
    const ptr = types.field("struct slice_u8_51", "ptr").?;
    try testing.expectEqualStrings("uint8_t const *", ptr.type_name);
    try testing.expect(!ptr.array);
    const element = types.field("struct arr_5_usize_515", "array").?;
    try testing.expectEqualStrings("uintptr_t", element.type_name);
    try testing.expect(element.array);
    const payload = types.field("struct Target_Os_VersionRange_518", "payload").?;
    try testing.expectEqualStrings("struct arr_5_usize_515", types.field(payload.type_name, "semver").?.type_name);
    try testing.expectEqualStrings("enum__Target_Os_Tag_516", types.field("struct Target_Os_VersionRange_518", "tag").?.type_name);
    try testing.expectEqualStrings("uint64_t", types.field("union Io_Address_4177", "any").?.type_name);
    try testing.expectEqualStrings("size_t", types.field("alias_slice", "len").?.type_name);
    try testing.expectEqualStrings("size_t", types.field("aligned__1_slice_u8_51 const", "len").?.type_name);
    try testing.expectEqual(null, types.field("struct slice_u8_51", "missing"));
    try testing.expectEqual(null, types.aggregates.get("static struct slice_u8_51 demo_last__3(struct slice_u8_51 const a0)"));
}

test "is_scalar holds for integers, bools, floats, pointers and their typedefs, and not for structs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const types = try read(arena_state.allocator(), sample);
    for ([_][]const u8{ "uint8_t", "bool", "zig_f64", "uint8_t const *", "struct slice_u8_51 *", "enum__Target_Os_Tag_516", "uint32_t const", "aligned__1_u32_8" }) |name| {
        try testing.expect(types.is_scalar(name));
    }
    for ([_][]const u8{ "struct slice_u8_51", "struct slice_u8_51 const", "union Io_Address_4177", "alias_slice", "aligned__1_slice_u8_51", "anonymous 1" }) |name| {
        try testing.expect(!types.is_scalar(name));
    }
    try testing.expectEqualStrings("struct slice_u8_51", types.resolved("alias_slice const"));
}

test "pointee gives the type that a pointer points at, without its qualifiers" {
    try testing.expectEqualStrings("uint8_t", pointee("uint8_t const *").?);
    try testing.expectEqualStrings("struct slice_u8_51", pointee("struct slice_u8_51 *const").?);
    try testing.expectEqualStrings("uint8_t *", pointee("uint8_t **").?);
    try testing.expectEqual(null, pointee("uint32_t"));
}
