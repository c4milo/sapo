//! Turns each check call in the C into a CBMC property at that call (decision 4).
//!
//! A Zig safety check calls a function of Sapo's panic handler, such as
//! `sapo_panic_integerOverflow__1295();`. A `std.debug.assert` calls `debug_assert__160(t2);`, and
//! `sapo.assert` and `sapo.cover` call a symbol that holds their message in hexadecimal. CBMC
//! reports one property for each assertion in the C, so a call to a shared function would give
//! one property for all of its callers. The driver writes the assertion in place of each call.
//!
//! A property's description is `<check>|<column>|<message>`: the report reads the check and the
//! column from it, and CBMC gives the line from the `#line` before it.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// One kind of Zig safety check: the function of the panic handler it calls, the name the report
/// gives it, and the message Zig gives it.
pub const Kind = struct {
    function: []const u8,
    check: []const u8,
    message: []const u8,
};

/// The functions of `std.builtin.panic` that a safety check calls, as Zig 0.16 declares them.
pub const kinds = [_]Kind{
    .{ .function = "call", .check = "panic", .message = "panic" },
    .{ .function = "sentinelMismatch", .check = "sentinel_mismatch", .message = "sentinel mismatch" },
    .{ .function = "unwrapError", .check = "unwrap_error", .message = "attempt to unwrap error" },
    .{ .function = "outOfBounds", .check = "index_out_of_bounds", .message = "index out of bounds" },
    .{ .function = "startGreaterThanEnd", .check = "slice_start_after_end", .message = "start index is larger than end index" },
    .{ .function = "inactiveUnionField", .check = "inactive_union_field", .message = "access of union field while another field is active" },
    .{ .function = "sliceCastLenRemainder", .check = "slice_cast_remainder", .message = "slice length does not divide exactly into destination elements" },
    .{ .function = "reachedUnreachable", .check = "unreachable", .message = "reached unreachable code" },
    .{ .function = "unwrapNull", .check = "unwrap_null", .message = "attempt to use null value" },
    .{ .function = "castToNull", .check = "cast_to_null", .message = "cast causes pointer to be null" },
    .{ .function = "incorrectAlignment", .check = "incorrect_alignment", .message = "incorrect alignment" },
    .{ .function = "invalidErrorCode", .check = "invalid_error_code", .message = "invalid error code" },
    .{ .function = "integerOutOfBounds", .check = "integer_out_of_bounds", .message = "integer does not fit in destination type" },
    .{ .function = "integerOverflow", .check = "integer_overflow", .message = "integer overflow" },
    .{ .function = "shlOverflow", .check = "shl_overflow", .message = "left shift overflowed bits" },
    .{ .function = "shrOverflow", .check = "shr_overflow", .message = "right shift overflowed bits" },
    .{ .function = "divideByZero", .check = "division_by_zero", .message = "division by zero" },
    .{ .function = "exactDivisionRemainder", .check = "exact_division_remainder", .message = "exact division produced remainder" },
    .{ .function = "integerPartOutOfBounds", .check = "float_to_int_out_of_bounds", .message = "integer part of floating point value out of bounds" },
    .{ .function = "corruptSwitch", .check = "corrupt_switch", .message = "switch on corrupt value" },
    .{ .function = "shiftRhsTooBig", .check = "shift_too_big", .message = "shift amount is greater than the type size" },
    .{ .function = "invalidEnumValue", .check = "invalid_enum_value", .message = "invalid enum value" },
    .{ .function = "forLenMismatch", .check = "for_len_mismatch", .message = "for loop over objects with non-equal lengths" },
    .{ .function = "copyLenMismatch", .check = "copy_len_mismatch", .message = "source and destination arguments have non-equal lengths" },
    .{ .function = "memcpyAlias", .check = "memcpy_alias", .message = "@memcpy arguments alias" },
    .{ .function = "noreturnReturned", .check = "noreturn_returned", .message = "noreturn function returned" },
};

/// The check name of a failed `std.debug.assert` and of a failed `sapo.assert`.
pub const assert_check = "assert";
/// The check name of a `sapo.cover`.
pub const cover_check = "cover";
/// The check name of a contract's `requires`, which its stub asserts (decision 15).
pub const requires_check = "requires";
/// The check name of a contract's `ensures`, which its `check` asserts.
pub const ensures_check = "ensures";
/// The check name of a contract's `decreases`, which the stand-in of an inner call asserts
/// (decision 56).
pub const decreases_check = "decreases";
/// The check name of a loop invariant that does not hold (decision 21).
pub const loop_invariant_check = "loop_invariant";
/// The check name of a loop's `.decreases` that does not fall on a pass (decision 47).
pub const loop_decreases_check = "loop_decreases";
/// The check name of the rule of a type that a call breaks in an automatic proof (decision 32).
pub const type_invariant_check = "type_invariant";
/// The check name of a reach check before a `sapo.assert`: an assertion of false, which fails when
/// an input reaches it (decision 38). Its message is the message of the assert.
pub const reach_check = "reach";
/// The check name of the reach check at the call of an automatic proof. Its message is the C name
/// of the function that the proof calls, or empty when the driver did not find the call.
pub const reach_call_check = "reach_call";

