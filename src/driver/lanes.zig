//! Writes out the lanes of each vector operation in a function whose loop has an invariant (decision
//! 71). The C backend writes such an operation as a C loop over the lanes:
//!
//! ```c
//!   for (t4 = (uintptr_t)0ul; t4 < (uintptr_t)16ul; t4 += (uintptr_t)1ul) {
//!    t32.array[t4] = t31.array[t4] == t2.array[t4];
//!   }
//! ```
//!
//! CBMC takes no loop without a contract inside a loop with one. So the driver writes the statements of
//! the body once for each lane. A loop that `.unwind` bounds repeats its body in each pass, so the other
//! functions keep the C loops (decision 53).

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");
const invariants = @import("invariants.zig");
const loops = @import("loops.zig");
const manifest = @import("manifest.zig");
const stubs = @import("stubs.zig");

/// The option of CBMC for a proof whose lanes the driver wrote out. CBMC otherwise follows each item
/// of a short array apart, and the lanes make many of them.
pub const whole_arrays = [_][]const u8{ "--max-field-sensitivity-array-size", "0" };

/// The C with the lanes written out, and whether each of the functions held any.
const Output = struct { text: []const u8, held: []const bool };

/// `c_text` with the lanes written out in each function that holds a loop of an invariant of
/// `proofs`. Marks each proof that has such an invariant.
pub fn written(arena: Allocator, c_text: []const u8, proofs: []manifest.Proof) loops.Error![]const u8 {
    var functions: std.ArrayList([]const u8) = .empty;
    var owners: std.ArrayList(*manifest.Proof) = .empty;
    for (proofs) |*proof| {
        for (proof.loop_invariants, 0..) |invariant, index| {
            try functions.append(arena, try holder(arena, c_text, proof.name, invariant, index) orelse continue);
            try owners.append(arena, proof);
        }
    }
    const output = try written_out(arena, c_text, functions.items);
    for (functions.items, owners.items) |name, owner| {
        if (output.held[index_of(functions.items, name).?]) owner.lanes_written_out = true;
    }
    return output.text;
}

/// The C function that holds the loop of `invariant`, or null when the C has no pointer to it. The
/// builder of the contracts then gives the refusal.
fn holder(arena: Allocator, c_text: []const u8, proof: []const u8, invariant: manifest.LoopInvariant, index: usize) Allocator.Error!?[]const u8 {
    if (invariant.function.len > 0) return invariant.function;
    return stubs.pointee(c_text, try std.fmt.allocPrint(arena, "{s}{s}_{d}", .{ invariants.function_prefix, proof, index }));
}

/// `c_text` with the lanes of each vector operation in `functions` written out. A line that goes
/// becomes an empty line, so each other line keeps its number.
fn written_out(arena: Allocator, c_text: []const u8, functions: []const []const u8) loops.Error!Output {
    const held = try arena.alloc(bool, functions.len);
    @memset(held, false);
    if (functions.len == 0) return .{ .text = c_text, .held = held };
    var text: std.ArrayList(u8) = try .initCapacity(arena, c_text.len);
    var input = std.mem.splitScalar(u8, c_text, '\n');
    while (input.next()) |line| {
        if (input.index == null) {
            try text.appendSlice(arena, line);
            break;
        }
        try text.print(arena, "{s}\n", .{line});
        const index = index_of(functions, c_reader.function_name(line) orelse continue) orelse continue;
        var body: std.ArrayList([]const u8) = .empty;
        while (input.next()) |inner| {
            try body.append(arena, inner);
            if (std.mem.eql(u8, inner, "}")) break;
        }
        held[index] = try write_body(arena, &text, body.items);
    }
    return .{ .text = text.items, .held = held };
}

/// Writes the lines of a function's body to `text`. Whether one of them started a loop over lanes.
fn write_body(arena: Allocator, text: *std.ArrayList(u8), lines: []const []const u8) loops.Error!bool {
    var held = false;
    var index: usize = 0;
    while (index < lines.len) : (index += 1) {
        if (!loops.starts_lanes(lines[index])) {
            try text.print(arena, "{s}\n", .{lines[index]});
            continue;
        }
        const end = try loops.end_of_lanes(lines, index);
        const head = Head.of(lines[index]) orelse return error.LoopShape;
        try head.write_lanes(arena, text, lines[index + 1 .. end]);
        held = true;
        index = end;
    }
    return held;
}

