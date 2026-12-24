//! The solvers that a proof can choose (decisions 13 and 60). Z3 proves that two forms of one
//! product are equal. Each solver must also give the right result of each operation that Zig checks
//! for overflow, since CBMC 6.11.0 writes a wrong formula of them for one solver that Sapo refuses.

const std = @import("std");
const sapo = @import("sapo");

/// The value of a polynomial of degree 2, with two products in place of three.
fn polynomial(x: u32, a: u32, b: u32, c: u32) u32 {
    return (a *% x +% b) *% x +% c;
}

/// No SAT solver had a result in 30 s. Z3 reads each product as a product, and not as bits.
pub fn proof_polynomial_has_its_value() void {
    const x = sapo.any(u32);
    const a = sapo.any(u32);
    const b = sapo.any(u32);
    const c = sapo.any(u32);
    sapo.assert(polynomial(x, a, b, c) == a *% x *% x +% b *% x +% c, "both forms give one value");
}

pub const proof_polynomial_has_its_value_options: sapo.Options = .{ .solver = .z3 };

/// The value of an operation in `Int`, and whether it passes the ends of the type.
fn Result(comptime Int: type) type {
    return struct { value: Int, overflows: u1 };
}

/// The result that the compiler computes with no end of a type.
fn result_of(comptime Int: type, comptime exact: comptime_int) Result(Int) {
    const Bits = std.meta.Int(.unsigned, @typeInfo(Int).int.bits);
    const overflows = exact < std.math.minInt(Int) or exact > std.math.maxInt(Int);
    return .{ .value = @bitCast(@as(Bits, @mod(exact, 1 << @typeInfo(Int).int.bits))), .overflows = @intFromBool(overflows) };
}

/// The most pairs of `check_width`.
const pairs_len = 5;

/// Pairs that pass each end of the type, with the highest bit of the result set and clear, and a
/// pair that passes none.
fn pairs_of(comptime Int: type) [pairs_len][2]comptime_int {
    const low = std.math.minInt(Int);
    const high = std.math.maxInt(Int);
    const half = 1 << (@typeInfo(Int).int.bits / 2);
    return .{ .{ high, high }, .{ low, high }, .{ low, 1 }, .{ half, half }, .{ 3, 5 } };
}

/// Checks each operation of `Int` on each pair against the compiler's result. The solver chooses
/// the pair, so CBMC cannot compute an operation itself.
fn check_width(comptime Int: type) void {
    const index = sapo.any(u3);
    sapo.assume(index < pairs_len);
    var left: Int = undefined;
    var right: Int = undefined;
    var sum: Result(Int) = undefined;
    var difference: Result(Int) = undefined;
    var product: Result(Int) = undefined;
    inline for (comptime pairs_of(Int), 0..) |pair, at| if (index == at) {
        left = pair[0];
        right = pair[1];
        sum = comptime result_of(Int, pair[0] + pair[1]);
        difference = comptime result_of(Int, pair[0] - pair[1]);
        product = comptime result_of(Int, pair[0] * pair[1]);
    };
    const given_sum = @addWithOverflow(left, right);
    sapo.assert(given_sum[0] == sum.value and given_sum[1] == sum.overflows, "the sum is right");
    const given_difference = @subWithOverflow(left, right);
    sapo.assert(given_difference[0] == difference.value and given_difference[1] == difference.overflows, "the difference is right");
    const given_product = @mulWithOverflow(left, right);
    sapo.assert(given_product[0] == product.value and given_product[1] == product.overflows, "the product is right");
}

fn check_each_width() void {
    inline for (.{ u32, i32, u64, i64, u128, i128 }) |Int| check_width(Int);
}

/// A product of two operands that passes the end of the type, with the highest bit of the result
/// clear. A solver that proves it reads the wrong bit as the overflow.
fn check_slip() void {
    const half = 1 << 16;
    const left = sapo.any(i32);
    const right = sapo.any(i32);
    sapo.assume(left >= half and left <= half and right >= half and right <= half);
    _ = left * right;
}

pub fn proof_minisat_overflow() void {
    check_each_width();
}
pub const proof_minisat_overflow_options: sapo.Options = .{ .solver = .minisat };

pub fn proof_minisat_overflow_slip() void {
    check_slip();
}
pub const proof_minisat_overflow_slip_options: sapo.Options = .{ .solver = .minisat, .should_fail = true };

pub fn proof_cadical_overflow() void {
    check_each_width();
}
pub const proof_cadical_overflow_options: sapo.Options = .{ .solver = .cadical };

pub fn proof_cadical_overflow_slip() void {
    check_slip();
}
pub const proof_cadical_overflow_slip_options: sapo.Options = .{ .solver = .cadical, .should_fail = true };

pub fn proof_kissat_overflow() void {
    check_each_width();
}
pub const proof_kissat_overflow_options: sapo.Options = .{ .solver = .kissat };

pub fn proof_kissat_overflow_slip() void {
    check_slip();
}
pub const proof_kissat_overflow_slip_options: sapo.Options = .{ .solver = .kissat, .should_fail = true };

pub fn proof_z3_overflow() void {
    check_each_width();
}
pub const proof_z3_overflow_options: sapo.Options = .{ .solver = .z3 };

pub fn proof_z3_overflow_slip() void {
    check_slip();
}
pub const proof_z3_overflow_slip_options: sapo.Options = .{ .solver = .z3, .should_fail = true };
