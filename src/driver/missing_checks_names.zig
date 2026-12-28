//! Gives the names that two compiles of one program share (decision 63). It is a piece of
//! `missing_checks.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const locate = @import("locate.zig");
const undefined_types = @import("undefined_types.zig");

/// The most bytes of a Zig name that the C backend puts in the name of a function. It cuts the name
/// and then writes a byte that C refuses as three, so the C name can be longer.
pub const c_name_len_max = 100;

/// The functions of the IR.
pub const Functions = struct {
    /// The numbers that the caller gives each function, by its name in the C less the compiler's.
    map: std.StringHashMapUnmanaged(std.ArrayList(usize)) = .empty,

    /// The list of the function of the fully qualified name `name`, which this call adds when the
    /// functions lack it.
    pub fn sites_of(functions: *Functions, arena: Allocator, name: []const u8) Allocator.Error!*std.ArrayList(usize) {
        const entry = try functions.map.getOrPutValue(arena, try of_function(arena, name), .empty);
        return entry.value_ptr;
    }

    /// The list of the function that the C names `c_name`, or null when the functions lack it. A
    /// name that the C backend can have cut takes the list of each function that starts with it.
    pub fn sites_of_c_name(functions: *const Functions, arena: Allocator, c_name: []const u8) Allocator.Error!?[]const usize {
        const numbered = locate.strip_index(c_name);
        const name = try without_numbers(arena, numbered);
        if (numbered.len < c_name_len_max) return if (functions.map.get(name)) |sites| sites.items else null;
        var sites: std.ArrayList(usize) = .empty;
        var is_known = false;
        var entries = functions.map.iterator();
        while (entries.next()) |entry| {
            if (!std.mem.startsWith(u8, entry.key_ptr.*, name)) continue;
            is_known = true;
            try sites.appendSlice(arena, entry.value_ptr.items);
        }
        return if (is_known) sites.items else null;
    }
};

/// The name that the C gives the function `name` of Zig, less the numbers.
pub fn of_function(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    return without_numbers(arena, try locate.c_ident(arena, name));
}

/// `name` without the number that the compiler gives an instance of a generic function or a type
/// with no name, such as `484` in `text.of__anon_484`: two compiles give it two numbers.
pub fn without_numbers(arena: Allocator, name: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < name.len) {
        const kind = for ([_][]const u8{ "__anon_", "__struct_", "__enum_", "__union_", "__opaque_" }) |kind| {
            if (std.mem.startsWith(u8, name[index..], kind)) break kind;
        } else {
            try out.append(arena, name[index]);
            index += 1;
            continue;
        };
        try out.appendSlice(arena, kind);
        index += kind.len;
        while (index < name.len and std.ascii.isDigit(name[index])) index += 1;
    }
    return out.items;
}

/// An enum of the C.
pub const EnumType = struct {
    /// The name of its typedef, such as `enum__a_Day_5`.
    c_name: []const u8,
    /// Its Zig name, less the compiler's numbers.
    type_name: []const u8,
    /// Whether the C type of its tag has a sign.
    is_signed: bool,
};

/// The enum of a line such as `typedef uint8_t enum__a_Day_5; /* a.Day */`, or null for another
/// line. The typedef of a function or of an aligned enum can hold the name of an enum too, as in
/// `typedef enum__a_Day_5 fn__Ra_Day_6(void);`, but declares another name. An enum of a `char` gives
/// null too, since the sign of one depends on the architecture.
pub fn enum_of_typedef(arena: Allocator, line: []const u8) Allocator.Error!?EnumType {
    const typedef = undefined_types.typedef_of(line) orelse return null;
    if (!std.mem.startsWith(u8, typedef.name, "enum__") or !std.mem.endsWith(u8, line, " */")) return null;
    const end = std.mem.indexOf(u8, line, "; /* ") orelse return null;
    const tag = typedef.type_name;
    if (std.mem.eql(u8, tag, "char")) return null;
    return .{
        .c_name = typedef.name,
        .type_name = try without_numbers(arena, line[end + "; /* ".len .. line.len - " */".len]),
        .is_signed = !std.mem.startsWith(u8, tag, "u") and !std.mem.startsWith(u8, tag, "zig_u"),
    };
}