/// The first line of a C loop over lanes: its local, and the count of the lanes.
const Head = struct {
    local: []const u8,
    count: usize,

    fn of(line: []const u8) ?Head {
        const first = std.mem.cut(u8, line, "for (") orelse return null;
        const local, _ = std.mem.cut(u8, first[1], " = ") orelse return null;
        _, const limit = std.mem.cut(u8, first[1], " < (uintptr_t)") orelse return null;
        const count, _ = std.mem.cut(u8, limit, "ul;") orelse return null;
        return .{ .local = local, .count = std.fmt.parseInt(usize, count, 10) catch return null };
    }

    /// Writes the statements of `body` for each lane, on the line of the last one. The lines of the loop
    /// and of the other statements become empty, and each `#line` stays.
    fn write_lanes(head: Head, arena: Allocator, text: *std.ArrayList(u8), body: []const []const u8) loops.Error!void {
        var statements: std.ArrayList(u8) = .empty;
        var last: ?usize = null;
        for (body, 0..) |line, index| {
            if (is_directive(line)) continue;
            try statements.print(arena, " {s}", .{std.mem.trim(u8, line, " ")});
            last = index;
        }
        try text.append(arena, '\n');
        for (body, 0..) |line, index| {
            if (is_directive(line)) try text.appendSlice(arena, line);
            if (index == last) {
                for (0..head.count) |lane| try head.add_lane(arena, text, statements.items, lane);
            }
            try text.append(arena, '\n');
        }
        try text.append(arena, '\n');
    }

    /// Adds `statements` with the number of `lane` in place of the local of the loop.
    fn add_lane(head: Head, arena: Allocator, text: *std.ArrayList(u8), statements: []const u8, lane: usize) Allocator.Error!void {
        var rest = statements;
        while (std.mem.indexOf(u8, rest, head.local)) |at| {
            const end = at + head.local.len;
            const whole = !c_reader.is_identifier_byte(rest[at - 1]) and !c_reader.is_identifier_byte(rest[end]);
            try text.appendSlice(arena, rest[0..at]);
            if (whole) try text.print(arena, "{d}ul", .{lane}) else try text.appendSlice(arena, head.local);
            rest = rest[end..];
        }
        try text.appendSlice(arena, rest);
    }
};

fn is_directive(line: []const u8) bool {
    return line.len > 0 and line[0] == '#';
}

fn index_of(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |one, index| {
        if (std.mem.eql(u8, one, name)) return index;
    }
    return null;
}

// Tests.

const testing = std.testing;

const scan_c =
    \\#define root_function__1 sapo_invariant_function_proof_a_0
    \\void const *const root_function__1 = ((void const *)&p_scan__34);
    \\static uint64_t p_scan__34(struct slice_u8_1 const a0) {
    \\ uintptr_t t4;
    \\ zig_loop_9:
    \\  for (t4 = (uintptr_t)0ul; t4 < (uintptr_t)2ul; t4 += (uintptr_t)1ul) {
    \\#line 7 "/w/p.zig"
    \\   t32.array[t4] = t31.array[t4] == t42.array[t4];
    \\  }
    \\ goto zig_loop_9;
    \\}
    \\static uint64_t p_scan__341(void) {
    \\ for (t4 = (uintptr_t)0ul; t4 < (uintptr_t)2ul; t4 += (uintptr_t)1ul) {
    \\  t32.array[t4] = t31.array[t4];
    \\ }
    \\}
    \\
;

/// Two proofs: the first one has an invariant of a loop of `function`, and the second one has none. An
/// empty `function` leaves the exported pointer to name it.
fn two_proofs(arena: Allocator, function: []const u8) Allocator.Error![]manifest.Proof {
    const list = try arena.dupe(manifest.LoopInvariant, &.{.{ .function = function, .loop = 0, .values = &.{}, .modifies = &.{} }});
    return arena.dupe(manifest.Proof, &.{
        .{ .name = "proof_a", .unwind = null, .should_fail = false, .loop_invariants = list },
        .{ .name = "proof_b", .unwind = null, .should_fail = false },
    });
}

test "written writes a statement for each lane, in the function of an invariant alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const loop =
        \\  for (t4 = (uintptr_t)0ul; t4 < (uintptr_t)2ul; t4 += (uintptr_t)1ul) {
        \\#line 7 "/w/p.zig"
        \\   t32.array[t4] = t31.array[t4] == t42.array[t4];
        \\  }
    ;
    const lanes =
        \\
        \\#line 7 "/w/p.zig"
        \\ t32.array[0ul] = t31.array[0ul] == t42.array[0ul]; t32.array[1ul] = t31.array[1ul] == t42.array[1ul];
        \\
    ;
    const expected = try std.mem.replaceOwned(u8, arena, scan_c, loop, lanes);
    for ([_][]const u8{ "", "p_scan__34" }) |function| {
        const proofs = try two_proofs(arena, function);
        try testing.expectEqualStrings(expected, try written(arena, scan_c, proofs));
        try testing.expect(proofs[0].lanes_written_out and !proofs[1].lanes_written_out);
    }
}

test "written leaves a function with no vector operation, and marks no proof of it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text = "static void p_f__3(void) {\n t4 = 1;\n}\n" ++ scan_c;
    const proofs = try two_proofs(arena, "p_f__3");
    try testing.expectEqualStrings(text, try written(arena, text, proofs));
    try testing.expect(!proofs[0].lanes_written_out);
    try testing.expectEqualStrings(text, try written(arena, text, try two_proofs(arena, "p_missing__3")));
}

test "written refuses a loop over lanes that it cannot read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    for ([_][]const u8{ " for (;;) {\n  t1 = t2;\n }", " for (t4 = (uintptr_t)0ul; t4 < (uintptr_t)2ul; t4 += (uintptr_t)1ul) {\n  t1 = t2;" }) |loop| {
        const text = try std.mem.concat(arena, u8, &.{ "static void p_f__3(void) {\n", loop, "\n}\n" });
        const proofs = try two_proofs(arena, "p_f__3");
        try testing.expectError(error.LoopShape, written(arena, text, proofs));
    }
}
