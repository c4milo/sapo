//! Proofs over `sapo.allocator`, whose each allocation can fail (decision 26). CBMC proves each
//! proof for each subset of the allocations that fail, and finds a read of freed memory. A proof
//! with `should_fail` must fail.

const std = @import("std");
const sapo = @import("sapo");

/// A list with room for one item takes a second one. The append moves the list to new memory, or
/// fails and keeps the list as it was. sapo proves both paths.
pub fn proof_append_moves_the_list() void {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(sapo.allocator);
    const first = sapo.any(u32);
    list.ensureTotalCapacityPrecise(sapo.allocator, 1) catch return;
    list.appendAssumeCapacity(first);
    if (list.append(sapo.allocator, first +% 1)) |_| {
        sapo.assert(list.items.len == 2 and list.items[0] == first, "the moved list keeps its first item");
    } else |_| {
        sapo.cover(true, "the second append can fail");
        sapo.assert(list.items.len == 1 and list.items[0] == first, "a failed append keeps the list");
    }
}

/// A read of an item after `destroy` frees it. CBMC finds the read of freed memory.
pub fn proof_read_after_destroy() void {
    const item = sapo.allocator.create(u32) catch return;
    item.* = 7;
    sapo.allocator.destroy(item);
    sapo.assert(item.* == 7, "the item keeps its value");
}

pub const proof_read_after_destroy_options: sapo.Options = .{ .should_fail = true };

/// `free` takes the slice that `alloc` gave. A shorter slice fails the check of `sapo.allocator`.
pub fn proof_free_with_a_short_length() void {
    const bytes = sapo.allocator.alloc(u8, 4) catch return;
    const short: []u8 = bytes[0..3];
    sapo.allocator.free(short);
}

pub const proof_free_with_a_short_length_options: sapo.Options = .{ .should_fail = true };
