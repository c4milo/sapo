//! The bodies that the prelude of the rewrite gives the float functions that CBMC has none for
//! (decision 42): each conversion of compiler-rt that zig.h calls between an integer and a float,
//! each cast between two float types, and `tan`, which CBMC's library does not model.

const std = @import("std");

/// A float type of zig.h: its width in bits, and the letters that compiler-rt names it by.
const Float = struct { bits: []const u8, letters: []const u8 };

/// The float types of zig.h, from the narrowest to the widest. A cast to a wider type is an
/// `extend`, and a cast to a narrower one a `trunc`.
const floats = [_]Float{
    .{ .bits = "16", .letters = "hf" },
    .{ .bits = "32", .letters = "sf" },
    .{ .bits = "64", .letters = "df" },
    .{ .bits = "80", .letters = "xf" },
    .{ .bits = "128", .letters = "tf" },
};

/// An integer of compiler-rt's conversions: the letters that compiler-rt names it by, its types
/// in zig.h, and the macro of zig.h that says whether the C has the type, or "" when it has it.
const Integer = struct { letters: []const u8, signed: []const u8, unsigned: []const u8, guard: []const u8 };

/// An integer of 8 or 16 bits converts through the function of 32 bits.
const integers = [_]Integer{
    .{ .letters = "si", .signed = "int32_t", .unsigned = "uint32_t", .guard = "" },
    .{ .letters = "di", .signed = "int64_t", .unsigned = "uint64_t", .guard = "" },
    .{ .letters = "ti", .signed = "zig_i128", .unsigned = "zig_u128", .guard = "zig_has_int128" },
};

/// The four conversions of `float` and `integer`, each the C cast, under the guard of the integer.
fn conversions(comptime float: Float, comptime integer: Integer) []const u8 {
    const float_type = "zig_f" ++ float.bits;
    const names = float.letters ++ integer.letters;
    const from_names = integer.letters ++ float.letters;
    const bodies = integer.signed ++ " __fix" ++ names ++ "(" ++ float_type ++ " arg) { return (" ++ integer.signed ++ ")arg; }\n" ++
        integer.unsigned ++ " __fixuns" ++ names ++ "(" ++ float_type ++ " arg) { return (" ++ integer.unsigned ++ ")arg; }\n" ++
        float_type ++ " __float" ++ from_names ++ "(" ++ integer.signed ++ " arg) { return (" ++ float_type ++ ")arg; }\n" ++
        float_type ++ " __floatun" ++ from_names ++ "(" ++ integer.unsigned ++ " arg) { return (" ++ float_type ++ ")arg; }\n";
    if (integer.guard.len == 0) return bodies;
    return "#if " ++ integer.guard ++ "\n" ++ bodies ++ "#endif\n";
}

/// The type that zig.h gives an `f16` in a cast from or to `other`: compiler-rt's own type for
/// `f32` and `f64`, and `zig_f16` for the others.
fn half_type(comptime other: Float) []const u8 {
    if (std.mem.eql(u8, other.bits, "32") or std.mem.eql(u8, other.bits, "64")) return "zig_compiler_rt_f16";
    return "zig_f16";
}

fn cast_type(comptime float: Float, comptime other: Float) []const u8 {
    if (std.mem.eql(u8, float.bits, "16")) return half_type(other);
    return "zig_f" ++ float.bits;
}

/// The cast from `from` to `to`, the C cast, when the C has both types.
fn cast(comptime from_index: usize, comptime to_index: usize) []const u8 {
    const from = floats[from_index];
    const to = floats[to_index];
    const operation = if (to_index > from_index) "extend" else "trunc";
    const result = cast_type(to, from);
    return "#if zig_has_f" ++ from.bits ++ " && zig_has_f" ++ to.bits ++ "\n" ++
        result ++ " __" ++ operation ++ from.letters ++ to.letters ++ "2(" ++ cast_type(from, to) ++
        " arg) { return (" ++ result ++ ")arg; }\n#endif\n";
}

