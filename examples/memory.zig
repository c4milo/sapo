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
