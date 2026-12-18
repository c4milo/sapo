//! Writes the inputs of a failed property: each value that a `sapo_nondet_` function gave, at
//! the line of its call, or for an automatic proof at its argument (decision 31).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const report_place = @import("report_place.zig");
const Place = report_place.Place;
const shortened = @import("report.zig").shortened;

/// The prefix of the C name of each function that marks an argument of an automatic proof:
/// `sapo_argument_<index>`, where index 0 marks the call (decision 31).
pub const argument_prefix = "sapo_argument_";

/// Each value that `any` gave on the way to the failure, in order, where the proof asked for it.
/// CBMC writes the value inside the prelude's `sapo_nondet_` function, so the place is the call's.
/// An input of an automatic proof of `function` names its argument in place of the line.
pub fn write_inputs(
    out: *Io.Writer,
    arena: Allocator,
    cwd: []const u8,
    library: []const u8,
    function: []const u8,
    trace: []const cbmc.Step,
) !void {
    const inputs = try inputs_of(arena, library, trace);
    var start: usize = 0;
    while (start < inputs.len) {
        var end = start + 1;
        while (end < inputs.len and inputs[end].same_call(inputs[start])) end += 1;
        try write_run(out, cwd, function, inputs[start..end]);
        start = end;
    }
}

/// One value that a `sapo_nondet_` function gave, and the line of its call.
const Input = struct {
    type_name: []const u8,
    value: []const u8,
    binary: []const u8,
    path: []const u8,
    line: u32,
    /// The argument of an automatic proof that the value goes to, from 1, or 0.
    argument: u32,

    /// Whether `other` came from the same line, with the same type, for the same argument:
    /// `sapo.any` of an array gives one input for each element.
    fn same_call(input: Input, other: Input) bool {
        return input.line == other.line and input.argument == other.argument and
            std.mem.eql(u8, input.type_name, other.type_name) and std.mem.eql(u8, input.path, other.path);
    }
};

/// The inputs of a trace, in the order the proof took them. `library` is the directory of Zig's
/// standard library, which the place of an input of `sapo.allocator` passes over.
fn inputs_of(arena: Allocator, library: []const u8, trace: []const cbmc.Step) ![]const Input {
    const function_prefix = "sapo_nondet_";
    const value_prefix = "goto_symex$$return_value$$sapo_nondet_";
    var inputs: std.ArrayList(Input) = .empty;
    var stack: report_place.CallStack = .{};
    var place: Place = .{ .path = "", .line = 0, .column = 0 };
    var argument: u32 = 0;
    for (trace) |step| {
        stack.follow(step);
        if (argument_of(step)) |index| argument = index;
        if (step.kind == .call and std.mem.startsWith(u8, step.function, function_prefix)) {
            place = stack.input_place(step, library);
        }
        if (step.kind != .assignment or !std.mem.startsWith(u8, step.lhs, value_prefix)) continue;
        try inputs.append(arena, .{
            .type_name = step.lhs[value_prefix.len..],
            .value = try value_text(arena, step.lhs[value_prefix.len..], step.value, step.binary),
            .binary = step.binary,
            .path = place.path,
            .line = place.line,
            .argument = argument,
        });
    }
    return inputs.items;
}

/// The index of the argument that a call of a marker of an automatic proof names, or null for
/// another step.
fn argument_of(step: cbmc.Step) ?u32 {
    if (step.kind != .call or !std.mem.startsWith(u8, step.function, argument_prefix)) return null;
    return std.fmt.parseInt(u32, step.function[argument_prefix.len..], 10) catch null;
}

/// Writes one input as `input u32 = 7 (0x7) at path:line`, and a run of more from one call as
/// `input u8 (3 values) = 41 c3 a9 at path:line`: bytes in hexadecimal, other values as they are.
/// A bool is `TRUE` or `FALSE` alone. An input of an automatic proof ends `at argument 2 of
/// <function>` in place of the line.
fn write_run(out: *Io.Writer, cwd: []const u8, function: []const u8, run: []const Input) !void {
    const first = run[0];
    if (run.len == 1) {
        try out.print("    input {s} = {s}", .{ first.type_name, first.value });
        // CBMC gives a bool all the bits of a byte, and any of them can make it TRUE.
        const bool_input = std.mem.eql(u8, first.type_name, "bool");
        if (!bool_input) if (hexadecimal(first.binary)) |value| try out.print(" (0x{x})", .{value});
    } else {
        try out.print("    input {s} ({d} values) =", .{ first.type_name, run.len });
        const bytes = std.mem.eql(u8, first.type_name, "u8");
        for (run, 0..) |input, index| try write_value(out, input, bytes, index == 0);
    }
    if (first.argument != 0 and function.len > 0) {
        try out.print(" at argument {d} of {s}", .{ first.argument, function });
    } else if (first.path.len > 0) {
        try out.print(" at {s}:{d}", .{ shortened(cwd, first.path), first.line });
    }
    try out.writeByte('\n');
}

