//! The loops of a C function, the locals that each one writes, and the C local that holds a Zig
//! value (decision 21, design §3). The C backend writes a loop as a label, `zig_loop_11:`, and
//! one `goto zig_loop_11;` back to it. It writes the labels in the order of the Zig source.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");

/// The prefix of the label that starts a loop.
pub const label_prefix = "zig_loop_";
/// What starts the C loop over the lanes of a vector operation. No loop of Zig is a C `for`, and
/// the C backend closes the loop with a `}` of the same indentation (decision 53).
const lanes_prefix = "for (";

pub const Loop = struct {
    /// The label of the loop's head, such as `zig_loop_11`.
    label: []const u8,
    /// The indexes, in the body, of the label's line and of the line of the goto back to it.
    head: usize,
    back_edge: usize,
    /// The loop's number in CBMC's goto program. CBMC numbers the loops of a function in the order
    /// of their gotos back, so an inner loop comes before the loop that holds it. A loop over the
    /// lanes of a vector operation takes a number too.
    goto_id: u32,
};

pub const Error = error{LoopShape} || Allocator.Error;

/// The loops of `function`, in the order of their labels, which is the order of the Zig source.
pub fn of_function(arena: Allocator, function: c_text.Function) Error![]const Loop {
    var loops: std.ArrayList(Loop) = .empty;
    for (function.lines, 0..) |line, index| {
        const label = label_of(line) orelse continue;
        try loops.append(arena, .{ .label = label, .head = index, .back_edge = 0, .goto_id = 0 });
    }
    try number(loops.items, function.lines);
    for (loops.items) |loop| {
        if (loop.back_edge == 0) return error.LoopShape;
    }
    return loops.items;
}

/// Gives each of `loops` its goto back and its number.
fn number(loops: []Loop, lines: []const []const u8) error{LoopShape}!void {
    var goto_id: u32 = 0;
    var index: usize = 0;
    while (index < lines.len) : (index += 1) {
        if (starts_lanes(lines[index])) {
            index = try end_of_lanes(lines, index);
            goto_id += 1;
            continue;
        }
        const target = goto_target(lines[index]) orelse continue;
        const loop = loop_named(loops, target) orelse continue;
        if (loop.back_edge != 0 or index < loop.head) return error.LoopShape;
        loop.back_edge = index;
        loop.goto_id = goto_id;
        goto_id += 1;
    }
}

/// Whether `line` starts a loop over the lanes of a vector operation.
pub fn starts_lanes(line: []const u8) bool {
    return std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), lanes_prefix);
}

/// The index of the `}` that closes the loop at `start`: the first one of the same indentation.
pub fn end_of_lanes(lines: []const []const u8, start: usize) error{LoopShape}!usize {
    const indentation = lines[start].len - std.mem.trimStart(u8, lines[start], " ").len;
    for (lines[start + 1 ..], start + 1..) |line, index| {
        if (line.len == indentation + 1 and std.mem.eql(u8, std.mem.trimStart(u8, line, " "), "}")) return index;
    }
    return error.LoopShape;
}

/// The label that `line` defines when it is a loop's label: ` zig_loop_11:`.
fn label_of(line: []const u8) ?[]const u8 {
    const text = std.mem.trim(u8, line, " ");
    if (!std.mem.startsWith(u8, text, label_prefix) or !std.mem.endsWith(u8, text, ":")) return null;
    return text[0 .. text.len - 1];
}

/// The loop label that `line` jumps to: ` goto zig_loop_11;`.
fn goto_target(line: []const u8) ?[]const u8 {
    const text = std.mem.trim(u8, line, " ");
    const prefix = "goto " ++ label_prefix;
    if (!std.mem.startsWith(u8, text, prefix) or !std.mem.endsWith(u8, text, ";")) return null;
    return text["goto ".len .. text.len - 1];
}

fn loop_named(loops: []Loop, label: []const u8) ?*Loop {
    for (loops) |*loop| {
        if (std.mem.eql(u8, loop.label, label)) return loop;
    }
    return null;
}

/// The locals that `loop` writes: the target of each assignment in it, and each local whose
/// address it takes. A pointer to a local lets a call write the local.
pub fn written(arena: Allocator, function: c_text.Function, loop: Loop) Allocator.Error![]const []const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (function.lines[loop.head .. loop.back_edge + 1]) |line| {
        if (!c_text.is_statement(line)) continue;
        var statements: c_text.Splitter = .{ .text = line, .separator = ';' };
        while (statements.next()) |statement| {
            if (c_text.assignment_target(statement)) |target| try add_local(arena, &names, target);
            var addresses: c_text.AddressIterator = .{ .statement = statement };
            while (addresses.next()) |place| try add_local(arena, &names, place);
        }
    }
    return names.items;
}

