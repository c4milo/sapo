//! The remainder of a float that the prelude of the rewrite gives `fmodf`, `fmod`, `fmodq` and
//! `__fmodh`, the functions that `@rem` of a float calls (decision 45). CBMC 6.11.0 computes `fmod`
//! as `x - (x / y) * y` with each step rounded, so it gives 0 for 7 and 3. Each body here takes the
//! remainder of the two significands as integers, so the result is exact, as IEEE 754 states. The
//! build also compiles the bodies natively, and a test holds them to Zig's own `@rem`.

const std = @import("std");

/// A binary format of IEEE 754 whose remainder a body takes from the bits of its two values.
const Format = struct {
    /// The bits of a value, which name the body, as `sapo_remainder_64`.
    bits: u16,
    /// The bits of the fraction field.
    fraction: u16,
    /// The exponent field of an infinity and of a NaN: each bit set.
    exponent_field_max: u32,

    fn name(comptime format: Format) []const u8 {
        return comptime std.fmt.comptimePrint("sapo_remainder_{d}", .{format.bits});
    }

    /// The largest difference of the exponents of two finite values, once each significand has
    /// its top bit set. The largest exponent of a normal value is one less than
    /// `exponent_field_max`. The least, of the smallest subnormal, is 1 less the bits of the
    /// fraction.
    fn difference_max(comptime format: Format) u32 {
        return format.exponent_field_max - 2 + format.fraction;
    }

    /// The bits that hold each difference of the exponents.
    fn difference_bits(comptime format: Format) u32 {
        return std.math.log2_int_ceil(u32, format.difference_max() + 1);
    }
};

const format_32: Format = .{ .bits = 32, .fraction = 23, .exponent_field_max = 0xff };
const format_64: Format = .{ .bits = 64, .fraction = 52, .exponent_field_max = 0x7ff };
const format_128: Format = .{ .bits = 128, .fraction = 112, .exponent_field_max = 0x7fff };

/// The body of the remainder, a C macro of the name, the unsigned type of the bits, the bits of the
/// fraction, the exponent field of an infinity and the bits of a difference of the exponents. Once
/// each significand has its top bit set, the remainder is `x * 2^d mod y`, where `d` is the
/// difference of the exponents. The body computes `2^d mod y` by squares and doublings, one bit of
/// `d` a step, and each product modulo `y` by doublings and sums, one bit of a factor a step. Each
/// value stays less than `y`, so no step loses a bit.
///
/// The loop of `NAME_multiply` is its loop 0. The four loops of `NAME`, which CBMC numbers from 0,
/// give the significand of x and then of y its top bit, take the bits of `d`, and give the
/// remainder its top bit. The body assumes the bounds of the remainder: its magnitude is less than
/// that of y and at most that of x. They are a theorem of the remainder, and with them CBMC proves
/// a bound of a proof's own at once.
const body =
    \\#define SAPO_REMAINDER(NAME, UINT, FRACTION, EXPONENT_FIELD_MAX, DIFFERENCE_BITS) \
    \\UINT NAME##_multiply(UINT a, UINT b, UINT modulus) { \
    \\    UINT product = 0; \
    \\    for (int i = FRACTION; i >= 0; i--) { \
    \\        product <<= 1; \
    \\        if (product >= modulus) product -= modulus; \
    \\        if ((b >> i) & 1) { product += a; if (product >= modulus) product -= modulus; } \
    \\    } \
    \\    return product; \
    \\} \
    \\UINT NAME(UINT x, UINT y) { \
    \\    const UINT one = 1; \
    \\    const UINT sign_bit = one << (sizeof(UINT) * 8 - 1); \
    \\    const UINT sign = x & sign_bit; \
    \\    const UINT magnitude_x = x & ~sign_bit; \
    \\    const UINT magnitude_y = y & ~sign_bit; \
    \\    const UINT infinity = (UINT)EXPONENT_FIELD_MAX << FRACTION; \
    \\    if (magnitude_y == 0 || magnitude_x >= infinity || magnitude_y > infinity) return infinity | (one << (FRACTION - 1)); \
    \\    if (magnitude_x < magnitude_y) return x; \
    \\    if (magnitude_x == magnitude_y) return sign; \
    \\    const UINT fraction_mask = (one << FRACTION) - 1; \
    \\    int exponent_x = (int)(magnitude_x >> FRACTION); \
    \\    int exponent_y = (int)(magnitude_y >> FRACTION); \
    \\    UINT significand_x = magnitude_x & fraction_mask; \
    \\    UINT significand_y = magnitude_y & fraction_mask; \
    \\    if (exponent_x != 0) significand_x |= one << FRACTION; else exponent_x = 1; \
    \\    if (exponent_y != 0) significand_y |= one << FRACTION; else exponent_y = 1; \
    \\    for (int i = 0; i < FRACTION; i++) if ((significand_x >> FRACTION) == 0) { significand_x <<= 1; exponent_x--; } \
    \\    for (int i = 0; i < FRACTION; i++) if ((significand_y >> FRACTION) == 0) { significand_y <<= 1; exponent_y--; } \
    \\    if (significand_x >= significand_y) significand_x -= significand_y; \
    \\    const unsigned difference = (unsigned)(exponent_x - exponent_y); \
    \\    UINT power = 1; \
    \\    for (int i = DIFFERENCE_BITS - 1; i >= 0; i--) { \
    \\        power = NAME##_multiply(power, power, significand_y); \
    \\        if ((difference >> i) & 1) { power <<= 1; if (power >= significand_y) power -= significand_y; } \
    \\    } \
    \\    UINT remainder = NAME##_multiply(significand_x, power, significand_y); \
    \\    if (remainder == 0) return sign; \
    \\    int exponent = exponent_y; \
    \\    for (int i = 0; i < FRACTION; i++) if ((remainder >> FRACTION) == 0) { remainder <<= 1; exponent--; } \
    \\    UINT bits = exponent >= 1 ? ((UINT)exponent << FRACTION) | (remainder & fraction_mask) : remainder >> (1 - exponent); \
    \\    __CPROVER_assume(bits < magnitude_y && bits <= magnitude_x); \
    \\    return bits | sign; \
    \\}
    \\