/// The check name, the column and the message of the description of one of Sapo's checks,
/// `<check>|<column>|<message>`. Null for another description.
pub fn described(description: []const u8) ?struct { []const u8, u32, []const u8 } {
    const first = std.mem.indexOfScalar(u8, description, '|') orelse return null;
    const second = std.mem.indexOfScalarPos(u8, description, first + 1, '|') orelse return null;
    const column = std.fmt.parseInt(u32, description[first + 1 .. second], 10) catch 0;
    return .{ description[0..first], column, description[second + 1 ..] };
}

const panic_prefix = "sapo_panic_";
const debug_assert_prefix = "debug_assert__";
const cover_prefix = "sapo_cover_";

/// The prefixes of the check symbols that assert their condition, as `src/sapo_check.zig`
/// declares them, the check name of each, and whether a reach check comes before it. An assert of
/// Sapo's own code takes none, since a proof need not reach each line of Sapo (decision 38).
const asserted = [_]struct { prefix: []const u8, check: []const u8, reach: bool = false }{
    .{ .prefix = "sapo_assert_", .check = assert_check, .reach = true },
    .{ .prefix = "sapo_library_assert_", .check = assert_check },
    .{ .prefix = "sapo_requires_", .check = requires_check },
    .{ .prefix = "sapo_ensures_", .check = ensures_check },
    .{ .prefix = "sapo_decreases_", .check = decreases_check },
    .{ .prefix = "sapo_invariant_", .check = type_invariant_check },
};

/// The string literals of the C file, `__anon_<id> = {"..."}`, by id, as C writes them. An
/// explicit `@panic` passes its message as one of them.
pub const Strings = std.AutoHashMapUnmanaged(u32, []const u8);

/// Reads each `static ... __anon_<id> = {"..."};` of the C into `strings`.
pub fn collect_strings(arena: Allocator, c_text: []const u8, strings: *Strings) !void {
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "static ")) continue;
        const name_at = std.mem.indexOf(u8, line, " __anon_") orelse continue;
        const digits = leading_digits(line[name_at + " __anon_".len ..]);
        const id = std.fmt.parseInt(u32, digits, 10) catch continue;
        const open = std.mem.indexOf(u8, line, " = {\"") orelse continue;
        if (!std.mem.endsWith(u8, line, "\"};")) continue;
        try strings.put(arena, id, line[open + " = {\"".len .. line.len - "\"};".len]);
    }
}

/// The C that replaces a check call `statement`, with leading spaces removed, or null when the
/// statement calls no check. `column` is the Zig column of the check, or 0 when unknown.
pub fn rewrite(arena: Allocator, statement: []const u8, column: u32, strings: *const Strings) !?[]const u8 {
    const call = parse_call(statement) orelse return null;
    if (std.mem.startsWith(u8, call.callee, panic_prefix)) {
        const kind = kind_of(call.callee[panic_prefix.len..]) orelse return null;
        const message = if (std.mem.eql(u8, kind.function, "call")) panic_message(call.arguments, strings) else kind.message;
        return try std.fmt.allocPrint(arena, "__CPROVER_assert(0, \"{s}|{d}|{s}\"); __CPROVER_assume(0);", .{ kind.check, column, message });
    }
    if (std.mem.startsWith(u8, call.callee, debug_assert_prefix) and is_digits(call.callee[debug_assert_prefix.len..])) {
        return try assertion(arena, call.arguments, column, assert_check, "assertion failed");
    }
    if (try rewrite_asserted(arena, call, column)) |checked| return checked;
    if (std.mem.startsWith(u8, call.callee, cover_prefix)) {
        const message = try decode_message(arena, call.callee[cover_prefix.len..]) orelse return null;
        return try std.fmt.allocPrint(arena, "__CPROVER_assert(!({s}), \"{s}|{d}|{s}\");", .{ call.arguments, cover_check, column, message });
    }
    return null;
}

/// The C that replaces a call of a symbol of `asserted`, or null when `call` calls none.
fn rewrite_asserted(arena: Allocator, call: Call, column: u32) !?[]const u8 {
    for (asserted) |kind| {
        if (!std.mem.startsWith(u8, call.callee, kind.prefix)) continue;
        const message = try decode_message(arena, call.callee[kind.prefix.len..]) orelse return null;
        const checked = try assertion(arena, call.arguments, column, kind.check, message);
        if (!kind.reach or is_false(call.arguments)) return checked;
        return try std.fmt.allocPrint(arena, "__CPROVER_assert(0, \"{s}|{d}|{s}\"); {s}", .{ reach_check, column, message, checked });
    }
    return null;
}

