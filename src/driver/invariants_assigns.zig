//! The places that a loop with an invariant may write, as CBMC's assigns clause names them: the
//! locals that the loop writes, the memory behind each name of `.modifies` (decision 21), and each
//! field that a path of `.modifies` names, in place of the whole local (decision 73).

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariants_symbols = @import("invariants_symbols.zig");
const undefined_types = @import("undefined_types.zig");
const testing = std.testing;

/// A name of `.modifies`, or a path such as `records.at`, with the place of its first name.
pub const Named = struct { path: []const u8, place: invariants_symbols.Place };

pub const Clause = struct {
    /// The places, joined by commas.
    text: []const u8,
    targets: u32,
};

pub const Result = union(enum) { clause: Clause, refusal: []const u8 };

/// The name before the first dot of `path`.
pub fn first_name(path: []const u8) []const u8 {
    return path[0 .. std.mem.indexOfScalar(u8, path, '.') orelse path.len];
}

/// The clause of a loop that writes the locals `written`, in the C file `c_text`. Adds the symbol of
/// each place to `symbols`.
pub fn clause(
    arena: Allocator,
    c_text: []const u8,
    written: []const []const u8,
    modifies: []const Named,
    symbols: *invariants_symbols.Symbols,
) Allocator.Error!Result {
    var places: std.ArrayList([]const u8) = .empty;
    for (written) |local| {
        if (has_path(modifies, local)) continue;
        try places.append(arena, local);
        try symbols.add(.{ .c_name = local, .type_name = "", .kind = .variable });
    }
    for (modifies) |named| {
        const found = if (is_path(named.path)) try field_of(arena, c_text, named) else try object_of(arena, named);
        switch (found) {
            .place => |place| try places.append(arena, place),
            .refusal => |refusal| return .{ .refusal = refusal },
        }
        try symbols.add(named.place);
    }
    return .{ .clause = .{ .text = try std.mem.join(arena, ", ", places.items), .targets = @intCast(places.items.len) } };
}

fn is_path(name: []const u8) bool {
    return first_name(name).len < name.len;
}

/// Whether a path of `modifies` names the fields of `local` that the loop writes.
fn has_path(modifies: []const Named, local: []const u8) bool {
    for (modifies) |named| {
        if (is_path(named.path) and std.mem.eql(u8, named.place.c_name, local)) return true;
    }
    return false;
}

const Found = union(enum) { place: []const u8, refusal: []const u8 };

/// The whole object behind a slice or a pointer.
fn object_of(arena: Allocator, named: Named) Allocator.Error!Found {
    const type_name = named.place.type_name;
    const suffix = if (std.mem.startsWith(u8, type_name, "struct slice_"))
        ".ptr"
    else if (std.mem.indexOfScalar(u8, type_name, '*') != null)
        ""
    else
        return .{ .refusal = try std.fmt.allocPrint(arena, ".modifies names {s}, which is no slice and no pointer", .{named.path}) };
    return .{ .place = try std.fmt.allocPrint(arena, "__CPROVER_object_whole({s}{s})", .{ named.place.c_name, suffix }) };
}

/// The field that a path names, in a `var`: `t0.at` for `records.at`. CBMC checks that the loop
/// writes no other part of the `var`.
fn field_of(arena: Allocator, c_text: []const u8, named: Named) Allocator.Error!Found {
    const base = first_name(named.path);
    if (undefined_types.pointee(named.place.type_name) == null and named.place.kind != .variable) {
        return .{ .refusal = try std.fmt.allocPrint(arena, ".modifies names {s}, and {s} is no var", .{ named.path, base }) };
    }
    const types = try undefined_types.read(arena, c_text);
    var place: std.ArrayList(u8) = .empty;
    try place.appendSlice(arena, named.place.c_name);
    var type_name = named.place.type_name;
    var known_len = base.len;
    while (known_len < named.path.len) {
        const known = named.path[0..known_len];
        const name = first_name(named.path[known_len + 1 ..]);
        if (undefined_types.pointee(type_name) != null) {
            return .{ .refusal = try std.fmt.allocPrint(arena, ".modifies names {s}, and {s} is a pointer; a path names fields of structs alone", .{ named.path, known }) };
        }
        if (!is_struct(&types, type_name)) {
            return .{ .refusal = try std.fmt.allocPrint(arena, ".modifies names {s}, and {s} is no struct", .{ named.path, known }) };
        }
        const field = try field_named(arena, &types, type_name, name) orelse
            return .{ .refusal = try std.fmt.allocPrint(arena, ".modifies names {s}, and {s} has no field {s} in the C", .{ named.path, known, name }) };
        try place.print(arena, ".{s}", .{field.name});
        type_name = field.type_name;
        known_len += 1 + name.len;
    }
    return .{ .place = place.items };
}

/// The C backend writes a field whose name is a word of C, such as `register`, with a prefix.
fn field_named(arena: Allocator, types: *const undefined_types.Types, type_name: []const u8, name: []const u8) Allocator.Error!?undefined_types.Field {
    return types.field(type_name, name) orelse
        types.field(type_name, try std.mem.concat(arena, u8, &.{ undefined_types.escaped_prefix, name }));
}