fn add_local(arena: Allocator, names: *std.ArrayList([]const u8), place: []const u8) Allocator.Error!void {
    const name = c_text.local_of_place(place) orelse return;
    for (names.items) |known| {
        if (std.mem.eql(u8, known, name)) return;
    }
    try names.append(arena, name);
}

/// Where the C holds a Zig `var` or `const`.
pub const Storage = union(enum) {
    /// The C local that holds a `var`. The loop may write it.
    variable: []const u8,
    /// The C local that holds a `const`. The C backend can reuse the local for another value
    /// once the Zig code no longer reads the `const`.
    constant: []const u8,
    /// No debug comment names the value before the loop.
    missing,
    /// Two debug comments before the loop name the value.
    ambiguous,
    /// The statement before the debug comment has a shape that sapo does not read.
    unsupported,
};

/// The C local of the Zig value `name` that the function declares before the line `before`. The
/// C backend writes `/* dbg_var_ptr:<name> */` after the statement that sets a `var`, and
/// `/* dbg_var_val:<name> */` after a statement that takes the address of a `const`.
pub fn storage_of(function: c_text.Function, before: usize, name: []const u8) Storage {
    var found: ?Storage = null;
    for (function.lines[0..before], 0..) |line, index| {
        const pointer = is_debug_comment(line, "dbg_var_ptr:", name);
        if (!pointer and !is_debug_comment(line, "dbg_var_val:", name)) continue;
        if (found != null) return .ambiguous;
        const statement = statement_before(function.lines[0..index]) orelse return .unsupported;
        found = if (pointer) var_storage(function.lines[0..index], statement) else const_storage(statement);
    }
    return found orelse .missing;
}

fn is_debug_comment(line: []const u8, kind: []const u8, name: []const u8) bool {
    const text = std.mem.trim(u8, line, " ");
    if (!std.mem.startsWith(u8, text, "/* ") or !std.mem.endsWith(u8, text, " */")) return false;
    const inner = text["/* ".len .. text.len - " */".len];
    return std.mem.startsWith(u8, inner, kind) and std.mem.eql(u8, inner[kind.len..], name);
}

/// The last line of `lines` that is not a `#line`, or null when it is no statement.
fn statement_before(lines: []const []const u8) ?[]const u8 {
    var index = lines.len;
    while (index > 0) {
        index -= 1;
        if (std.mem.startsWith(u8, lines[index], "#line")) continue;
        if (!c_text.is_statement(lines[index])) return null;
        return std.mem.trim(u8, lines[index], " ;");
    }
    return null;
}

/// The local of a `var` that `statement`, the last of `lines`, sets.
///
/// - `t1 = UINT32_C(0)`: the `var` lives in `t1`.
/// - `t0.tag = UINT8_C(1)` and `(*t2) = a0`: the last field of a struct, a union, an optional or an
///   array, which the C backend can set through a pointer into the local.
/// - `memset(&t0, 0xaa, sizeof(struct p_Pair_1))`: the `var` starts as `undefined`.
fn var_storage(lines: []const []const u8, statement: []const u8) Storage {
    const place = filled_place(statement) orelse c_text.assignment_target(statement) orelse return .unsupported;
    return .{ .variable = local_behind(lines, place) orelse return .unsupported };
}

/// `t0` of `memset(&t0, 0xaa, 24)`, or null for another statement.
fn filled_place(statement: []const u8) ?[]const u8 {
    const prefix = "memset(&";
    if (!std.mem.startsWith(u8, statement, prefix)) return null;
    const end = std.mem.indexOfScalarPos(u8, statement, prefix.len, ',') orelse return null;
    return statement[prefix.len..end];
}

/// The local that holds `place`. A place through a pointer leads to the place whose address the
/// pointer last took, in the lines before: `(*t2)` to `t1->at` by `t2 = (uintptr_t *)&t1->at`.
fn local_behind(lines: []const []const u8, place: []const u8) ?[]const u8 {
    var current = place;
    var end = lines.len;
    while (c_text.local_of_place(current) == null) {
        const pointer = c_text.pointer_of_place(current) orelse return null;
        while (end > 0) {
            end -= 1;
            const line = std.mem.trim(u8, lines[end], " ;");
            if (std.mem.eql(u8, c_text.assignment_target(line) orelse continue, pointer)) break;
        } else return null;
        const taken = std.mem.trim(u8, lines[end], " ;");
        const at = std.mem.indexOfScalar(u8, taken, '&') orelse return null;
        current = taken[at + 1 ..];
    }
    return c_text.local_of_place(current);
}