/// Writes one value of a run after its separator: a byte in two hexadecimal digits, and another
/// value as CBMC wrote it.
fn write_value(out: *Io.Writer, input: Input, bytes: bool, first: bool) !void {
    const separator = if (bytes or first) " " else ", ";
    if (bytes) {
        if (hexadecimal(input.binary)) |value| return out.print("{s}{x:0>2}", .{ separator, value });
    }
    try out.print("{s}{s}", .{ separator, input.value });
}

/// The text of an input: the decimal of the bits of an unsigned integer, and CBMC's text of a
/// `bool`. CBMC writes some integers as the C expression that gave them, as
/// `sizeof(struct arr_10_u8_1286) /*10ul*/`, but their bits are exact.
fn value_text(arena: Allocator, type_name: []const u8, value: []const u8, binary: []const u8) Allocator.Error![]const u8 {
    if (std.mem.startsWith(u8, type_name, "u")) {
        if (hexadecimal(binary)) |number| return std.fmt.allocPrint(arena, "{d}", .{number});
    }
    return literal(value);
}

/// `value` without the suffix that CBMC writes after a C integer literal.
fn literal(value: []const u8) []const u8 {
    return std.mem.trimEnd(u8, value, "uUlL");
}

/// The value of a bit string of at most 64 bits, highest first.
fn hexadecimal(binary: []const u8) ?u64 {
    if (binary.len == 0 or binary.len > 64 or binary.len == 1) return null;
    return std.fmt.parseInt(u64, binary, 2) catch null;
}

const testing = std.testing;

test "literal and hexadecimal format a value" {
    try testing.expectEqualStrings("2147483648", literal("2147483648u"));
    try testing.expectEqual(0x80, hexadecimal("10000000").?);
    try testing.expectEqual(null, hexadecimal("1"));
}

test "write_inputs joins the inputs of one call, and writes bytes in hexadecimal" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const call: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u8", .path = "/w/p.zig", .line = 4, .lhs = "", .value = "", .binary = "" };
    const wide: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u32", .path = "/w/p.zig", .line = 9, .lhs = "", .value = "", .binary = "" };
    const byte = "goto_symex$$return_value$$sapo_nondet_u8";
    const word = "goto_symex$$return_value$$sapo_nondet_u32";
    const trace = [_]cbmc.Step{
        call, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = byte, .value = "241u", .binary = "11110001" },
        call, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = byte, .value = "10u", .binary = "00001010" },
        wide, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = word, .value = "7u", .binary = "00000000000000000000000000000111" },
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena, "/w", "", "", &trace);
    try testing.expectEqualStrings(
        \\    input u8 (2 values) = f1 0a at p.zig:4
        \\    input u32 = 7 (0x7) at p.zig:9
        \\
    , out.buffered());
}

test "write_inputs gives an integer from its bits where CBMC writes it as a C expression" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const long: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u64", .path = "/w/p.zig", .line = 20 };
    const short: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u16", .path = "/w/p.zig", .line = 21 };
    const flag: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/w/p.zig", .line = 22 };
    const prefix = "goto_symex$$return_value$$sapo_nondet_";
    const ten = "0000000000000000000000000000000000000000000000000000000000001010";
    const trace = [_]cbmc.Step{
        long,  .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u64", .value = "sizeof(struct arr_10_u8_1286) /*10ul*/ ", .binary = ten },
        short, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u16", .value = "3u", .binary = "0000000000000011" },
        short, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u16", .value = "sizeof(int [75]) /*300ul*/ ", .binary = "0000000100101100" },
        flag,  .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "bool", .value = "TRUE", .binary = "00001000" },
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", "", &trace);
    try testing.expectEqualStrings(
        \\    input u64 = 10 (0xa) at p.zig:20
        \\    input u16 (2 values) = 3, 300 at p.zig:21
        \\    input bool = TRUE at p.zig:22
        \\
    , out.buffered());
}

test "write_inputs names the argument of each input of an automatic proof, and the line after the call" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const byte: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u8", .path = "/w/sapo_automatic.zig", .line = 9 };
    const flag: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/w/p.zig", .line = 30 };
    const prefix = "goto_symex$$return_value$$sapo_nondet_";
    const value: cbmc.Step = .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u8", .value = "128u", .binary = "10000000" };
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "sapo_argument_1", .path = "", .line = 0 },
        byte,
        value,
        .{ .kind = .call, .function = "sapo_argument_2", .path = "", .line = 0 },
        byte,
        value,
        .{ .kind = .call, .function = "sapo_argument_0", .path = "", .line = 0 },
        flag,
        .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "bool", .value = "FALSE", .binary = "00000000" },
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", "average", &trace);
    try testing.expectEqualStrings(
        \\    input u8 = 128 (0x80) at argument 1 of average
        \\    input u8 = 128 (0x80) at argument 2 of average
        \\    input bool = FALSE at p.zig:30
        \\
    , out.buffered());
}
