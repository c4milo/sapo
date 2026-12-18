//! Alignment of an address or an offset, as an allocator, a page table or a buffer of records
//! computes it. The classic formula `(address + alignment - 1) & ~(alignment - 1)` overflows when
//! the address is near the top of the address space.
//!
//! The technique: state each property that the callers rely on as a `sapo.assert`. Here the
//! result is a multiple of the alignment, it is not below the address, and it is the nearest such
//! multiple. A function that needs a power of two checks it with `std.debug.assert`, so a proof
//! that passes any alignment fails at that assertion.

const std = @import("std");
const sapo = @import("sapo");

/// True when exactly one bit of `value` is set.
fn is_power_of_two(value: usize) bool {
    return value != 0 and value & (value - 1) == 0;
}

/// The classic formula. `address + alignment - 1` overflows near `maxInt(usize)`.
fn align_forward_naive(address: usize, alignment: usize) usize {
    std.debug.assert(is_power_of_two(alignment));
    return (address + alignment - 1) & ~(alignment - 1);
}

/// The nearest multiple of `alignment` at or above `address`, or null when it does not fit in a
/// `usize`.
fn align_forward(address: usize, alignment: usize) ?usize {
    std.debug.assert(is_power_of_two(alignment));
    const mask = alignment - 1;
    const sum = std.math.add(usize, address, mask) catch return null;
    return sum & ~mask;
}

/// The bit trick gives the same answer as a count of the set bits.
pub fn proof_is_power_of_two_has_one_bit() void {
    const value = sapo.any(usize);
    sapo.assert(is_power_of_two(value) == (@popCount(value) == 1), "a power of two has one bit set");
}

pub fn proof_align_forward_naive_overflows() void {
    const alignment = sapo.any(usize);
    sapo.assume(is_power_of_two(alignment));
    _ = align_forward_naive(sapo.any(usize), alignment);
}

pub const proof_align_forward_naive_overflows_options: sapo.Options = .{ .should_fail = true };

/// A caller that passes an alignment that is not a power of two, such as 0 or 3, breaks the
/// precondition. The proof fails at the `std.debug.assert` inside `align_forward`.
pub fn proof_align_forward_needs_a_power_of_two() void {
    _ = align_forward(sapo.any(usize), sapo.any(usize));
}

pub const proof_align_forward_needs_a_power_of_two_options: sapo.Options = .{ .should_fail = true };

pub fn proof_align_forward_gives_the_nearest_multiple() void {
    const address = sapo.any(usize);
    const alignment = sapo.any(usize);
    sapo.assume(is_power_of_two(alignment));
    if (align_forward(address, alignment)) |aligned| {
        sapo.assert(aligned % alignment == 0, "the result is a multiple of the alignment");
        sapo.assert(aligned >= address, "the result is not below the address");
        sapo.assert(aligned - address < alignment, "no multiple lies between the address and the result");
        sapo.cover(aligned > address, "the result can move the address");
    } else {
        const top = @as(u128, address) + alignment - 1;
        sapo.assert(top > std.math.maxInt(usize), "a null result does not fit in a usize");
    }
}
