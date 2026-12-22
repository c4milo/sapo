//! Puts the `memset` of a slice under an `if` of the slice's length. Zig sets no byte of an empty
//! slice. Its C writes `if (t1.len != 0)` before a copy, but not before a `memset`. CBMC requires
//! memory that it can write from a `memset` of 0 bytes too, and an empty slice can have none, such
//! as one of `sapo.allocator.alloc(u8, 0)`. The driver edits the statement, and defines no macro
//! named `memset`, since a module can export a function of that name.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// `statement`, or for the `memset` of a slice, the same statement under its `if`.
pub fn guarded(arena: Allocator, statement: []const u8) Allocator.Error![]const u8 {
    const len = slice_len_of(statement) orelse return statement;
    return std.fmt.allocPrint(arena, "if ({s} != 0) {s}", .{ len, statement });
}

/// The length of the slice, `t1.len`, of `memset(t1.ptr, UINT8_C(0), t1.len);` or of
/// `memset(t1.ptr, 0xaa, t1.len * 1);`. Null for another statement: a length that the compiler knows
/// is never 0.
fn slice_len_of(statement: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, statement, "memset(") or !std.mem.endsWith(u8, statement, ");")) return null;
    const arguments = statement[0 .. statement.len - ");".len];
    const start = (std.mem.lastIndexOf(u8, arguments, ", ") orelse return null) + ", ".len;
    const bytes = arguments[start..];
    const count = bytes[0 .. std.mem.indexOf(u8, bytes, " * ") orelse bytes.len];
    return if (std.mem.endsWith(u8, count, ".len")) count else null;
}

// Tests.

const testing = std.testing;

test "guarded puts the memset of a slice under an if, and no other statement" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("if (t1.len != 0) memset(t1.ptr, UINT8_C(0), t1.len);", try guarded(arena, "memset(t1.ptr, UINT8_C(0), t1.len);"));
    try testing.expectEqualStrings("if (t1.len != 0) memset(t1.ptr, 0xaa, t1.len * sizeof(uint32_t));", try guarded(arena, "memset(t1.ptr, 0xaa, t1.len * sizeof(uint32_t));"));
    for ([_][]const u8{
        "memset(&t0, 0xaa, sizeof(struct Pair_1491));",
        "memset(t2, 0, 4);",
        "memset(t2, t3.len, 4);",
        "if (t1.len != 0) memcpy(t1.ptr, t2, t1.len * sizeof(uint8_t));",
        "p_memset__4(t1.ptr, t1.len);",
        "t0 = t1.len;",
    }) |unchanged| try testing.expectEqualStrings(unchanged, try guarded(arena, unchanged));
}
