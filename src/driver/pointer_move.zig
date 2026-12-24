//! Rewrites the move of a pointer by a count of items into C's own arithmetic of pointers (decision
//! 74). Zig's C backend moves each pointer through an integer. CBMC 6.11.0 can lose the object of
//! such a pointer where two paths meet. A write through the pointer then changes no byte, and a proof
//! of a false property passes.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The end of the cast to the type of the pointer, then the start of the address as an integer.
const through_integer = ")(((uintptr_t)";
/// The same, with the address as a pointer to bytes. The count that follows is a count of bytes.
const through_bytes = ")(((uint8_t *)";

/// Rewrites `statement` when it assigns a moved pointer, as `t8 = (T *)(((uintptr_t)t8) +
/// (t4*sizeof(T)));`, and returns null for each other statement (design §3).
pub fn rewrite(arena: Allocator, statement: []const u8) Allocator.Error!?[]const u8 {
    const value = std.mem.indexOf(u8, statement, " = (") orelse return null;
    const start = std.mem.indexOfPos(u8, statement, value, through_integer) orelse return null;
    const rest = statement[start + through_integer.len ..];
    if (std.mem.indexOf(u8, rest, "*sizeof(") == null) return null;
    return try std.mem.concat(arena, u8, &.{ statement[0..start], through_bytes, rest });
}

const testing = std.testing;

test "rewrite moves a pointer by bytes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][2][]const u8{
        .{
            "t8 = (uint8_t *)(((uintptr_t)t8) + ((uintptr_t)4ul*sizeof(uint8_t)));",
            "t8 = (uint8_t *)(((uint8_t *)t8) + ((uintptr_t)4ul*sizeof(uint8_t)));",
        },
        .{
            "t3 = (struct s_4 const *)(((uintptr_t)a0) - (t5*sizeof(struct s_4)));",
            "t3 = (struct s_4 const *)(((uint8_t *)a0) - (t5*sizeof(struct s_4)));",
        },
        .{
            "t6 = (uint8_t const *)(((uintptr_t)((uint8_t const *)((struct arr_3 const *)&__anon_5))) + (t2*sizeof(uint8_t)));",
            "t6 = (uint8_t const *)(((uint8_t *)((uint8_t const *)((struct arr_3 const *)&__anon_5))) + (t2*sizeof(uint8_t)));",
        },
        .{
            "t14 = (uint32_t (**)(uint32_t))(((uintptr_t)t8) + (t6*sizeof(uint32_t (*)(uint32_t))));",
            "t14 = (uint32_t (**)(uint32_t))(((uint8_t *)t8) + (t6*sizeof(uint32_t (*)(uint32_t))));",
        },
    }) |pair| try testing.expectEqualStrings(pair[1], (try rewrite(arena, pair[0])).?);
}

test "rewrite leaves each other statement" {
    for ([_][]const u8{
        "t8 = (uintptr_t)t13 >= (uintptr_t)t14;",
        "t5 = (uintptr_t)t3;",
        "t5 = t5 + (uintptr_t)4ul;",
        "t3 = (uint8_t *)t5;",
        "t3 = (uint8_t *)(((uintptr_t)t5));",
        "f__4((uint8_t *)(((uintptr_t)t8) + (t4*sizeof(uint8_t))));",
    }) |statement| try testing.expectEqual(null, try rewrite(testing.failing_allocator, statement));
}