/// Whether `check` names a reach check (decision 38).
pub fn is_reach(check: []const u8) bool {
    return std.mem.eql(u8, check, reach_check) or std.mem.eql(u8, check, reach_call_check);
}

/// The reach check at the call of an automatic proof, whose next call is `callee` (decision 38).
pub fn reach_call(arena: Allocator, callee: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "__CPROVER_assert(0, \"{s}|0|{s}\");", .{ reach_call_check, callee });
}

/// Whether the argument of an assert is the constant false. Such an assert states that no input
/// reaches it, as Zig's `unreachable` does, so it takes no reach check (decision 38).
fn is_false(condition: []const u8) bool {
    return std.mem.eql(u8, condition, "false") or std.mem.eql(u8, condition, "0");
}

fn assertion(arena: Allocator, condition: []const u8, column: u32, check: []const u8, message: []const u8) ![]const u8 {
    return std.fmt.allocPrint(arena, "__CPROVER_assert({s}, \"{s}|{d}|{s}\"); __CPROVER_assume({s});", .{ condition, check, column, message, condition });
}

const Call = struct { callee: []const u8, arguments: []const u8 };

/// `callee(arguments);` alone on a line, where `callee` is a C identifier.
fn parse_call(statement: []const u8) ?Call {
    if (!std.mem.endsWith(u8, statement, ");")) return null;
    const open = std.mem.indexOfScalar(u8, statement, '(') orelse return null;
    const callee = statement[0..open];
    if (callee.len == 0) return null;
    for (callee) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return null;
    }
    return .{ .callee = callee, .arguments = statement[open + 1 .. statement.len - 2] };
}

/// The kind whose panic handler function `rest` names: the function name, `__`, then digits.
fn kind_of(rest: []const u8) ?Kind {
    const split = std.mem.indexOf(u8, rest, "__") orelse return null;
    if (!is_digits(rest[split + 2 ..])) return null;
    for (kinds) |kind| {
        if (std.mem.eql(u8, kind.function, rest[0..split])) return kind;
    }
    return null;
}

/// The message of an explicit `@panic`, when its argument names a string literal of the C.
fn panic_message(arguments: []const u8, strings: *const Strings) []const u8 {
    const generic = "explicit @panic";
    const at = std.mem.indexOf(u8, arguments, "&__anon_") orelse return generic;
    const id = std.fmt.parseInt(u32, leading_digits(arguments[at + "&__anon_".len ..]), 10) catch return generic;
    return strings.get(id) orelse generic;
}

/// The message a check symbol holds in hexadecimal, written as the body of a C string literal.
fn decode_message(arena: Allocator, hex: []const u8) !?[]const u8 {
    if (hex.len == 0 or hex.len % 2 != 0) return null;
    var out: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < hex.len) : (index += 2) {
        const byte = std.fmt.parseInt(u8, hex[index .. index + 2], 16) catch return null;
        switch (byte) {
            '"', '\\' => try out.print(arena, "\\{c}", .{byte}),
            ' '...'!', '#'...'[', ']'...'~' => try out.append(arena, byte),
            else => try out.print(arena, "\\{o:0>3}", .{byte}),
        }
    }
    return out.items;
}

fn leading_digits(text: []const u8) []const u8 {
    var end: usize = 0;
    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
    return text[0..end];
}

fn is_digits(text: []const u8) bool {
    return text.len > 0 and leading_digits(text).len == text.len;
}

// Tests.

const testing = std.testing;

fn rewrite_for_test(arena_state: *std.heap.ArenaAllocator, statement: []const u8, column: u32) !?[]const u8 {
    var strings: Strings = .empty;
    try strings.put(arena_state.allocator(), 1404, "the queue is empty");
    return rewrite(arena_state.allocator(), statement, column, &strings);
}

test "a safety check call becomes a failed assertion with its check and column" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(0, \"integer_overflow|15|integer overflow\"); __CPROVER_assume(0);",
        (try rewrite_for_test(&arena_state, "sapo_panic_integerOverflow__1295();", 15)).?,
    );
    try testing.expectEqualStrings(
        "__CPROVER_assert(0, \"index_out_of_bounds|12|index out of bounds\"); __CPROVER_assume(0);",
        (try rewrite_for_test(&arena_state, "sapo_panic_outOfBounds__1285(t6, t17);", 12)).?,
    );
}