/// `t7 = (struct slice_u8_1 const *)&t6`: the `const` lives in `t6`.
fn const_storage(statement: []const u8) Storage {
    _ = c_text.assignment_target(statement) orelse return .unsupported;
    const at = std.mem.lastIndexOfScalar(u8, statement, '&') orelse return .unsupported;
    const operand = statement[at + 1 ..];
    if (!c_text.is_local_name(operand)) return .unsupported;
    return .{ .constant = operand };
}

// Tests.

const testing = std.testing;

/// The C of a function with a `while` loop that holds a `for` loop, and a loop after them.
const nested =
    \\static uint32_t p_nested__341(uint8_t const a0, uint8_t const a1) {
    \\ uint32_t t0;
    \\ uint8_t t1;
    \\ struct slice_u8_1 t5;
    \\ struct slice_u8_1 const *t6;
    \\ struct tuple_2_u32_u1_2 t9;
    \\ t0 = UINT32_C(0);
    \\#line 4 "/w/p.zig"
    \\ /* dbg_var_ptr:total */
    \\ t1 = UINT8_C(0);
    \\ /* dbg_var_ptr:row */
    \\ t6 = (struct slice_u8_1 const *)&t5;
    \\ /* dbg_var_val:bytes */
    \\ zig_loop_11:
    \\ if (t1 < a0) {
    \\  zig_loop_29:
    \\  t9.f1 = zig_addo_u32(&t9.f0, t0, UINT32_C(1), UINT8_C(32));
    \\  t0 = t9.f0;
    \\  goto zig_loop_29;
    \\  t1 = t1 + UINT8_C(1);
    \\  goto zig_loop_11;
    \\ }
    \\ zig_loop_73:
    \\ t1 = (*t6).len;
    \\ goto zig_loop_73;
    \\ return t0;
    \\}
;

test "of_function gives the loops in source order, with CBMC's numbers in back-edge order" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const function = (try c_text.find(arena, nested, "p_nested__341")).?;
    const loops = try of_function(arena, function);
    try testing.expectEqual(3, loops.len);
    try testing.expectEqualStrings("zig_loop_11", loops[0].label);
    try testing.expectEqualStrings("zig_loop_29", loops[1].label);
    try testing.expectEqualStrings("zig_loop_73", loops[2].label);
    try testing.expectEqual(1, loops[0].goto_id);
    try testing.expectEqual(0, loops[1].goto_id);
    try testing.expectEqual(2, loops[2].goto_id);
    try testing.expectEqual(12, loops[0].head);
    try testing.expectEqual(19, loops[0].back_edge);
}

test "of_function counts each loop over the lanes of a vector operation, as CBMC does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\static uint8_t p_lanes__1(uint8_t const a0) {
        \\ for (t1 = (uintptr_t)0ul; t1 < (uintptr_t)16ul; t1 += (uintptr_t)1ul) {
        \\#line 4 "/w/p.zig"
        \\  t2.array[t1] = a0;
        \\ }
        \\ zig_loop_5:
        \\ if (t3) {
        \\  for (t1 = (uintptr_t)0ul; t1 < (uintptr_t)16ul; t1 += (uintptr_t)1ul) {
        \\   t4.array[t1] = t2.array[t1] == t5.array[t1];
        \\  }
        \\  goto zig_loop_5;
        \\ }
        \\ zig_loop_9:
        \\ goto zig_loop_9;
        \\}
    ;
    const loops = try of_function(arena, (try c_text.find(arena, text, "p_lanes__1")).?);
    try testing.expectEqual(2, loops.len);
    try testing.expectEqual(2, loops[0].goto_id);
    try testing.expectEqual(3, loops[1].goto_id);
}

test "of_function refuses a loop over lanes that no line closes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const open = "static void p_f__1(void) {\n for (t1 = 0ul; t1 < 16ul; t1 += 1ul) {\n  }\n return;\n}\n";
    try testing.expectError(error.LoopShape, of_function(arena, (try c_text.find(arena, open, "p_f__1")).?));
}

