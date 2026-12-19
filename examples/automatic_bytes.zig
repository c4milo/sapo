//! A module of functions over bytes, which `examples/automatic.zig` proves with one declaration.
//! Two functions hold a slip, one has a precondition, and one is generic.

const std = @import("std");

/// The sum of the bytes, modulo 256.
pub fn checksum(bytes: []const u8) u8 {
    var sum: u8 = 0;
    for (bytes) |byte| sum +%= byte;
    return sum;
}

/// The average of two bytes, rounded down. The slip: `a + b` overflows when the sum passes 255.
pub fn average(a: u8, b: u8) u8 {
    return (a + b) / 2;
}

/// Adds one to the count, and wraps from the largest value to 0.
pub fn increment(count: *u32) void {
    count.* +%= 1;
}

/// A copy of `bytes` that the caller owns.
pub fn duplicate(allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error![]u8 {
    return allocator.dupe(u8, bytes);
}

/// The byte at `index`. The caller gives an index below `bytes.len`, which the contract of the
/// proof file states.
pub fn at(bytes: []const u8, index: usize) u8 {
    return bytes[index];
}

/// The larger of two values of any type. The set proves it for each type of `.types`.
pub fn larger(comptime T: type, a: T, b: T) T {
    return if (a > b) a else b;
}

/// A copy of `bytes` with their checksum after them, which the caller owns. The slip: no
/// `errdefer` frees the copy when the second allocation fails.
pub fn sealed(allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error![]u8 {
    const copy = try allocator.dupe(u8, bytes);
    const sum = try allocator.create(u8);
    defer allocator.destroy(sum);
    sum.* = checksum(copy);
    const out = try allocator.realloc(copy, copy.len + 1);
    out[copy.len] = sum.*;
    return out;
}
