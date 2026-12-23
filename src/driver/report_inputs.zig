//! Writes the inputs of a failed property: each value that a `sapo_nondet_` function gave, at
//! the line of its call, or for an automatic proof at its argument (decision 31). A composite
//! input, such as a struct, is one input, written as a Zig value (decision 46).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const report_place = @import("report_place.zig");
const Place = report_place.Place;
const shortened = @import("report.zig").shortened;
const report_values = @import("report_values.zig");
const report_composite = @import("report_composite.zig");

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
    /// The bits of the value in hexadecimal, or null where they tell nothing.
    hex: ?[]const u8,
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
    var reader: Reader = .{ .library = library };
    for (trace) |step| try reader.read(arena, step);
    if (try reader.builder.finish(arena)) |value| try reader.append(arena, value);
    return reader.inputs.items;
}

/// Reads the inputs of a trace, one step at a time. A composite input is one input, at the line
/// of its begin mark (decision 46).
const Reader = struct {
    library: []const u8,
    inputs: std.ArrayList(Input) = .empty,
    stack: report_place.CallStack = .{},
    place: Place = .{ .path = "", .line = 0, .column = 0 },
    argument: u32 = 0,
    parts: report_values.Parts = .{},
    builder: report_composite.Builder = .{},

    /// The prefix of the C name of each nondet function.
    const function_prefix = "sapo_nondet_";
    /// The variable that CBMC assigns the value of a nondet function to.
    const value_prefix = @import("rewrite_nondet.zig").value_prefix;

    fn read(reader: *Reader, arena: Allocator, step: cbmc.Step) !void {
        reader.stack.follow(step);
        if (argument_of(step)) |index| reader.argument = index;
        if (step.kind == .call) return reader.read_call(arena, step);
        if (step.kind != .assignment or !std.mem.startsWith(u8, step.lhs, value_prefix)) return;
        const type_name = step.lhs[value_prefix.len..];
        const binary = try reader.parts.add(arena, type_name, step.binary) orelse return;
        const text = try report_values.text_of(arena, type_name, step.value, binary);
        const value: report_composite.Value = .{ .type_name = type_name, .value = text.value, .hex = text.hex };
        if (try reader.builder.take(arena, value)) |input| try reader.append(arena, input);
    }

    /// Reads a call: a mark of a composite input, or the call of a nondet function, which sets
    /// the place of an input that no composite holds.
    fn read_call(reader: *Reader, arena: Allocator, step: cbmc.Step) !void {
        const mark = try report_composite.mark_of(arena, step.function);
        const starts = if (mark) |known| known == .begin else std.mem.startsWith(u8, step.function, function_prefix);
        if (starts and reader.builder.depth() == 0) reader.place = reader.stack.input_place(step, reader.library);
        if (try reader.builder.read(arena, mark orelse return)) |input| try reader.append(arena, input);
    }

    fn append(reader: *Reader, arena: Allocator, value: report_composite.Value) !void {
        try reader.inputs.append(arena, .{
            .type_name = value.type_name,
            .value = value.value,
            .hex = value.hex,
            .path = reader.place.path,
            .line = reader.place.line,
            .argument = reader.argument,
        });
    }
};

/// The index of the argument that a call of a marker of an automatic proof names, or null for
/// another step.
fn argument_of(step: cbmc.Step) ?u32 {
    if (step.kind != .call or !std.mem.startsWith(u8, step.function, argument_prefix)) return null;
    return std.fmt.parseInt(u32, step.function[argument_prefix.len..], 10) catch null;
}

/// Writes one input as `input i32 = -1 (0xffffffff) at path:line`, and a run of more from one call
/// as `input u8 (3 values) = 41 c3 a9 at path:line`: bytes in hexadecimal, other values in their
/// type. A bool is `TRUE` or `FALSE` alone. An input of an automatic proof ends `at argument 2 of
/// <function>` in place of the line.
fn write_run(out: *Io.Writer, cwd: []const u8, function: []const u8, run: []const Input) !void {
    const first = run[0];
    if (run.len == 1) {
        try out.print("    input {s} = {s}", .{ first.type_name, first.value });
        if (first.hex) |hex| try out.print(" (0x{s})", .{hex});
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
/// value in its type.
fn write_value(out: *Io.Writer, input: Input, bytes: bool, first: bool) !void {
    const separator = if (bytes or first) " " else ", ";
    if (bytes) {
        if (input.hex) |hex| return out.print("{s}{s:0>2}", .{ separator, hex });
    }
    try out.print("{s}{s}", .{ separator, input.value });
}

const testing = std.testing;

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

test "write_inputs writes an integer in its own type, and joins one of more than 64 bits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const ones = "1" ** 64;
    const trace = nondet_steps("i32", 3, "1" ** 32) ++
        nondet_steps("u7", 4, "11111111") ++
        nondet_steps("i7", 5, "01000000") ++
        nondet_steps("i7", 5, "00111111") ++
        nondet_steps("u128", 6, ones) ++ nondet_steps("u128", 6, ones);
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", "", &trace);
    try testing.expectEqualStrings(
        \\    input i32 = -1 (0xffffffff) at p.zig:3
        \\    input u7 = 127 (0x7f) at p.zig:4
        \\    input i7 (2 values) = -64, 63 at p.zig:5
        \\    input u128 = 340282366920938463463374607431768211455 (0xffffffffffffffffffffffffffffffff) at p.zig:6
        \\
    , out.buffered());
}

/// A call of the function `function` at `line` of `/w/p.zig`.
fn call_step(function: []const u8, line: u32) cbmc.Step {
    return .{ .kind = .call, .function = function, .path = "/w/p.zig", .line = line };
}

test "write_inputs writes a composite input as one value, at the line of its first mark" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const flag = [_]cbmc.Step{
        call_step("sapo_nondet_bool", 31),
        .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = "goto_symex$$return_value$$sapo_nondet_bool", .value = "TRUE", .binary = "00000001" },
    };
    // The values inside take other lines, as in a type's `sapo_any`, and the input keeps line 7.
    const trace = [_]cbmc.Step{ call_step("sapo_input_struct_702e506f696e74", 7), call_step("sapo_input_field_78", 7) } ++
        nondet_steps("i16", 30, "1111111111111011") ++ [_]cbmc.Step{call_step("sapo_input_field_6f6b", 7)} ++ flag ++
        [_]cbmc.Step{call_step("sapo_input_end", 7)} ++ nondet_steps("u8", 9, "00000111");
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", "", &trace);
    try testing.expectEqualStrings(
        \\    input p.Point = .{ .x = -5, .ok = true } at p.zig:7
        \\    input u8 = 7 (0x7) at p.zig:9
        \\
    , out.buffered());
}
