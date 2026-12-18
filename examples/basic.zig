//! Proofs over small functions, one for each kind of result sapo reports. A proof with
//! `should_fail` must fail: `zig build examples` passes only when each proof gives its result.

const std = @import("std");
const sapo = @import("sapo");

fn midpoint_naive(low: u32, high: u32) u32 {
    return (low + high) / 2;
}

fn midpoint(low: u32, high: u32) u32 {
    std.debug.assert(low <= high);
    return low + (high - low) / 2;
}

fn element(octets: []const u8, index: usize) u8 {
    return octets[index];
}

/// The sum of a slice, in a wider type, so it cannot overflow for a short slice.
fn sum(values: []const u8) u16 {
    var total: u16 = 0;
    for (values) |value| total += value;
    return total;
}

const Color = enum(u8) { red = 1, green = 2, blue = 7 };

/// Doubles a value of at most 63; wraps a value above 100. A value from 64 to 100 overflows.
inline fn twice(value: u7) u7 {
    if (value > 100) return value - 100;
    return value * 2;
}

pub fn proof_midpoint_naive_overflows() void {
    _ = midpoint_naive(sapo.any(u32), sapo.any(u32));
}

pub const proof_midpoint_naive_overflows_options: sapo.Options = .{ .should_fail = true };

pub fn proof_midpoint_stays_between() void {
    const low = sapo.any(u32);
    const high = sapo.any(u32);
    sapo.assume(low <= high);
    const middle = midpoint(low, high);
    sapo.assert(low <= middle and middle <= high, "the midpoint is between its ends");
}

pub fn proof_midpoint_assert_fails_without_assume() void {
    _ = midpoint(sapo.any(u32), sapo.any(u32));
}

pub const proof_midpoint_assert_fails_without_assume_options: sapo.Options = .{ .should_fail = true };

pub fn proof_element_out_of_bounds() void {
    const octets = [_]u8{ 1, 2, 3, 4 };
    const index = sapo.any(usize);
    sapo.assume(index <= octets.len);
    _ = element(&octets, index);
}

pub const proof_element_out_of_bounds_options: sapo.Options = .{ .should_fail = true };

pub fn proof_sum_of_short_slice() void {
    var storage: [6]u8 = undefined;
    const values = sapo.any_slice(u8, &storage);
    const total = sum(values);
    sapo.assert(total <= 6 * 255, "the sum is at most six times the largest octet");
    sapo.cover(total == 6 * 255, "the sum reaches its largest value");
}

pub const proof_sum_of_short_slice_options: sapo.Options = .{ .unwind = 7, .solver = .cadical };

pub fn proof_sort_orders_any_array() void {
    var values = sapo.any([5]u8);
    std.sort.insertion(u8, &values, {}, std.sort.asc(u8));
    for (values[0 .. values.len - 1], values[1..]) |before, after| {
        sapo.assert(before <= after, "each value is at most the next");
    }
}

pub const proof_sort_orders_any_array_options: sapo.Options = .{ .solver = .kissat };

pub fn proof_enum_takes_only_named_values() void {
    const color = sapo.any(Color);
    const value = @intFromEnum(color);
    sapo.assert(value == 1 or value == 2 or value == 7, "a color is red, green or blue");
}

pub fn proof_inline_twice_overflows() void {
    _ = twice(sapo.any(u7));
}

pub const proof_inline_twice_overflows_options: sapo.Options = .{ .should_fail = true };

pub fn proof_unwind_bound_too_small() void {
    var storage: [8]u8 = undefined;
    _ = sum(sapo.any_slice(u8, &storage));
}

pub const proof_unwind_bound_too_small_options: sapo.Options = .{ .unwind = 3, .should_fail = true };