;

/// The body of `format`, with `unsigned_type` as the type of its bits.
fn instance(comptime format: Format, comptime unsigned_type: []const u8) []const u8 {
    return comptime std.fmt.comptimePrint("SAPO_REMAINDER({s}, {s}, {d}, 0x{x}, {d})\n", .{
        format.name(), unsigned_type, format.fraction, format.exponent_field_max, format.difference_bits(),
    });
}

/// The C function `function` of `float_type`, which gives the bits of its two values to the body
/// of `format`.
fn wrapper(comptime format: Format, comptime float_type: []const u8, comptime function: []const u8, comptime unsigned_type: []const u8) []const u8 {
    return float_type ++ " " ++ function ++ "(" ++ float_type ++ " x, " ++ float_type ++ " y) { " ++
        unsigned_type ++ " x_bits, y_bits, result_bits; " ++ float_type ++ " result; " ++
        "memcpy(&x_bits, &x, sizeof x_bits); memcpy(&y_bits, &y, sizeof y_bits); result_bits = " ++
        format.name() ++ "(x_bits, y_bits); memcpy(&result, &result_bits, sizeof result); return result; }\n";
}

/// The text that the prelude appends. An `f16` takes the remainder of its two values as `f32`
/// values: each converts exactly, and the remainder is exact and fits in an `f16`.
pub const prelude = "/* sapo: the exact remainder of IEEE 754, for @rem of a float (decision 45). */\n" ++
    body ++ instance(format_32, "uint32_t") ++ instance(format_64, "uint64_t") ++
    "#if zig_has_int128\n" ++ instance(format_128, "zig_u128") ++ "#endif\n" ++
    wrapper(format_32, "zig_f32", "fmodf", "uint32_t") ++ wrapper(format_64, "zig_f64", "fmod", "uint64_t") ++
    "#if zig_has_f128 && zig_has_int128\n" ++ wrapper(format_128, "zig_f128", "fmodq", "zig_u128") ++ "#endif\n" ++
    "#if zig_has_f16\nzig_f16 __fmodh(zig_f16 x, zig_f16 y) { return (zig_f16)fmodf((zig_f32)x, (zig_f32)y); }\n#endif\n";

/// The C that the build compiles natively for the test of this file: each body with no libc, and
/// an assumption that stops the test where it does not hold.
pub const native_source = "typedef unsigned int uint32_t;\ntypedef unsigned long long uint64_t;\n" ++
    "#define __CPROVER_assume(condition) do { if (!(condition)) __builtin_trap(); } while (0)\n" ++
    body ++ instance(format_32, "uint32_t") ++ instance(format_64, "uint64_t") ++ instance(format_128, "unsigned __int128");

/// The bound of each loop of `format`'s body, one pass more than the loop takes, as `--unwindset`
/// reads it. A proof with an `.unwind` of its own still runs each loop of the body to its end.
fn loop_bounds(comptime format: Format) []const u8 {
    const fraction = format.fraction + 1;
    return comptime std.fmt.comptimePrint("{s}_multiply.0:{d},{s}.0:{d},{s}.1:{d},{s}.2:{d},{s}.3:{d}", .{
        format.name(), fraction + 1, format.name(), fraction, format.name(), fraction, format.name(), format.difference_bits() + 1, format.name(), fraction,
    });
}