test "of_function refuses a loop with two gotos back, or with none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const twice = "static void p_f__1(void) {\n zig_loop_1:\n goto zig_loop_1;\n goto zig_loop_1;\n}\n";
    try testing.expectError(error.LoopShape, of_function(arena, (try c_text.find(arena, twice, "p_f__1")).?));
    const none = "static void p_f__1(void) {\n zig_loop_1:\n return;\n}\n";
    try testing.expectError(error.LoopShape, of_function(arena, (try c_text.find(arena, none, "p_f__1")).?));
}

test "written gives the locals that a loop assigns or takes the address of, and no pointee" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const function = (try c_text.find(arena, nested, "p_nested__341")).?;
    const loops = try of_function(arena, function);
    const outer = try written(arena, function, loops[0]);
    try testing.expectEqual(3, outer.len);
    try testing.expectEqualStrings("t9", outer[0]);
    try testing.expectEqualStrings("t0", outer[1]);
    try testing.expectEqualStrings("t1", outer[2]);
    const last = try written(arena, function, loops[2]);
    try testing.expectEqual(1, last.len);
    try testing.expectEqualStrings("t1", last[0]);
}

test "storage_of finds the local of a var and of a const before the loop" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const function = (try c_text.find(arena, nested, "p_nested__341")).?;
    const head = (try of_function(arena, function))[0].head;
    try testing.expectEqualStrings("t0", storage_of(function, head, "total").variable);
    try testing.expectEqualStrings("t1", storage_of(function, head, "row").variable);
    try testing.expectEqualStrings("t5", storage_of(function, head, "bytes").constant);
    try testing.expectEqual(.missing, storage_of(function, head, "column"));
    try testing.expectEqual(.missing, storage_of(function, 3, "total"));
}

test "storage_of finds the local of a var that the C sets field by field" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\static void p_f__1(struct slice_u8_1 const a0) {
        \\ t1 = (struct p_Pair_1 *)&t9.pair;
        \\ t1 = (struct p_Pair_1 *)&t0.pair;
        \\ t2 = (struct slice_u8_1 *)&t1->bytes;
        \\ (*t2) = a0;
        \\ t2 = (uintptr_t *)&t1->at;
        \\ t1 = (struct p_Pair_1 *)&t9.pair;
        \\#line 4 "/w/p.zig"
        \\ (*t2) = (uintptr_t)0ul;
        \\ /* dbg_var_ptr:deep */
        \\ t1 = (struct p_Pair_1 *)&t8.pair;
        \\ t3 = &t4.array[(uintptr_t)1ul];
        \\ (*t3) = (uintptr_t)0ul;
        \\ /* dbg_var_ptr:items */
        \\ t5.tag = UINT8_C(1);
        \\ /* dbg_var_ptr:state */
        \\ memset(&t6, 0xaa, sizeof(struct p_Pair_1));
        \\ /* dbg_var_ptr:later */
        \\ (*t7) = UINT8_C(1);
        \\ /* dbg_var_ptr:unknown */
        \\ t7 = a1;
        \\ (*t7) = UINT8_C(1);
        \\ /* dbg_var_ptr:outside */
        \\}
    ;
    const function = (try c_text.find(arena, text, "p_f__1")).?;
    const end = function.lines.len;
    try testing.expectEqualStrings("t0", storage_of(function, end, "deep").variable);
    try testing.expectEqualStrings("t4", storage_of(function, end, "items").variable);
    try testing.expectEqualStrings("t5", storage_of(function, end, "state").variable);
    try testing.expectEqualStrings("t6", storage_of(function, end, "later").variable);
    try testing.expectEqual(.unsupported, storage_of(function, end, "unknown"));
    try testing.expectEqual(.unsupported, storage_of(function, end, "outside"));
}

test "storage_of refuses a name declared twice, and a statement it does not read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\static void p_f__1(void) {
        \\ t0 = UINT32_C(0);
        \\ /* dbg_var_ptr:total */
        \\ t1 = UINT32_C(0);
        \\ /* dbg_var_ptr:total */
        \\ p_g__2(t0);
        \\ /* dbg_var_ptr:shaped */
        \\ /* file:2:13 */
        \\ /* dbg_var_val:known */
        \\ t3 = t2;
        \\ /* dbg_var_val:copied */
        \\}
    ;
    const function = (try c_text.find(arena, text, "p_f__1")).?;
    const end = function.lines.len;
    try testing.expectEqual(.ambiguous, storage_of(function, end, "total"));
    try testing.expectEqual(.unsupported, storage_of(function, end, "shaped"));
    try testing.expectEqual(.unsupported, storage_of(function, end, "known"));
    try testing.expectEqual(.unsupported, storage_of(function, end, "copied"));
}
