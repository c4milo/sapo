//! Checks that the `holds` of a loop invariant writes no memory but its own locals (decision 21).
//!
//! CBMC refuses a call in a loop invariant, unless `goto-instrument` gets
//! `--disable-loop-contracts-side-effect-check`. With it, CBMC trusts the function: a `holds` that
//! wrote a global passed with no failure. So the driver reads the C of `holds`, and of each
//! function it calls, and refuses a statement that can write other memory.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");

/// The most functions that the check reads for one `holds`.
pub const functions_max = 1024;

/// The statement that makes a `holds` impure, and why.
pub const Impurity = struct {
    function: []const u8,
    statement: []const u8,
    reason: []const u8,
};

pub const reason_writes = "writes memory other than its own locals";
pub const reason_pointer_call = "calls a function through a pointer";
pub const reason_address = "gives a helper of zig.h a pointer to memory other than its own locals";
pub const reason_atomic = "runs an atomic operation";
pub const reason_no_body = "calls a function that has no body in the C";
pub const reason_too_many = "calls more than 1024 functions";

/// The first statement of `name`, or of a function it calls, that can write memory other than the
/// locals of its function, or null when there is none.
pub fn check(arena: Allocator, text: []const u8, name: []const u8) Allocator.Error!?Impurity {
    var pending: std.ArrayList([]const u8) = .empty;
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    try pending.append(arena, name);
    try seen.put(arena, name, {});
    while (pending.pop()) |current| {
        if (seen.count() > functions_max) return .{ .function = name, .statement = "", .reason = reason_too_many };
        const function = try c_text.find(arena, text, current) orelse
            return .{ .function = current, .statement = "", .reason = reason_no_body };
        var context: Context = .{
            .arena = arena,
            .locals = try c_text.locals(arena, function),
            .pending = &pending,
            .seen = &seen,
        };
        for (function.lines) |line| {
            if (!c_text.is_statement(line)) continue;
            var statements: c_text.Splitter = .{ .text = line, .separator = ';' };
            while (statements.next()) |statement| {
                const reason = try context.check_statement(statement) orelse continue;
                return .{ .function = current, .statement = std.mem.trim(u8, statement, " "), .reason = reason };
            }
        }
    }
    return null;
}

const Context = struct {
    arena: Allocator,
    locals: []const c_text.Variable,
    pending: *std.ArrayList([]const u8),
    seen: *std.StringHashMapUnmanaged(void),

    fn check_statement(context: *Context, statement: []const u8) Allocator.Error!?[]const u8 {
        if (c_text.assignment_target(statement)) |target| {
            if (!context.is_own(target)) return reason_writes;
        }
        var calls: c_text.CallIterator = .{ .statement = statement };
        while (calls.next()) |call| {
            if (try context.check_call(call)) |reason| return reason;
        }
        return null;
    }

    /// Whether `place` is a local of the function, or a part of one.
    fn is_own(context: *const Context, place: []const u8) bool {
        const name = c_text.local_of_place(place) orelse return false;
        return c_text.variable_named(context.locals, name) != null;
    }

    fn check_call(context: *Context, call: c_text.Call) Allocator.Error!?[]const u8 {
        if (c_text.is_local_name(call.name) or c_text.is_parameter_name(call.name)) {
            return reason_pointer_call;
        }
        if (is_assertion(call.name) or is_literal_macro(call.name)) return null;
        if (std.mem.indexOf(u8, call.name, "atomic") != null or std.mem.indexOf(u8, call.name, "cmpxchg") != null) {
            return reason_atomic;
        }
        if (is_memory_call(call.name)) return context.check_destination(call);
        if (std.mem.startsWith(u8, call.name, "zig_")) return context.check_helper(call);
        if (!context.seen.contains(call.name)) {
            try context.seen.put(context.arena, call.name, {});
            try context.pending.append(context.arena, call.name);
        }
        return null;
    }

    /// A helper of zig.h, such as `zig_addo_u32(&t6.f0, t4, t5, UINT8_C(32))`, writes through the
    /// pointers it takes. Each pointer must reach a local of the function.
    fn check_helper(context: *const Context, call: c_text.Call) ?[]const u8 {
        var arguments: c_text.Splitter = .{ .text = call.arguments, .separator = ',' };
        while (arguments.next()) |raw| {
            const argument = std.mem.trim(u8, raw, " ");
            if (argument.len > 0 and argument[0] == '&') {
                if (!context.is_own(argument[1..])) return reason_address;
            } else if (c_text.variable_named(context.locals, argument)) |local| {
                if (std.mem.indexOfScalar(u8, local.type_name, '*') != null) return reason_address;
            }
        }
        return null;
    }

    /// `memcpy`, `memmove` and `memset` write their first argument: `&t3` or `t3.array`.
    fn check_destination(context: *const Context, call: c_text.Call) ?[]const u8 {
        var arguments: c_text.Splitter = .{ .text = call.arguments, .separator = ',' };
        const first = std.mem.trim(u8, arguments.next() orelse "", " ");
        const place = if (first.len > 0 and first[0] == '&') first[1..] else first;
        if (!context.is_own(place)) return reason_writes;
        if (first[0] != '&' and std.mem.indexOf(u8, place, ".array") == null) return reason_writes;
        return null;
    }
};