/// The bound of each loop of the bodies, for `--unwindset`.
pub const unwindset = loop_bounds(format_32) ++ "," ++ loop_bounds(format_64) ++ "," ++ loop_bounds(format_128);

const testing = std.testing;

extern fn sapo_remainder_32(x: u32, y: u32) u32;
extern fn sapo_remainder_64(x: u64, y: u64) u64;
extern fn sapo_remainder_128(x: u128, y: u128) u128;

test "the bits of a difference of each format, and the loops that the unwindset names" {
    try testing.expectEqual(276, format_32.difference_max());
    try testing.expectEqual(2097, format_64.difference_max());
    try testing.expectEqual(32877, format_128.difference_max());
    try testing.expectEqual(9, format_32.difference_bits());
    try testing.expectEqual(12, format_64.difference_bits());
    try testing.expectEqual(16, format_128.difference_bits());
    try testing.expectEqual(5, std.mem.count(u8, body, "for (int i = "));
    try testing.expectEqualStrings("sapo_remainder_32_multiply.0:25,sapo_remainder_32.0:24,sapo_remainder_32.1:24," ++
        "sapo_remainder_32.2:10,sapo_remainder_32.3:24", loop_bounds(format_32));
    try testing.expect(std.mem.indexOf(u8, prelude, "zig_f64 fmod(zig_f64 x, zig_f64 y) { uint64_t x_bits") != null);
    try testing.expect(std.mem.indexOf(u8, prelude, "SAPO_REMAINDER(sapo_remainder_128, zig_u128, 112, 0x7fff, 16)") != null);
    try testing.expect(std.mem.indexOf(u8, prelude, "__CPROVER_assume(bits < magnitude_y && bits <= magnitude_x);") != null);
}

/// A value of `Bits` from `random`: a special value, a subnormal, a value with few bits set in its
/// fraction, or any bits.
fn pick(comptime Bits: type, random: std.Random) Bits {
    const Float = switch (@bitSizeOf(Bits)) {
        16 => f16,
        32 => f32,
        64 => f64,
        else => f128,
    };
    const sign: Bits = if (random.boolean()) 1 << (@bitSizeOf(Bits) - 1) else 0;
    const fraction_bits = std.math.floatFractionalBits(Float);
    return switch (random.uintLessThan(u8, 5)) {
        0 => sign | @as(Bits, @bitCast(([_]Float{ 0, 1, 3, 7, std.math.inf(Float), std.math.nan(Float), std.math.floatMax(Float), std.math.floatMin(Float), std.math.floatTrueMin(Float) })[random.uintLessThan(u8, 9)])),
        1 => sign | (random.int(Bits) & ((@as(Bits, 1) << fraction_bits) - 1)),
        2 => random.int(Bits) & ~((@as(Bits, 1) << (fraction_bits - 8)) - 1),
        else => random.int(Bits),
    };
}

/// Whether the body's `got` is the bits of `want`, Zig's `@rem`: the same bits, or two NaNs.
fn same(comptime Float: type, want: Float, got: Float) bool {
    if (std.math.isNan(want)) return std.math.isNan(got);
    const Bits = @Int(.unsigned, @bitSizeOf(Float));
    return @as(Bits, @bitCast(want)) == @as(Bits, @bitCast(got));
}

fn expect_remainders(comptime Float: type, comptime remainder: anytype, count: usize) !void {
    const Bits = @Int(.unsigned, @bitSizeOf(Float));
    var prng: std.Random.DefaultPrng = .init(0x5a70);
    const random = prng.random();
    for (0..count) |_| {
        const x: Float = @bitCast(pick(Bits, random));
        const y: Float = @bitCast(pick(Bits, random));
        const got: Float = @bitCast(remainder(@bitCast(x), @bitCast(y)));
        if (!same(Float, @rem(x, y), got)) {
            std.debug.print("@rem({e}, {e}) is {e}, and the body gives {e}\n", .{ x, y, @rem(x, y), got });
            return error.TestUnexpectedResult;
        }
    }
}

test "each body gives the bits of Zig's @rem, for f32, f64, f128 and f16" {
    try expect_remainders(f32, sapo_remainder_32, 200_000);
    try expect_remainders(f64, sapo_remainder_64, 200_000);
    try expect_remainders(f128, sapo_remainder_128, 50_000);
    var prng: std.Random.DefaultPrng = .init(0x5a71);
    for (0..200_000) |_| {
        const x: f16 = @bitCast(pick(u16, prng.random()));
        const y: f16 = @bitCast(pick(u16, prng.random()));
        const got: f16 = @floatCast(@as(f32, @bitCast(sapo_remainder_32(@bitCast(@as(f32, x)), @bitCast(@as(f32, y))))));
        try testing.expect(same(f16, @rem(x, y), got));
    }
}
