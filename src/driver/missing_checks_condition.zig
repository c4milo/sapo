//! Writes the C condition that a value is one that its enum or its error set names (decision 63). It
//! is a piece of `missing_checks.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const legal = @import("legal.zig");
const llvm_ir = @import("llvm_ir.zig");
const locate = @import("locate.zig");

/// The most bits of a tag whose numbers the C can compare with a literal.
const tag_bits_max = 64;

/// The errors that a C names, as `zig_error_One`.
pub const Errors = std.StringHashMapUnmanaged(void);

/// The condition that `operand` holds one of `names`, or null for a tag that C cannot compare with
/// a literal.
pub fn of_enum(arena: Allocator, operand: []const u8, names: llvm_ir.Names, is_signed: bool) Allocator.Error!?[]const u8 {
    if (names.bits == 0 or names.bits > tag_bits_max or names.values.len == 0) return null;
    const values = try arena.alloc(i128, names.values.len);
    const unused: u7 = @intCast(128 - names.bits);
    for (values, names.values) |*value, bits| {
        const shifted = bits << unused;
        value.* = if (is_signed) @as(i128, @bitCast(shifted)) >> unused else @intCast(shifted >> unused);
    }
    std.mem.sort(i128, values, {}, std.sort.asc(i128));
    var ranges: std.ArrayList(legal.Range) = .empty;
    for (values) |value| {
        if (ranges.items.len > 0 and value == ranges.getLast().high + 1) {
            ranges.items[ranges.items.len - 1].high = value;
        } else try ranges.append(arena, .{ .low = value, .high = value });
    }
    return try legal.condition(arena, operand, ranges.items);
}

/// The condition that `code` is one of `errors`, or 0, which an error union with no error holds.
/// An error that the C does not name, as `named` tells, is one that no code of the proofs returns.
pub fn of_errors(arena: Allocator, code: []const u8, is_union: bool, errors: []const []const u8, named: *const Errors) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(arena, "({s}", .{if (is_union) try std.fmt.allocPrint(arena, "{s} == 0", .{code}) else "0"});
    for (errors) |name| {
        const c_name = try std.mem.concat(arena, u8, &.{ "zig_error_", try locate.c_ident(arena, name) });
        if (named.contains(c_name)) try out.print(arena, " || {s} == {s}", .{ code, c_name });
    }
    try out.append(arena, ')');
    return out.items;
}

const testing = std.testing;

test "of_enum reads the bits of a tag with its sign and without it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const names: llvm_ir.Names = .{ .values = &.{ @bitCast(@as(i128, -1)), 0 }, .bits = 3 };
    try testing.expectEqualStrings("((t1 >= -1LL && t1 <= 0LL))", (try of_enum(arena, "t1", names, true)).?);
    try testing.expectEqualStrings("((t1 >= 0LL && t1 <= 0LL) || (t1 >= 7LL && t1 <= 7LL))", (try of_enum(arena, "t1", names, false)).?);
}
