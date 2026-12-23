//! The values that an automatic proof makes for an argument (decision 31), and which types take
//! one. `sapo.any` gives a value with no pointer in it. A struct, an optional or a slice can also
//! hold slices, as `[]const Header` does when a `Header` holds two strings. Each slice inside then
//! points to memory of its own (decision 62).

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_composite = @import("sapo_composite.zig");
const sapo_replay = @import("sapo_replay.zig");
const sapo_type = @import("sapo_type.zig");

/// The most structs, optionals and slices, one inside the other, of a value that holds a slice.
/// `[]const Header` has three: the slice, the struct and the slice of its field.
pub const levels_max = 4;

/// The most comptime branches that Sapo takes to read the type of an argument. A struct of a few
/// dozen fields passes Zig's default quota of 1,000.
pub const branches_max = 1_000_000;

/// Whether an automatic proof makes a value of `T`.
pub fn is_supported(comptime T: type) bool {
    @setEvalBranchQuota(branches_max);
    return is_supported_within(T, levels_max);
}

fn is_supported_within(comptime T: type, comptime levels: usize) bool {
    if (is_plain(T)) return true;
    if (levels == 0) return false;
    return switch (@typeInfo(T)) {
        .@"struct" => |info| for (info.fields) |field| {
            if (!field.is_comptime and !is_supported_within(field.type, levels - 1)) break false;
        } else true,
        .optional => |optional| is_supported_within(optional.child, levels - 1),
        .pointer => |pointer| pointer.size == .slice and points_to_natural(T) and
            (pointer.sentinel_ptr == null or is_in_new_memory(pointer.child)) and is_supported_within(pointer.child, levels - 1),
        else => false,
    };
}

/// Whether the pointer or the slice `T` can point to a local of the type of its item. A pointer of
/// more alignment cannot.
pub fn points_to_natural(comptime T: type) bool {
    const pointer = @typeInfo(T).pointer;
    if (pointer.address_space != .generic) return false;
    return pointer.alignment == null or pointer.alignment.? <= @alignOf(pointer.child);
}

/// Whether `sapo.any` gives a value of `T`. A type that makes its own values gives one
/// (decision 32).
pub fn is_plain(comptime T: type) bool {
    if (sapo_type.has_any(T)) return true;
    return switch (@typeInfo(T)) {
        .void, .bool, .int, .@"enum" => true,
        .float => |float| float.bits != sapo.x87_float_bits,
        .@"struct" => |info| info.backing_integer != null or are_plain(info.fields),
        .array => |array| is_plain(array.child),
        .vector => |vector| is_plain(vector.child),
        .optional => |optional| is_plain(optional.child),
        .error_union => |error_union| @typeInfo(error_union.error_set).error_set != null and is_plain(error_union.payload),
        .@"union" => |info| info.tag_type != null and are_plain(info.fields),
        else => false,
    };
}

fn are_plain(comptime fields: anytype) bool {
    for (fields) |field| {
        const is_comptime = @hasField(@TypeOf(field), "is_comptime") and field.is_comptime;
        if (!is_comptime and !is_plain(field.type)) return false;
    }
    return true;
}

/// Whether a slice of `T` inside a value points to new memory, an object of its own, as
/// `sapo.any_new_slice` gives. A slice whose elements hold slices points to an array of the proof's
/// frame. New memory has no type, so CBMC would join the pointers of its elements from bytes, and a
/// proof over two structs of two strings then passed 4 GiB.
fn is_in_new_memory(comptime T: type) bool {
    return is_plain(T) and @sizeOf(T) > 0 and @alignOf(T) <= sapo_replay.replay_memory_alignment_max;
}

/// The arrays of the frame that the slices inside a value of `T` point to.
pub fn Storage(comptime T: type, comptime slice_len_max: usize) type {
    @setEvalBranchQuota(branches_max);
    if (is_plain(T)) return void;
    switch (@typeInfo(T)) {
        .@"struct" => |info| {
            var types: [info.fields.len]type = undefined;
            for (info.fields, &types) |field, *Field| Field.* = if (field.is_comptime) void else Storage(field.type, slice_len_max);
            return std.meta.Tuple(&types);
        },
        .optional => |optional| return Storage(optional.child, slice_len_max),
        .pointer => |pointer| return if (is_in_new_memory(pointer.child)) void else struct {
            items: [slice_len_max]pointer.child,
            held: [slice_len_max]Storage(pointer.child, slice_len_max),
        },
        else => comptime unreachable,
    }
}

