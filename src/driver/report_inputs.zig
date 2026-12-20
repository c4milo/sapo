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

/// The least magnitude of a float input that the report writes in decimal, as JavaScript writes a
/// number (decision 43). A smaller one is in scientific form, such as `5e-324`.
pub const decimal_min: f64 = 1e-6;

/// The magnitude from which the report writes a float input in scientific form, such as `1e300`.
/// Zig's decimal form of a larger float writes each digit of its integer part.
pub const decimal_max: f64 = 1e21;

/// The float whose bits come from two calls of its nondet function, the high 64 bits first.
const two_part_float = "f128";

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
    var high: ?[]const u8 = null;
    for (trace) |step| {
        stack.follow(step);
        if (argument_of(step)) |index| argument = index;
        if (step.kind == .call and std.mem.startsWith(u8, step.function, function_prefix)) {
            place = stack.input_place(step, library);
        }
        if (step.kind != .assignment or !std.mem.startsWith(u8, step.lhs, value_prefix)) continue;
        const type_name = step.lhs[value_prefix.len..];
        const binary = try whole_bits(arena, &high, type_name, step.binary) orelse continue;
        try inputs.append(arena, .{
            .type_name = type_name,
            .value = try value_text(arena, type_name, step.value, binary),
            .binary = binary,
            .path = place.path,
            .line = place.line,
            .argument = argument,
        });
    }
    return inputs.items;
}

/// The bits of the input whose last part is `binary`, or null when that part is the high half of
/// an `f128`, which `high` then keeps until its low half comes.
fn whole_bits(arena: Allocator, high: *?[]const u8, type_name: []const u8, binary: []const u8) Allocator.Error!?[]const u8 {
    if (!std.mem.eql(u8, type_name, two_part_float)) return binary;
    const first = high.* orelse {
        high.* = binary;
        return null;
    };
    high.* = null;
    return try std.mem.concat(arena, u8, &.{ first, binary });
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

/// The text of an input: the decimal of the bits of an unsigned integer, the value of the bits of
/// a float, and CBMC's text of a `bool`. CBMC writes some integers as the C expression that gave
/// them, as `sizeof(struct arr_10_u8_1286) /*10ul*/`, but their bits are exact.
fn value_text(arena: Allocator, type_name: []const u8, value: []const u8, binary: []const u8) Allocator.Error![]const u8 {
    if (std.mem.startsWith(u8, type_name, "u")) {
        if (hexadecimal(binary)) |number| return std.fmt.allocPrint(arena, "{d}", .{number});
    }
    if (try float_text(arena, type_name, binary)) |text| return text;
    return literal(value);
}

/// The value of the bits of a float input of `type_name`, or null for another type (decision 43).
fn float_text(arena: Allocator, type_name: []const u8, binary: []const u8) Allocator.Error!?[]const u8 {
    const bits = hexadecimal(binary) orelse return null;
    inline for (.{ f16, f32, f64, f128 }) |Float| {
        if (std.mem.eql(u8, type_name, @typeName(Float)) and binary.len == @bitSizeOf(Float)) {
            const Bits = @Int(.unsigned, @bitSizeOf(Float));
            return try float_text_of(arena, Float, @bitCast(@as(Bits, @truncate(bits))));
        }
    }
    return null;
}

/// Zig's shortest decimal that reads back to `value`, or its scientific form for a magnitude
/// outside `decimal_min` to `decimal_max`. A zero is `0` or `-0`. Both forms write a NaN and an
/// infinity as `nan`, `inf` and `-inf`.
fn float_text_of(arena: Allocator, comptime Float: type, value: Float) Allocator.Error![]const u8 {
    // An `f128` past the range of an `f64` gives an infinity here, so it takes the scientific form.
    const magnitude: f64 = @floatCast(@abs(value));
    const decimal = value == 0 or (magnitude >= decimal_min and magnitude < decimal_max);
    if (decimal) return std.fmt.allocPrint(arena, "{d}", .{value});
    return std.fmt.allocPrint(arena, "{e}", .{value});
}

/// `value` without the suffix that CBMC writes after a C integer literal.
fn literal(value: []const u8) []const u8 {
    return std.mem.trimEnd(u8, value, "uUlL");
}

/// The value of a bit string of 2 to 128 bits, highest first.
fn hexadecimal(binary: []const u8) ?u128 {
    if (binary.len == 0 or binary.len > @bitSizeOf(u128) or binary.len == 1) return null;
    return std.fmt.parseInt(u128, binary, 2) catch null;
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

/// A call of the nondet function of `type_name` at `line` of `/w/p.zig`, and the assignment of its
/// value with the bits `binary`.
fn nondet_steps(comptime type_name: []const u8, line: u32, binary: []const u8) [2]cbmc.Step {
    return .{
        .{ .kind = .call, .function = "sapo_nondet_" ++ type_name, .path = "/w/p.zig", .line = line },
        .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = "goto_symex$$return_value$$sapo_nondet_" ++ type_name, .value = "0u", .binary = binary },
    };
}

test "write_inputs writes a float input as its value, with its bits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const hundred = nondet_steps("f64", 28, "0100000001011001000000000000000000000000000000000000000000000000");
    const largest_f16 = nondet_steps("f16", 29, "0111101111111111");
    const trace = hundred ++ largest_f16;
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", "", &trace);
    // 65500 is the shortest decimal that gives back 65504, the largest f16.
    try testing.expectEqualStrings(
        \\    input f64 = 100 (0x4059000000000000) at p.zig:28
        \\    input f16 = 65500 (0x7bff) at p.zig:29
        \\
    , out.buffered());
}

test "write_inputs writes a float in scientific form past its bounds, and joins an f128" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const run = nondet_steps("f32", 5, "00111111110000000000000000000000") ++ // 1.5
        nondet_steps("f32", 5, "10000000000000000000000000000000") ++ // -0
        nondet_steps("f32", 5, "01111111110000000000000000000000") ++ // a NaN
        nondet_steps("f32", 5, "00110011110101101011111110010101"); // 1e-7
    const wide = nondet_steps("f64", 6, "0100010001001011000110101110010011010110111000101110111101010000") ++ // 1e21
        nondet_steps("f64", 7, "0011111010110000110001101111011110100000101101011110110110001101") ++ // 1e-6
        nondet_steps("f64", 8, "1111111111110000000000000000000000000000000000000000000000000000"); // -inf
    const tenth = nondet_steps("f128", 9, "0011111111111011100110011001100110011001100110011001100110011001") ++
        nondet_steps("f128", 9, "1001100110011001100110011001100110011001100110011001100110011010");
    const trace = run ++ wide ++ tenth;
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", "", &trace);
    try testing.expectEqualStrings(
        \\    input f32 (4 values) = 1.5, -0, nan, 1e-7 at p.zig:5
        \\    input f64 = 1e21 (0x444b1ae4d6e2ef50) at p.zig:6
        \\    input f64 = 0.000001 (0x3eb0c6f7a0b5ed8d) at p.zig:7
        \\    input f64 = -inf (0xfff0000000000000) at p.zig:8
        \\    input f128 = 0.1 (0x3ffb999999999999999999999999999a) at p.zig:9
        \\
    , out.buffered());
}

test "float_text_of writes an f128 past the range of an f64 in scientific form" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings("1e4000", try float_text_of(arena_state.allocator(), f128, 1e4000));
    try testing.expectEqualStrings("1e-4000", try float_text_of(arena_state.allocator(), f128, 1e-4000));
}
