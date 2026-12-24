//! The counter of a Zig `for` loop in the C (decision 72): the passes that the loop finished. The C
//! backend keeps the counter in a local of its own, and gives it no debug name:
//!
//! ```c
//! t3 = (uintptr_t)0ul;
//! zig_loop_18:
//! t7 = t3;
//! ...
//! t7 = t7 + (uintptr_t)1ul;
//! t3 = t7;
//! goto zig_loop_18;
//! ```
//!
//! A `while` loop with no safety checks can have this shape too, but its `var` has a debug name.

const std = @import("std");
const c_text = @import("c_text.zig");
const loops = @import("loops.zig");

const zero = "(uintptr_t)0ul";
const plus_one = " + (uintptr_t)1ul";

/// The C local that holds the passes that `loop` finished, each time the loop starts a pass, or null
/// when `loop` is no `for` loop. The C type of the local is `uintptr_t`.
pub fn counter_of(function: c_text.Function, loop: loops.Loop) ?[]const u8 {
    const body = function.lines[loop.head + 1 .. loop.back_edge];
    const copy = first_statement(body) orelse return null;
    const counter = value_of(copy) orelse return null;
    const local = c_text.assignment_target(copy) orelse return null;
    if (!c_text.is_local_name(counter) or !c_text.is_local_name(local)) return null;
    if (!ends_with_step(body, counter, local)) return null;
    return if (starts_at_zero(function.lines[0..loop.head], counter)) counter else null;
}

/// Whether the last two statements of `body` add one to `local` and copy it to `counter`.
fn ends_with_step(body: []const []const u8, counter: []const u8, local: []const u8) bool {
    const last = last_statement(body) orelse return false;
    if (!assigns(body[last], counter, local)) return false;
    const step = body[last_statement(body[0..last]) orelse return false];
    const sum = value_of(step) orelse return false;
    return is_target(step, local) and std.mem.endsWith(u8, sum, plus_one) and std.mem.eql(u8, sum[0 .. sum.len - plus_one.len], local);
}

/// Whether the last statement of `lines` that sets `counter` sets it to zero, and no debug comment
/// after it gives the local the name of a `var`.
fn starts_at_zero(lines: []const []const u8, counter: []const u8) bool {
    var index = lines.len;
    while (index > 0) {
        index -= 1;
        if (!c_text.is_statement(lines[index]) or !is_target(lines[index], counter)) continue;
        return assigns(lines[index], counter, zero) and !is_named(lines[index + 1 ..]);
    }
    return false;
}

/// Whether the first line of `lines` that is no `#line` gives a `var` its debug name.
fn is_named(lines: []const []const u8) bool {
    for (lines) |line| {
        if (std.mem.startsWith(u8, line, "#line")) continue;
        return std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "/* dbg_var_ptr:");
    }
    return false;
}

fn first_statement(lines: []const []const u8) ?[]const u8 {
    for (lines) |line| {
        if (c_text.is_statement(line)) return line;
    }
    return null;
}

/// The index of the last statement of `lines`.
fn last_statement(lines: []const []const u8) ?usize {
    var index = lines.len;
    while (index > 0) {
        index -= 1;
        if (c_text.is_statement(lines[index])) return index;
    }
    return null;
}

fn assigns(statement: []const u8, target: []const u8, value: []const u8) bool {
    return is_target(statement, target) and std.mem.eql(u8, value_of(statement) orelse return false, value);
}

fn is_target(statement: []const u8, target: []const u8) bool {
    return std.mem.eql(u8, c_text.assignment_target(statement) orelse return false, target);
}

/// `t3` of ` t7 = t3;`, or null when the statement assigns nothing.
fn value_of(statement: []const u8) ?[]const u8 {
    const target = c_text.assignment_target(statement) orelse return null;
    const text = std.mem.trim(u8, statement, " ;");
    return std.mem.trimStart(u8, text[target.len..], " =");
}

// Tests.

const testing = std.testing;

/// The C of `for (0..a1) |index| { while (true) { ... } }`, whose inner loop has no safety checks.
const scan =
    \\static uintptr_t p_scan__9(struct slice_u8_1 const a0, uintptr_t const a1) {
    \\ uintptr_t t0;
    \\ t0 = (uintptr_t)4ul;
    \\#line 4 "/w/p.zig"
    \\ t0 = (uintptr_t)0ul;
    \\#line 5 "/w/p.zig"
    \\ /* file:2:5 */
    \\ t4 = a1;
    \\ zig_loop_18:
    \\#line 5 "/w/p.zig"
    \\ t1 = t0;
    \\ t2 = t1;
    \\ if (t3) {
    \\  t5 = (uintptr_t)0ul;
    \\#line 6 "/w/p.zig"
    \\  /* dbg_var_ptr:cell */
    \\  zig_loop_29:
    \\  t6 = t5;
    \\  t6 = t6 + (uintptr_t)1ul;
    \\  t5 = t6;
    \\  goto zig_loop_29;
    \\ }
    \\
    \\zig_block_1:;
    \\#line 5 "/w/p.zig"
    \\ t1 = t1 + (uintptr_t)1ul;
    \\ t0 = t1;
    \\ goto zig_loop_18;
    \\}
;

/// The counters of the two loops of `scan` once `new` replaces `old` in it.
fn expect_counters(old: []const u8, new: []const u8, outer: ?[]const u8, inner: ?[]const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(1, std.mem.count(u8, scan, old));
    const changed = try std.mem.replaceOwned(u8, arena, scan, old, new);
    const function = (try c_text.find(arena, changed, "p_scan__9")).?;
    const found = try loops.of_function(arena, function);
    try testing.expectEqualDeep(outer, counter_of(function, found[0]));
    try testing.expectEqualDeep(inner, counter_of(function, found[1]));
}

test "counter_of gives the counter of a for loop, and none for a while loop of the same shape" {
    try expect_counters("t4 = a1;", "t4 = a1;", "t0", null);
    try expect_counters("  /* dbg_var_ptr:cell */\n", "", "t0", "t5");
}

test "counter_of gives none when a statement of the counter has another form" {
    try expect_counters("t1 = t0;", "t1 = a1;", null, null);
    try expect_counters("t1 = t0;", "t1.len = t0;", null, null);
    try expect_counters("t0 = t1;", "t0 = t2;", null, null);
    try expect_counters("t0 = t1;", "t4 = t1;", null, null);
    try expect_counters("t1 = t1 + (uintptr_t)1ul;", "t1 = t1 + (uintptr_t)2ul;", null, null);
    try expect_counters("t1 = t1 + (uintptr_t)1ul;", "t1 = t2 + (uintptr_t)1ul;", null, null);
    try expect_counters("t1 = t1 + (uintptr_t)1ul;", "t2 = t1 + (uintptr_t)1ul;", null, null);
    try expect_counters(" t0 = (uintptr_t)0ul;", " t0 = (uintptr_t)1ul;", null, null);
    try expect_counters(" t4 = a1;", " t0 = a1;", null, null);
}

test "counter_of gives none when a statement keeps the counter or its copy in no local" {
    for ([_][2][]const u8{ .{ "t0", "(*t8)" }, .{ "t1", "t9.f0" } }) |change| {
        var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const changed = try std.mem.replaceOwned(u8, arena, scan, change[0], change[1]);
        const function = (try c_text.find(arena, changed, "p_scan__9")).?;
        const found = try loops.of_function(arena, function);
        try testing.expectEqual(null, counter_of(function, found[0]));
    }
}
