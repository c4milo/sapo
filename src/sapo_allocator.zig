//! `sapo.allocator`: a `std.mem.Allocator` whose each allocation can fail (decision 26). In a
//! proof build, each allocation that does not fail is an object of CBMC's `malloc`, and each free
//! calls CBMC's `free`, so CBMC finds a use after free and a double free. In a replay, each
//! allocation that does not fail comes from `std.testing.allocator`, which panics at a double
//! free.

const std = @import("std");
const Alignment = std.mem.Alignment;
const sapo = @import("sapo.zig");
const sapo_check = @import("sapo_check.zig");
const proof_build = @import("sapo_replay.zig").proof_build;

/// The allocator. Each call of `alloc` fails when `sapo.any(bool)` is true, so CBMC proves the
/// proof for each subset of the allocations that fail. `resize` and `remap` refuse, so a caller
/// that grows or shrinks memory allocates new memory and copies.
pub const allocator: std.mem.Allocator = .{ .ptr = undefined, .vtable = &vtable };

const vtable: std.mem.Allocator.VTable = .{ .alloc = alloc, .resize = resize, .remap = remap, .free = free };

/// The externs whose bodies the driver writes in the prelude of the C: CBMC's `malloc`, which
/// never returns null there, its `free`, and the size of the object that a pointer points into.
extern fn sapo_malloc(len: usize) [*]u8;
extern fn sapo_free(memory: [*]u8) void;
extern fn sapo_object_size(memory: [*]const u8) usize;

fn alloc(_: *anyopaque, len: usize, alignment: Alignment, return_address: usize) ?[*]u8 {
    if (sapo.any(bool)) return null;
    if (!proof_build) return std.testing.allocator.rawAlloc(len, alignment, return_address);
    const memory = sapo_malloc(len);
    // CBMC gives each object an address that 2^48 divides at 16 object bits (decision 28).
    check(alignment.check(@intFromPtr(memory)), "the memory has the alignment that alloc asks for");
    return memory;
}

/// An assert of the allocator, as `sapo.assert` writes one. It calls the symbol of Sapo's own
/// asserts, which takes no reach check, since a proof need not reach each line of the allocator
/// (decision 38). It stays inline, so each caller gets a property of its own.
inline fn check(condition: bool, comptime message: []const u8) void {
    const symbol = comptime sapo_check.symbol(sapo_check.library_assert_prefix, message);
    const assert_call = @extern(*const fn (bool) callconv(.c) void, .{ .name = symbol });
    assert_call(condition);
}

fn resize(_: *anyopaque, _: []u8, _: Alignment, _: usize, _: usize) bool {
    return false;
}

fn remap(_: *anyopaque, _: []u8, _: Alignment, _: usize, _: usize) ?[*]u8 {
    return null;
}

fn free(_: *anyopaque, memory: []u8, alignment: Alignment, return_address: usize) void {
    if (!proof_build) return std.testing.allocator.rawFree(memory, alignment, return_address);
    check(sapo_object_size(memory.ptr) == memory.len, "free gives the length that alloc gave");
    sapo_free(memory.ptr);
}

const testing = std.testing;
const replay_taken = @import("sapo_replay.zig").replay_taken;

test "in a replay, an allocation fails when the replay says so, and else comes from std.testing.allocator" {
    const Proof = struct {
        var failed = false;
        fn run() void {
            const value = allocator.create(u64) catch {
                failed = true;
                return;
            };
            defer allocator.destroy(value);
            failed = false;
            value.* = 3;
        }
    };
    try testing.expectEqual(1, replay_taken(Proof.run, &.{1}));
    try testing.expect(Proof.failed);
    try testing.expectEqual(1, replay_taken(Proof.run, &.{0}));
    try testing.expect(!Proof.failed);
}

test "resize and remap refuse, so a caller allocates and copies" {
    const Proof = struct {
        var resized = true;
        var remapped = true;
        fn run() void {
            const memory = allocator.alloc(u8, 8) catch unreachable;
            defer allocator.free(memory);
            resized = allocator.resize(memory, 4);
            remapped = allocator.remap(memory, 16) != null;
        }
    };
    try testing.expectEqual(1, replay_taken(Proof.run, &.{0}));
    try testing.expect(!Proof.resized);
    try testing.expect(!Proof.remapped);
}