/// Any value of `T`, for which `is_supported` holds. Each slice inside has any length up to
/// `slice_len_max`, and memory that no other slice shares. A type with a rule keeps it.
pub inline fn any(comptime T: type, comptime slice_len_max: usize, storage: *Storage(T, slice_len_max)) T {
    @setEvalBranchQuota(branches_max);
    if (comptime is_plain(T)) return sapo.any(T);
    switch (@typeInfo(T)) {
        .@"struct" => return any_struct(T, slice_len_max, storage),
        .optional => |optional| {
            sapo_composite.begin(.optional, T);
            defer sapo_composite.end();
            if (sapo.any(bool)) return any(optional.child, slice_len_max, storage);
            return null;
        },
        .pointer => return any_slice(T, slice_len_max, storage),
        else => comptime unreachable,
    }
}

inline fn any_struct(comptime T: type, comptime slice_len_max: usize, storage: *Storage(T, slice_len_max)) T {
    const info = @typeInfo(T).@"struct";
    sapo_composite.begin(if (info.is_tuple) .list else .@"struct", T);
    var value: T = undefined;
    inline for (info.fields, 0..) |field, index| {
        if (field.is_comptime) continue;
        if (!info.is_tuple) sapo_composite.mark_field(field.name);
        @field(value, field.name) = any(field.type, slice_len_max, &storage[index]);
    }
    sapo_composite.end();
    sapo_type.assume_invariant(T, value);
    return value;
}

inline fn any_slice(comptime T: type, comptime slice_len_max: usize, storage: *Storage(T, slice_len_max)) T {
    const pointer = @typeInfo(T).pointer;
    if (comptime pointer.sentinel()) |sentinel| return sapo.any_new_sentinel_slice(pointer.child, sentinel, slice_len_max);
    if (comptime is_in_new_memory(pointer.child)) return sapo.any_new_slice(pointer.child, slice_len_max);
    if (comptime is_plain(pointer.child)) return sapo.any_slice(pointer.child, &storage.items);
    sapo_composite.begin(.slice, T);
    defer sapo_composite.end();
    fill(pointer.child, slice_len_max, &storage.items, &storage.held);
    const len = sapo.any(usize);
    sapo.assume(len <= slice_len_max);
    return storage.items[0..len];
}

/// Gives each element of `items` any value, whose slices take the memory of `held`. The driver
/// gives its loop a bound of its own, as it does for `sapo_composite.fill` (decision 53).
fn fill(comptime T: type, comptime slice_len_max: usize, items: []T, held: []Storage(T, slice_len_max)) void {
    for (items, held) |*item, *storage| item.* = any(T, slice_len_max, storage);
}

const testing = std.testing;
const sapo_automatic = @import("sapo_automatic.zig");
const replay_taken = sapo_replay.replay_taken;

test "a wide struct stays within Zig's quota of comptime branches" {
    const count = 400;
    const Wide = std.meta.Tuple(&(.{struct { index: usize, name: []const u8 }} ** count));
    try testing.expect(comptime is_supported([]const Wide));
    const Proof = struct {
        var wide: Wide = undefined;
        fn run() void {
            var storage: Storage(Wide, 1) = undefined;
            wide = any(Wide, 1, &storage);
        }
    };
    const inputs = [_]u64{ 7, 'n', 1 } ** count;
    try testing.expectEqual(inputs.len, replay_taken(Proof.run, &inputs));
    try testing.expectEqualStrings("n", Proof.wide[count - 1].name);
}

const Header = struct { name: []const u8, value: []const u8 };
const Text = struct { bytes: [:0]const u8, kind: enum { plain, coded } };
/// Five levels: a struct, a slice, a struct, a slice and a slice.
const Deep = struct { rows: []const struct { cells: []const []const u8 } };
const Tree = struct { children: []const Tree };

test "is_supported takes structs, optionals and slices of values to four levels" {
    inline for (.{ u8, Header, ?Header, []const Header, ?[]const Header, []const []const u8, []u16, Text, ?[:0]const u8, struct { u8, []const u8 }, []const []const Header, struct { comptime tag: *const u8 = &0, name: []const u8 } }) |T| {
        try testing.expect(comptime is_supported(T));
    }
    inline for (.{ ?[]const ?Header, Deep, Tree, []const Tree }) |T| try testing.expect(comptime !is_supported(T));
}

test "is_supported refuses a slice of more alignment, a string of no bits, and each other pointer" {
    inline for (.{ []align(8) const u8, [:0]const u0, *const u8, [*]const u8, [*:0]const u8, *const fn () void, std.mem.Allocator, [2][]const u8, union(enum) { text: []const u8 } }) |T| {
        try testing.expect(comptime !is_supported(struct { held: T }));
    }
}