/// Whether `type_name` is a struct of the Zig code. The C also writes a slice, an optional, an
/// error union, an array and a tagged union as a struct.
fn is_struct(types: *const undefined_types.Types, type_name: []const u8) bool {
    const name = types.resolved(type_name);
    if (!std.mem.startsWith(u8, name, "struct ")) return false;
    const fields = types.aggregates.get(name) orelse return false;
    for (fields) |field| {
        if (field.array or std.mem.startsWith(u8, field.type_name, undefined_types.anonymous_prefix)) return false;
    }
    const own = [_]struct { prefix: []const u8, field: []const u8 }{
        .{ .prefix = "struct slice_", .field = "ptr" },
        .{ .prefix = "struct opt_", .field = "is_null" },
        .{ .prefix = "struct errunion_", .field = "error" },
    };
    for (own) |shape| {
        if (std.mem.startsWith(u8, name, shape.prefix) and types.field(name, shape.field) != null) return false;
    }
    return true;
}

// Tests.

const types_c =
    \\struct slice_u8_50 { /* []const u8 */
    \\ uint8_t const *ptr;
    \\ uintptr_t len;
    \\};
    \\struct opt_u32_7 { /* ?u32 */
    \\ uint32_t payload;
    \\ bool is_null;
    \\};
    \\struct arr_4_u8_9 { uint8_t array[4]; }; /* [4]u8 */
    \\struct p_Records_12 { /* p.Records */
    \\ struct slice_u8_50 payload;
    \\ uintptr_t at;
    \\ struct opt_u32_7 limit;
    \\ struct arr_4_u8_9 header;
    \\ uint32_t *count;
    \\ uint32_t zig_e_register;
    \\};
    \\struct p_Either_13 { /* p.Either */
    \\ union {
    \\  uint32_t number;
    \\ } payload;
    \\ uint8_t tag;
    \\};
    \\struct p_Parser_14 { /* p.Parser */
    \\ struct p_Records_12 records;
    \\ struct p_Either_13 either;
    \\};
;

fn check(arena: Allocator, written: []const []const u8, modifies: []const Named, expected: Result) !void {
    var symbols: invariants_symbols.Symbols = .{ .arena = arena, .function = "f" };
    switch (try clause(arena, types_c, written, modifies, &symbols)) {
        .clause => |found| {
            try testing.expectEqualStrings(expected.clause.text, found.text);
            try testing.expectEqual(expected.clause.targets, found.targets);
        },
        .refusal => |refusal| try testing.expectEqualStrings(expected.refusal, refusal),
    }
}

const records: invariants_symbols.Place = .{ .c_name = "t0", .type_name = "struct p_Records_12", .kind = .variable };
const parser: invariants_symbols.Place = .{ .c_name = "t3", .type_name = "struct p_Parser_14", .kind = .variable };

test "clause names a field in place of its var, and keeps each other local" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try check(arena, &.{ "t0", "t1" }, &.{}, .{ .clause = .{ .text = "t0, t1", .targets = 2 } });
    try check(arena, &.{ "t0", "t1" }, &.{.{ .path = "records.at", .place = records }}, .{ .clause = .{ .text = "t1, t0.at", .targets = 2 } });
    try check(arena, &.{ "t0", "t3" }, &.{ .{ .path = "records.at", .place = records }, .{ .path = "records.register", .place = records } }, .{ .clause = .{ .text = "t3, t0.at, t0.zig_e_register", .targets = 3 } });
    try check(arena, &.{"t3"}, &.{ .{ .path = "parser.records.payload", .place = parser }, .{ .path = "parser.either", .place = parser } }, .{ .clause = .{ .text = "t3.records.payload, t3.either", .targets = 2 } });
}

test "clause adds the symbol of the var that a path names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var symbols: invariants_symbols.Symbols = .{ .arena = arena, .function = "f" };
    _ = try clause(arena, types_c, &.{ "t0", "t1" }, &.{.{ .path = "records.at", .place = records }}, &symbols);
    try testing.expectEqualStrings("t1, f::1::t1; t0, f::1::t0", symbols.text.items);
}

test "clause refuses a path that names no field of a struct" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { []const u8, invariants_symbols.Place, []const u8 }{
        .{ "records.end", records, ".modifies names records.end, and records has no field end in the C" },
        .{ "records.payload.len", records, ".modifies names records.payload.len, and records.payload is no struct" },
        .{ "records.limit.payload", records, ".modifies names records.limit.payload, and records.limit is no struct" },
        .{ "records.header.array", records, ".modifies names records.header.array, and records.header is no struct" },
        .{ "records.at.bits", records, ".modifies names records.at.bits, and records.at is no struct" },
        .{ "parser.either.tag", parser, ".modifies names parser.either.tag, and parser.either is no struct" },
        .{ "records.count.next", records, ".modifies names records.count.next, and records.count is a pointer; a path names fields of structs alone" },
        .{ "scanner.at", .{ .c_name = "a0", .type_name = "struct p_Records_12 *", .kind = .parameter }, ".modifies names scanner.at, and scanner is a pointer; a path names fields of structs alone" },
        .{ "given.at", .{ .c_name = "a1", .type_name = "struct p_Records_12", .kind = .parameter }, ".modifies names given.at, and given is no var" },
        .{ "fixed.at", .{ .c_name = "t9", .type_name = "struct p_Records_12", .kind = .constant }, ".modifies names fixed.at, and fixed is no var" },
    };
    for (cases) |case| try check(arena, &.{"t0"}, &.{.{ .path = case[0], .place = case[1] }}, .{ .refusal = case[2] });
}