fn conversions_text() []const u8 {
    var text: []const u8 = "";
    for (floats, 0..) |float, from_index| {
        text = text ++ "#if zig_has_f" ++ float.bits ++ "\n";
        for (integers) |integer| text = text ++ conversions(float, integer);
        text = text ++ "#endif\n";
        for (0..floats.len) |to_index| {
            if (to_index != from_index) text = text ++ cast(from_index, to_index);
        }
    }
    return text;
}

/// CBMC's `sin` gives NaN for NaN or an infinity, 0 for 0, and any value from -1 to 1 otherwise.
/// `tan` keeps the first two rules, and gives any finite value otherwise: the tangent of a finite
/// float is a finite number (decision 42).
const tangents =
    \\double tan(double x) { double result; if (__CPROVER_isinfd(x) || __CPROVER_isnand(x)) __CPROVER_assume(__CPROVER_isnand(result)); else __CPROVER_assume(!__CPROVER_isnand(result) && !__CPROVER_isinfd(result) && (x != 0 || result == 0)); return result; }
    \\float tanf(float x) { float result; if (__CPROVER_isinff(x) || __CPROVER_isnanf(x)) __CPROVER_assume(__CPROVER_isnanf(result)); else __CPROVER_assume(!__CPROVER_isnanf(result) && !__CPROVER_isinff(result) && (x != 0 || result == 0)); return result; }
    \\long double tanl(long double x) { long double result; if (__CPROVER_isinfld(x) || __CPROVER_isnanld(x)) __CPROVER_assume(__CPROVER_isnanld(result)); else __CPROVER_assume(!__CPROVER_isnanld(result) && !__CPROVER_isinfld(result) && (x != 0 || result == 0)); return result; }
    \\
;

/// The text that the prelude appends.
pub const prelude = "\n/* sapo: the conversions of compiler-rt that zig.h calls, as C casts, and tan (decision 42). */\n" ++
    conversions_text() ++ tangents;

const testing = std.testing;

test "the prelude gives each conversion and each cast of zig.h a C cast as its body" {
    for ([_][]const u8{
        "\nzig_f64 __floatunsidf(uint32_t arg) { return (zig_f64)arg; }\n",
        "\nuint32_t __fixunsdfsi(zig_f64 arg) { return (uint32_t)arg; }\n",
        "\nint64_t __fixsfdi(zig_f32 arg) { return (int64_t)arg; }\n",
        "\nzig_f32 __floattisf(zig_i128 arg) { return (zig_f32)arg; }\n",
        "\nzig_f32 __truncdfsf2(zig_f64 arg) { return (zig_f32)arg; }\n",
        "\nzig_f64 __extendsfdf2(zig_f32 arg) { return (zig_f64)arg; }\n",
        "\nzig_compiler_rt_f16 __truncsfhf2(zig_f32 arg) { return (zig_compiler_rt_f16)arg; }\n",
        "\nzig_f128 __extendhftf2(zig_f16 arg) { return (zig_f128)arg; }\n",
        "\nzig_f80 __trunctfxf2(zig_f128 arg) { return (zig_f80)arg; }\n",
    }) |line| try testing.expect(std.mem.indexOf(u8, prelude, line) != null);
    try testing.expectEqual(5 * 12 + 5 * 4, std.mem.count(u8, prelude, "arg; }\n"));
    try testing.expectEqual(5, std.mem.count(u8, prelude, "#if zig_has_int128\n"));
    try testing.expectEqual(20, std.mem.count(u8, prelude, " && zig_has_f"));
}

test "the prelude gives tan, tanf and tanl the bounds of CBMC's sin, but for -1 and 1" {
    for ([_][]const u8{ "double tan(double x)", "float tanf(float x)", "long double tanl(long double x)" }) |name| {
        try testing.expect(std.mem.indexOf(u8, prelude, name) != null);
    }
    try testing.expectEqual(3, std.mem.count(u8, prelude, " && (x != 0 || result == 0)); return result; }"));
    for ([_][]const u8{ "!__CPROVER_isinfd(result)", "!__CPROVER_isinff(result)", "!__CPROVER_isinfld(result)" }) |bound| {
        try testing.expect(std.mem.indexOf(u8, prelude, bound) != null);
    }
    try testing.expectEqual(0, std.mem.count(u8, prelude, "result <= 1"));
}