test "any gives each slice inside a value memory of its own" {
    const Proof = struct {
        var headers: []const Header = &.{};
        var texts: [2]?Text = .{ null, null };
        var header_storage: Storage([]const Header, 2) = undefined;
        var text_storage: [2]Storage(?Text, 2) = undefined;
        fn run() void {
            headers = any([]const Header, 2, &header_storage);
            for (&texts, &text_storage) |*text, *storage| text.* = any(?Text, 2, storage);
        }
    };
    const inputs = [_]u64{ 'a', 'b', 2, 'c', 'd', 1, 'e', 'f', 0, 'g', 'h', 2, 2, 0, 1, 'i', 'j', 1, 1 };
    try testing.expectEqual(inputs.len, replay_taken(Proof.run, &inputs));
    try testing.expectEqual(2, Proof.headers.len);
    try testing.expectEqualStrings("ab", Proof.headers[0].name);
    try testing.expectEqualStrings("c", Proof.headers[0].value);
    try testing.expectEqualStrings("", Proof.headers[1].name);
    try testing.expectEqualStrings("gh", Proof.headers[1].value);
    try testing.expectEqual(null, Proof.texts[0]);
    try testing.expectEqualSentinel(u8, 0, "i", Proof.texts[1].?.bytes);
    try testing.expectEqual(.coded, Proof.texts[1].?.kind);
}

test "any gives the slices of two tables memory of their own" {
    const Proof = struct {
        var tables: []const []const Header = &.{};
        var storage: Storage([]const []const Header, 2) = undefined;
        fn run() void {
            tables = any([]const []const Header, 2, &storage);
        }
    };
    const header = [_]u64{ 'a', 0, 1, 0, 0, 0 };
    const other = [_]u64{ 'b', 0, 1, 0, 0, 0 };
    const inputs = header ** 2 ++ .{1} ++ other ** 2 ++ .{ 2, 2 };
    try testing.expectEqual(inputs.len, replay_taken(Proof.run, &inputs));
    try testing.expectEqualStrings("a", Proof.tables[0][0].name);
    try testing.expectEqualStrings("b", Proof.tables[1][1].name);
    try testing.expectEqual(1, Proof.tables[0].len);
}

/// A text whose rule counts its calls.
const Ruled = struct {
    bytes: []const u8,
    var calls: u32 = 0;

    pub fn sapo_invariant(text: Ruled) bool {
        calls += 1;
        return text.bytes.len > 0;
    }
};

test "any keeps the rule of a type that holds a slice" {
    const Proof = struct {
        fn run() void {
            var storage: Storage(Ruled, 1) = undefined;
            _ = any(Ruled, 1, &storage);
        }
    };
    Ruled.calls = 0;
    try testing.expectEqual(2, replay_taken(Proof.run, &.{ 'a', 1 }));
    try testing.expectEqual(1, Ruled.calls);
}

/// A module of the tests whose functions take values that hold slices (decision 62).
const Rows = struct {
    pub const Row = struct { name: []const u8, count: u8 };
    pub const Table = struct { rows: []const Row };
    pub var seen: [4]usize = .{ 0, 0, 0, 0 };

    pub fn total(rows: []const Row, extra: ?[]const u8, one: *Table) void {
        seen = .{ rows.len, rows[1].name.len, extra.?.len, one.rows[0].count };
        one.rows = &.{};
    }
};

test "a proof makes an argument that holds slices, and a pointer to one" {
    try testing.expectEqualStrings("", comptime sapo_automatic.refusal(@TypeOf(Rows.total)) orelse "");
    inline for (.{ [*]const Rows.Row, [*c]Rows.Row, *align(16) Rows.Row, *align(16) u32, []align(16) const u32, *const []const []const []const Rows.Row }) |T| {
        try testing.expectEqualStrings("Sapo makes no argument of type " ++ @typeName(T), comptime sapo_automatic.refusal(fn (T) void) orelse "");
    }
    const Set = sapo_automatic.AutomaticWith(Rows, .{ .slice_len_max = 2 }, .{});
    const inputs = [_]u64{ 'a', 'b', 1, 5, 'c', 'd', 2, 6, 2, 1, 'e', 'f', 1, 'g', 'h', 0, 9, 'i', 'j', 0, 8, 1 };
    try testing.expectEqual(inputs.len, replay_taken(Set.proof("total"), &inputs));
    try testing.expectEqual([4]usize{ 2, 2, 1, 9 }, Rows.seen);
}