fn is_assertion(name: []const u8) bool {
    return std.mem.eql(u8, name, "__CPROVER_assert") or std.mem.eql(u8, name, "__CPROVER_assume");
}

/// `UINT8_C`, `INT64_C` and the other macros of `<stdint.h>` that write an integer literal.
fn is_literal_macro(name: []const u8) bool {
    if (!std.mem.endsWith(u8, name, "_C")) return false;
    return std.mem.startsWith(u8, name, "UINT") or std.mem.startsWith(u8, name, "INT");
}

fn is_memory_call(name: []const u8) bool {
    const names = [_][]const u8{ "memcpy", "memmove", "memset" };
    for (names) |known| {
        if (std.mem.eql(u8, name, known)) return true;
    }
    return false;
}

// Tests.

const testing = std.testing;

const pure_holds =
    \\static bool p_holds__345(uintptr_t const a0, struct slice_u8_1 const a1) {
    \\ struct slice_u8_1 const *t1;
    \\ uintptr_t const *t2;
    \\ uintptr_t t3;
    \\ struct tuple_2_u64_u1_2 t6;
    \\ struct slice_u8_1 t0;
    \\ struct arr_2_u8_3 t8;
    \\ bool t7;
    \\ t0 = a1;
    \\ t1 = (struct slice_u8_1 const *)&t0;
    \\ t2 = &t1->len;
    \\ t3 = (*t2);
    \\ t6.f1 = zig_addo_u64(&t6.f0, t3, (uint64_t)a0, UINT8_C(64));
    \\ memcpy(&t8, (*t1).ptr, sizeof(struct arr_2_u8_3));
    \\ if (t6.f1) {
    \\  p_panic__9();
    \\ }
    \\ t7 = t3 <= a0;
    \\ __CPROVER_assert(t7, "assert|5|a = b; (c)"); __CPROVER_assume(t7);
    \\ return t7;
    \\}
    \\static zig_noreturn void p_panic__9(void) {
    \\ (void)0;
    \\ sapo_unrewritten();
    \\ zig_unreachable();
    \\}
    \\void sapo_unrewritten(void) {
    \\  __CPROVER_assert(0, "unrewritten|0|a safety check failed");
    \\  __CPROVER_assume(0);
    \\}
;

test "check passes a holds that writes its own locals and calls functions that do the same" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(null, try check(arena_state.allocator(), pure_holds, "p_holds__345"));
}

/// The reason that `check` gives for a `holds` whose body has `line` after the declarations of
/// `pure_holds`, or null when it gives none.
fn reason_of(arena: Allocator, line: []const u8) !?[]const u8 {
    const text = try std.mem.concat(arena, u8, &.{
        "static bool p_holds__1(uintptr_t const a0, uint32_t (*const a1)(void)) {\n",
        " uint32_t t0;\n uint32_t *t1;\n struct tuple_2_u32_u1_2 t2;\n struct arr_2_u8_3 t3;\n",
        line,
        "\n return true;\n}\n",
    });
    const impurity = try check(arena, text, "p_holds__1") orelse return null;
    return impurity.reason;
}

test "check refuses each statement that can write memory other than the locals" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings(reason_writes, (try reason_of(arena, " lib_count__12 = UINT32_C(1);")).?);
    try testing.expectEqualStrings(reason_writes, (try reason_of(arena, " (*t1) = UINT32_C(1);")).?);
    try testing.expectEqualStrings(reason_writes, (try reason_of(arena, " t1[0] = UINT32_C(1);")).?);
    try testing.expectEqualStrings(reason_writes, (try reason_of(arena, " memcpy(t1, &t0, 4);")).?);
    try testing.expectEqualStrings(reason_writes, (try reason_of(arena, " memset(t3.f0, 0, 4);")).?);
    try testing.expectEqualStrings(reason_pointer_call, (try reason_of(arena, " t0 = a1();")).?);
    try testing.expectEqualStrings(reason_address, (try reason_of(arena, " t2.f1 = zig_addo_u32(&lib_count__12, t0, t0, UINT8_C(32));")).?);
    try testing.expectEqualStrings(reason_address, (try reason_of(arena, " t2.f1 = zig_addo_u32(t1, t0, t0, UINT8_C(32));")).?);
    try testing.expectEqualStrings(reason_atomic, (try reason_of(arena, " t0 = zig_atomicrmw_add_u32(&t0, 1);")).?);
    try testing.expectEqualStrings(reason_no_body, (try reason_of(arena, " t0 = p_extern__4(t0);")).?);
    try testing.expectEqual(null, try reason_of(arena, " memset(t3.array, 0, 2);"));
    try testing.expectEqual(null, try reason_of(arena, " t2.f1 = zig_addo_u32(&t2.f0, t0, t0, UINT8_C(32));"));
}

test "check names the function and the statement that make the holds impure" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text =
        \\static bool p_holds__1(uint32_t const a0) {
        \\ p_count__2(a0);
        \\ return true;
        \\}
        \\static void p_count__2(uint32_t const a0) {
        \\ lib_count__12 = a0;
        \\}
    ;
    const impurity = (try check(arena_state.allocator(), text, "p_holds__1")).?;
    try testing.expectEqualStrings("p_count__2", impurity.function);
    try testing.expectEqualStrings("lib_count__12 = a0", impurity.statement);
}