const testing = std.testing;

test "of_function gives two compiles one name for an instance and for a type with no name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("text_List_28u8_29_get", try of_function(arena, "text.List(u8).get"));
    try testing.expectEqualStrings("text_of__anon_", try of_function(arena, "text.of__anon_484"));
    try testing.expectEqualStrings("a__struct_.get__anon_", try without_numbers(arena, "a__struct_70.get__anon_8"));
    try testing.expectEqualStrings("a__enum_", try without_numbers(arena, "a__enum_1179"));
    try testing.expectEqualStrings("a__union_.b__opaque_", try without_numbers(arena, "a__union_1.b__opaque_2"));
    try testing.expectEqualStrings("a.list_12", try without_numbers(arena, "a.list_12"));
}

test "sites_of_c_name finds a function by its C name, and by the start of a name that the C cuts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var functions: Functions = .{};
    try (try functions.sites_of(arena, "a.short__anon_7")).append(arena, 3);
    const long = "a." ++ "n" ** 90;
    try (try functions.sites_of(arena, long ++ "(u8).first__anon_7")).append(arena, 4);
    try (try functions.sites_of(arena, long ++ "(u16).other")).append(arena, 5);
    try testing.expectEqualSlices(usize, &.{3}, (try functions.sites_of_c_name(arena, "a_short__anon_912__40")).?);
    try testing.expectEqual(null, try functions.sites_of_c_name(arena, "a_shor__40"));
    try testing.expectEqualSlices(usize, &.{4}, (try functions.sites_of_c_name(arena, "a_" ++ "n" ** 90 ++ "_28u8_29_fi__41")).?);
    try testing.expectEqual(null, try functions.sites_of_c_name(arena, "a_" ++ "n" ** 90 ++ "_28u8_29_go__42"));
}

test "enum_of_typedef reads the name and the sign of each C type of a tag" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const day = (try enum_of_typedef(arena, "typedef uint8_t enum__a_f__enum_9_12; /* a.f__enum_9 */")).?;
    try testing.expectEqualStrings("enum__a_f__enum_9_12", day.c_name);
    try testing.expectEqualStrings("a.f__enum_", day.type_name);
    for ([_][]const u8{ "uint64_t", "uintptr_t", "unsigned int", "zig_u128" }) |tag| {
        try testing.expect(!(try enum_of_typedef(arena, try std.mem.concat(arena, u8, &.{ "typedef ", tag, " enum__a_5; /* a */" }))).?.is_signed);
    }
    for ([_][]const u8{ "int8_t", "intptr_t", "signed short", "zig_i128" }) |tag| {
        try testing.expect((try enum_of_typedef(arena, try std.mem.concat(arena, u8, &.{ "typedef ", tag, " enum__a_5; /* a */" }))).?.is_signed);
    }
    for ([_][]const u8{ "typedef char enum__a_5; /* a */", "typedef uint8_t bitpack__a_5; /* a */", "typedef uint8_t enum__a_5;", "enum__a_5 t0;" }) |line| {
        try testing.expectEqual(null, try enum_of_typedef(arena, line));
    }
}

test "enum_of_typedef gives null for a typedef that names an enum and declares another type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{
        "typedef enum__a_Day_5 fn__Pu8_Ra_Day_6(uint8_t); /* fn (u8) a.Day */",
        "typedef enum__a_Day_5 fn__Pu8_Pa_Day_Ra_Day_7(uint8_t, enum__a_Day_5); /* fn (u8, a.Day) a.Day */",
        "typedef void fn__Pu8_Pa_Day_Rvoid_8(uint8_t, enum__a_Day_5); /* fn (u8, a.Day) void */",
        "typedef enum__a_Day_5 aligned__4_a_Day_5; /* align(4) a.Day */",
    }) |line| {
        try testing.expectEqual(null, try enum_of_typedef(arena, line));
    }
}
