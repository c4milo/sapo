//! Proofs over `sapo.allocator`, whose each allocation can fail (decision 26). CBMC proves each
//! proof for each subset of the allocations that fail. It finds a read of freed memory, a double
//! free and a leak. A proof with `should_fail` must fail.

const std = @import("std");
const sapo = @import("sapo");

/// A list with room for one item takes a second one. The append moves the list to new memory, or
/// fails and keeps the list as it was. Sapo proves both paths.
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

/// A second `destroy` of one item. CBMC finds the double free, at the line of the second call.
pub fn proof_destroy_twice() void {
    const item = sapo.allocator.create(u8) catch return;
    sapo.allocator.destroy(item);
    sapo.allocator.destroy(item);
}

pub const proof_destroy_twice_options: sapo.Options = .{ .should_fail = true };

const Pair = struct { first: []u8, second: []u8 };

/// Copies two texts. The slip: when the second copy fails, nothing frees the first one.
fn copy_pair(gpa: std.mem.Allocator, first: []const u8, second: []const u8) !Pair {
    const first_copy = try gpa.dupe(u8, first);
    const second_copy = try gpa.dupe(u8, second);
    return .{ .first = first_copy, .second = second_copy };
}

/// Copies two texts, and frees the first copy when the second one fails.
fn copy_pair_fixed(gpa: std.mem.Allocator, first: []const u8, second: []const u8) !Pair {
    const first_copy = try gpa.dupe(u8, first);
    errdefer gpa.free(first_copy);
    const second_copy = try gpa.dupe(u8, second);
    return .{ .first = first_copy, .second = second_copy };
}

/// The proof frees each copy that it gets. A leak fails the proof, at the line of the proof.
pub fn proof_copy_pair_leaks() void {
    const pair = copy_pair(sapo.allocator, "ab", "cd") catch return;
    sapo.allocator.free(pair.first);
    sapo.allocator.free(pair.second);
}

pub const proof_copy_pair_leaks_options: sapo.Options = .{ .should_fail = true };

pub fn proof_copy_pair_fixed_frees_each_copy() void {
    const pair = copy_pair_fixed(sapo.allocator, "ab", "cd") catch return;
    sapo.allocator.free(pair.first);
    sapo.allocator.free(pair.second);
}

/// A list that takes no item allocates nothing, so no input reaches the asserts of
/// `sapo.allocator`. Those asserts take no reach check, so the proof proves (decision 38).
pub fn proof_empty_list_allocates_nothing() void {
    var list: std.ArrayList(u32) = .empty;
    defer list.deinit(sapo.allocator);
    sapo.assert(list.items.len == 0, "a list that takes no item holds none");
}

/// New memory of `len` zeros.
fn zeros(allocator: std.mem.Allocator, len: usize) std.mem.Allocator.Error![]u8 {
    const bytes = try allocator.alloc(u8, len);
    @memset(bytes, 0);
    return bytes;
}

/// An allocation of no bytes has no memory behind it, and `@memset` writes none.
pub fn proof_zeros_of_each_length() void {
    const len = sapo.any(usize);
    sapo.assume(len <= 4);
    const bytes = zeros(sapo.allocator, len) catch return;
    defer sapo.allocator.free(bytes);
    if (len > 0) sapo.assert(bytes[len - 1] == 0, "the last byte is 0");
    sapo.cover(len == 0, "a length of 0");
}
