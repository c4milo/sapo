//! Proofs over memory that Zig's standard library manages: an allocator and a copy. Each call of
//! `std.mem.Allocator` reads `@returnAddress()` (decision 27), and each `@memcpy` checks that its
//! two slices do not overlap (decision 28). A proof with `should_fail` must fail.

const std = @import("std");
const sapo = @import("sapo");

/// Two allocations of a `std.heap.FixedBufferAllocator` hold different memory.
pub fn proof_fixed_buffer_allocations_differ() void {
    var buffer: [16]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const allocator = fixed.allocator();
    const first = allocator.create(u32) catch return;
    const second = allocator.create(u32) catch return;
    second.* = 7;
    first.* = sapo.any(u32);
    sapo.assert(second.* == 7, "a write to the first allocation leaves the second");
    allocator.destroy(second);
    allocator.destroy(first);
}

/// A buffer of 16 bytes holds four `u32`, and no fifth. `catch unreachable` is a property: sapo
/// proves that the first allocation cannot fail.
pub fn proof_fixed_buffer_runs_out() void {
    var buffer: [16]u8 align(@alignOf(u32)) = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const allocator = fixed.allocator();
    const values = allocator.alloc(u32, 4) catch unreachable;
    sapo.assert(values.len == 4, "the allocation holds four values");
    if (allocator.create(u32)) |_| sapo.assert(false, "a fifth value does not fit") else |_| {}
}

noinline fn address_of_caller() usize {
    return @returnAddress();
}

/// `std.debug` reads `@returnAddress()` and `@frameAddress()`. sapo gives each the value 0, as
/// zig.h does for a C compiler without the builtins (decision 27).
pub fn proof_addresses_are_zero() void {
    sapo.assert(address_of_caller() == 0, "the return address is 0");
    sapo.assert(@frameAddress() == 0, "the frame address is 0");
}

/// `@memcpy` copies between two arrays, which never overlap. The source is a constant, which the C
/// names as a static object.
pub fn proof_copy_between_arrays() void {
    const source: [4]u8 = .{ 1, 2, 3, 4 };
    var target: [4]u8 = undefined;
    const len = sapo.any(usize);
    sapo.assume(len <= source.len);
    @memcpy(target[0..len], source[0..len]);
    for (target[0..len], source[0..len]) |copied, original| sapo.assert(copied == original, "each byte arrives");
}

pub const proof_copy_between_arrays_options: sapo.Options = .{ .unwind = 5 };

/// `@memcpy` copies between the two halves of one array, which do not overlap.
pub fn proof_copy_between_halves() void {
    var buffer: [8]u8 = .{ 1, 2, 3, 4, 5, 6, 7, 8 };
    const len = sapo.any(usize);
    sapo.assume(len <= buffer.len / 2);
    @memcpy(buffer[0..len], buffer[buffer.len / 2 ..][0..len]);
    if (len > 0) sapo.assert(buffer[0] == 5, "the first byte of the second half arrives");
}

/// `@memcpy` refuses two slices of one array that overlap: Zig's check fails at the call.
pub fn proof_copy_within_one_array_overlaps() void {
    var buffer: [8]u8 = @splat(0);
    const len = sapo.any(usize);
    sapo.assume(len >= 2 and len < buffer.len);
    @memcpy(buffer[0..len], buffer[1 .. len + 1]);
}

pub const proof_copy_within_one_array_overlaps_options: sapo.Options = .{ .should_fail = true };

/// A `std.ArrayList` that cannot grow in place copies its items to new memory with `@memcpy`.
pub fn proof_array_list_copies_as_it_grows() void {
    var buffer: [256]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&buffer);
    const allocator = fixed.allocator();
    var list: std.ArrayList(u8) = .empty;
    list.ensureTotalCapacityPrecise(allocator, 1) catch unreachable;
    const first = sapo.any(u8);
    list.appendAssumeCapacity(first);
    // An allocation after the list's memory, so that the list cannot grow in place.
    _ = allocator.create(u8) catch unreachable;
    list.append(allocator, 2) catch unreachable;
    sapo.assert(list.items[0] == first, "the first item moves with the list");
    sapo.assert(list.items[1] == 2, "the second item follows it");
}

const Handler = *const fn (u32) u32;

fn twice(value: u32) u32 {
    return value *% 2;
}

fn next(value: u32) u32 {
    return value +% 1;
}

/// A copy of pointers to functions, which C declares with the name inside the type.
pub fn proof_copy_pointers_to_functions() void {
    const table = [_]Handler{ twice, next, twice };
    var handlers: [table.len]Handler = undefined;
    const len = sapo.any(usize);
    sapo.assume(len <= table.len);
    @memcpy(handlers[0..len], table[0..len]);
    if (len > 1) sapo.assert(handlers[1](4) == 5, "the second handler gives the next value");
}