test "an explicit @panic names its message when the C holds it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(0, \"panic|5|the queue is empty\"); __CPROVER_assume(0);",
        (try rewrite_for_test(&arena_state, "sapo_panic_call__1300((struct slice_u8_51){(uint8_t const *)&__anon_1404,18ul}, t2);", 5)).?,
    );
}

test "an assertion asserts and then assumes its condition" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(t2, \"assert|45|assertion failed\"); __CPROVER_assume(t2);",
        (try rewrite_for_test(&arena_state, "debug_assert__160(t2);", 45)).?,
    );
}

test "a sapo.assert takes a reach check before it, but an assert of false or of sapo's own code" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(0, \"reach|7|a \\\"b\\\"\"); __CPROVER_assert(t4, \"assert|7|a \\\"b\\\"\"); __CPROVER_assume(t4);",
        (try rewrite_for_test(&arena_state, "sapo_assert_6120226222(t4);", 7)).?,
    );
    try testing.expectEqualStrings(
        "__CPROVER_assert(false, \"assert|3|hi\"); __CPROVER_assume(false);",
        (try rewrite_for_test(&arena_state, "sapo_assert_6869(false);", 3)).?,
    );
    try testing.expectEqualStrings(
        "__CPROVER_assert(t2, \"assert|4|hi\"); __CPROVER_assume(t2);",
        (try rewrite_for_test(&arena_state, "sapo_library_assert_6869(t2);", 4)).?,
    );
    try testing.expectEqualStrings("__CPROVER_assert(0, \"reach_call|0|bytes_sum__12\");", try reach_call(arena_state.allocator(), "bytes_sum__12"));
}

test "a clause of a contract asserts its condition under its own check name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(t1, \"requires|0|hi\"); __CPROVER_assume(t1);",
        (try rewrite_for_test(&arena_state, "sapo_requires_6869(t1);", 0)).?,
    );
    try testing.expectEqualStrings(
        "__CPROVER_assert(t2, \"ensures|5|hi\"); __CPROVER_assume(t2);",
        (try rewrite_for_test(&arena_state, "sapo_ensures_6869(t2);", 5)).?,
    );
    try testing.expectEqualStrings(
        "__CPROVER_assert(t3, \"decreases|2|hi\"); __CPROVER_assume(t3);",
        (try rewrite_for_test(&arena_state, "sapo_decreases_6869(t3);", 2)).?,
    );
}

test "the rule of a type asserts its condition under a check name apart from a loop invariant" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(t3, \"type_invariant|0|hi\"); __CPROVER_assume(t3);",
        (try rewrite_for_test(&arena_state, "sapo_invariant_6869(t3);", 0)).?,
    );
}

test "cbmc.parse reads a reach check without its trace, and a failure with its trace" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const step =
        \\{"stepType": "failure", "hidden": false, "sourceLocation": {"file": "a.zig", "line": "4", "function": "f"}}
    ;
    const text = "[{\"result\": [" ++
        "{\"description\": \"reach|5|hi\", \"property\": \"f.assertion.1\", \"status\": \"FAILURE\", \"trace\": [" ++ step ++ "]}," ++
        "{\"description\": \"reach_call|0|g__2\", \"property\": \"f.assertion.2\", \"status\": \"FAILURE\", \"trace\": [" ++ step ++ "]}," ++
        "{\"description\": \"assert|5|hi\", \"property\": \"f.assertion.3\", \"status\": \"FAILURE\", \"trace\": [" ++ step ++ "]}]}]";
    const outcome = try @import("cbmc.zig").parse(arena_state.allocator(), text, .{});
    try testing.expectEqual(3, outcome.properties.len);
    try testing.expect(is_reach(outcome.properties[0].check) and is_reach(outcome.properties[1].check));
    try testing.expectEqual(0, outcome.properties[0].trace.len);
    try testing.expectEqual(0, outcome.properties[1].trace.len);
    try testing.expectEqual(1, outcome.properties[2].trace.len);
}

test "a cover asserts that its condition never holds" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        "__CPROVER_assert(!(t9), \"cover|3|hi\");",
        (try rewrite_for_test(&arena_state, "sapo_cover_6869(t9);", 3)).?,
    );
}

test "other statements stay as they are" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "sapo_panic_stop__1308();", 1));
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "t0 = sapo_nondet_u32();", 1));
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "debug_assert_other__x(t2);", 1));
    try testing.expectEqual(null, try rewrite_for_test(&arena_state, "return;", 1));
}

test "collect_strings reads the string literals of the C" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var strings: Strings = .empty;
    try collect_strings(arena_state.allocator(), "static struct arr_19s116_u8_1063 const __anon_1064 = {\"index out of bounds\"};\nint x;\n", &strings);
    try testing.expectEqualStrings("index out of bounds", strings.get(1064).?);
}
