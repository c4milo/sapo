//! The text of the value of each input of a failure: its value in its own type, and its bits. The
//! name of the nondet function gives the type (decisions 43 and 44).

const std = @import("std");
const Allocator = std.mem.Allocator;
const BigInt = std.math.big.int.Managed;

/// The least magnitude of a float input that the report writes in decimal, as JavaScript writes a
/// number (decision 43). A smaller one is in scientific form, such as `5e-324`.
pub const decimal_min: f64 = 1e-6;

/// The magnitude from which the report writes a float input in scientific form, such as `1e300`.
/// Zig's decimal form of a larger float writes each digit of its integer part.
pub const decimal_max: f64 = 1e21;

/// The bits that one call of a nondet function gives at most. An integer of more than 64 bits
/// takes one call for each 64 bits, the highest first, and so does an `f128` (decision 44).
const part_bits = 64;

/// The float whose bits come from two calls of its nondet function.
const two_part_float = "f128";

/// The value of an input in its own type, and its bits in hexadecimal, or null where they tell
/// nothing, as for a `bool`, whose byte CBMC fills with any bits.
pub const Text = struct {
    value: []const u8,
    hex: ?[]const u8,
};

/// The text of an input of `type_name`, from `binary`, the bits of each of its parts, and `value`,
/// CBMC's text of the last part. An integer takes the width of its type from its name, so a `u7`
/// shows the 7 bits of its byte alone. CBMC writes some integers as the C expression that gave
/// them, as `sizeof(struct arr_10_u8_1286) /*10ul*/`, but their bits are exact.
pub fn text_of(arena: Allocator, type_name: []const u8, value: []const u8, binary: []const u8) Allocator.Error!Text {
    if (std.mem.eql(u8, type_name, "bool")) return .{ .value = literal(value), .hex = null };
    if (integer_type(type_name)) |integer| {
        if (try integer_text(arena, integer, binary)) |text| return text;
    }
    const bits = hexadecimal(binary);
    const hex = if (bits) |number| try std.fmt.allocPrint(arena, "{x}", .{number}) else null;
    if (try float_text(arena, type_name, binary)) |text| return .{ .value = text, .hex = hex };
    return .{ .value = literal(value), .hex = hex };
}

/// The parts of an input whose bits come from more than one call.
pub const Parts = struct {
    binary: []const u8 = "",
    count: usize = 0,

    /// The bits of the input of `type_name` whose next part is `binary`, or null while more parts
    /// of it are to come.
    pub fn add(parts: *Parts, arena: Allocator, type_name: []const u8, binary: []const u8) Allocator.Error!?[]const u8 {
        const total = parts_of(type_name);
        if (total == 1) return binary;
        parts.binary = try std.mem.concat(arena, u8, &.{ parts.binary, binary });
        parts.count += 1;
        if (parts.count < total) return null;
        const whole = parts.binary;
        parts.* = .{};
        return whole;
    }
};

/// The calls that one input of `type_name` takes.
fn parts_of(type_name: []const u8) usize {
    if (std.mem.eql(u8, type_name, two_part_float)) return 2;
    const integer = integer_type(type_name) orelse return 1;
    return @max(1, (@as(usize, integer.bits) + part_bits - 1) / part_bits);
}

/// The signedness and the width of an integer type that a nondet function names, as `i7`.
const IntegerType = struct {
    signedness: std.builtin.Signedness,
    bits: u16,
};

/// The integer type of `type_name`, or null for another name.
fn integer_type(type_name: []const u8) ?IntegerType {
    if (type_name.len < 2) return null;
    const signedness: std.builtin.Signedness = switch (type_name[0]) {
        'u' => .unsigned,
        'i' => .signed,
        else => return null,
    };
    const bits = std.fmt.parseInt(u16, type_name[1..], 10) catch return null;
    return .{ .signedness = signedness, .bits = bits };
}

/// The value of the low `integer.bits` bits of `binary` in their type, and those bits in
/// hexadecimal, or null when `binary` holds no bits.
fn integer_text(arena: Allocator, integer: IntegerType, binary: []const u8) Allocator.Error!?Text {
    if (binary.len == 0) return null;
    var whole = try BigInt.init(arena);
    whole.setString(2, binary) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidCharacter, error.InvalidBase => return null,
    };
    var value = try BigInt.init(arena);
    try value.truncate(&whole, integer.signedness, integer.bits);
    var bits = try BigInt.init(arena);
    try bits.truncate(&whole, .unsigned, integer.bits);
    return .{
        .value = try value.toConst().toStringAlloc(arena, 10, .lower),
        .hex = try bits.toConst().toStringAlloc(arena, 16, .lower),
    };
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

test "float_text_of writes an f128 past the range of an f64 in scientific form" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings("1e4000", try float_text_of(arena_state.allocator(), f128, 1e4000));
    try testing.expectEqualStrings("1e-4000", try float_text_of(arena_state.allocator(), f128, 1e-4000));
}

test "text_of gives an integer the value of the bits of its own width" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const cases = [_]struct { type_name: []const u8, binary: []const u8, value: []const u8, hex: []const u8 }{
        .{ .type_name = "i32", .binary = "11111111111111111111111111111111", .value = "-1", .hex = "ffffffff" },
        .{ .type_name = "u7", .binary = "11111111", .value = "127", .hex = "7f" },
        .{ .type_name = "i7", .binary = "01111111", .value = "-1", .hex = "7f" },
        .{ .type_name = "i7", .binary = "10111111", .value = "63", .hex = "3f" },
        .{ .type_name = "i5", .binary = "11110000", .value = "-16", .hex = "10" },
        .{ .type_name = "u1", .binary = "00000011", .value = "1", .hex = "1" },
        .{ .type_name = "u64", .binary = "0000000000000000000000000000000000000000000000000000000000001010", .value = "10", .hex = "a" },
        .{ .type_name = "i100", .binary = "1" ** 28 ++ "1" ++ "0" ** 99, .value = "-633825300114114700748351602688", .hex = "8" ++ "0" ** 24 },
        .{ .type_name = "u256", .binary = "1" ** 256, .value = "115792089237316195423570985008687907853269984665640564039457584007913129639935", .hex = "f" ** 64 },
    };
    for (cases) |case| {
        const text = try text_of(arena, case.type_name, "0u", case.binary);
        try testing.expectEqualStrings(case.value, text.value);
        try testing.expectEqualStrings(case.hex, text.hex.?);
    }
    try testing.expectEqual(null, (try text_of(arena, "bool", "TRUE", "00001000")).hex);
}

test "Parts joins the calls of an f128 and of an integer of more than 64 bits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var parts: Parts = .{};
    try testing.expectEqualStrings("01", (try parts.add(arena, "u64", "01")).?);
    try testing.expectEqual(null, try parts.add(arena, "f128", "10"));
    try testing.expectEqualStrings("1011", (try parts.add(arena, "f128", "11")).?);
    try testing.expectEqual(null, try parts.add(arena, "i129", "1"));
    try testing.expectEqual(null, try parts.add(arena, "i129", "0"));
    try testing.expectEqualStrings("100", (try parts.add(arena, "i129", "0")).?);
    try testing.expectEqual(null, try parts.add(arena, "u65", "1"));
    try testing.expectEqualStrings("10", (try parts.add(arena, "u65", "0")).?);
}
