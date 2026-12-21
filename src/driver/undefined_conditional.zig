//! The reads of an arm of a conditional expression (decision 58). The C backend writes a comparison
//! of two optionals as one statement: `t2 = t0.is_null || t1.is_null ? t0.is_null == t1.is_null :
//! t0.payload == t1.payload;`. C evaluates one arm, so a check of an arm's read runs only where C
//! evaluates that arm. The payload of a null is undefined, and the statement does not read it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");

/// The conditional expression that is the whole value of a statement.
pub const Conditional = struct {
    condition: []const u8,
    /// The index in the statement of its `?`.
    question: usize,
    /// The index in the statement of its `:`.
    colon: usize,

    /// The condition under which C evaluates the text at `start` of the statement: the condition
    /// of its arm, or null for a read in the condition, which runs on each path.
    pub fn condition_of(conditional: Conditional, arena: Allocator, start: usize) Allocator.Error!?[]const u8 {
        if (start < conditional.question) return null;
        if (start < conditional.colon) return conditional.condition;
        return try std.fmt.allocPrint(arena, "!({s})", .{conditional.condition});
    }
};

/// The conditional expression of `statement` whose text starts at `value_start`, or null. Both
/// marks are outside brackets and strings.
pub fn conditional_of(statement: []const u8, value_start: usize) ?Conditional {
    var nesting: c_reader.Nesting = .{};
    var question: ?usize = null;
    for (statement[value_start..], value_start..) |byte, index| {
        if (!nesting.outside(byte)) continue;
        if (byte == '?' and question == null) question = index;
        const known = question orelse continue;
        if (byte != ':') continue;
        return .{ .condition = std.mem.trim(u8, statement[value_start..known], " "), .question = known, .colon = index };
    }
    return null;
}

// Tests.

const testing = std.testing;

test "condition_of gives the condition of the arm that holds a read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const statement = "t2 = t0.n || t1.n ? t0.n == t1.n : t0.p == t1.p;";
    const found = conditional_of(statement, 4).?;
    try testing.expectEqual(null, try found.condition_of(arena, 5));
    try testing.expectEqualStrings("t0.n || t1.n", (try found.condition_of(arena, 20)).?);
    try testing.expectEqualStrings("!(t0.n || t1.n)", (try found.condition_of(arena, 35)).?);
}

test "conditional_of reads no mark inside brackets or a string" {
    try testing.expectEqual(null, conditional_of("t2 = f(t0 ? t1 : t3);", 4));
    try testing.expectEqual(null, conditional_of("t2 = \"a ? b : c\";", 4));
    try testing.expectEqual(null, conditional_of("t2 = t3 + t4;", 4));
}
