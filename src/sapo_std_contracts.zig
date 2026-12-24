//! Contracts of functions of the standard library (decision 65). A file checks one of them in a
//! proof of its own, as it checks a contract that it writes, and its other proofs take the stub.

const std = @import("std");
const sapo = @import("sapo.zig");

/// The contract of `std.mem.findScalarPos` for bytes, which each search of `std.mem` for one byte
/// calls, such as `findScalar`, `indexOfScalar` and `splitScalar`. The result is null, or an index
/// of the slice, from `start` on, that holds `value`. No byte from `start` to the result, or to the
/// end of the slice when the result is null, holds `value`. The stub gives that last fact for the
/// byte at `index` alone, so CBMC reads one byte for it and not each one.
pub const find_byte = struct {
    /// The byte that the stub's last fact is about. A proof that needs the fact gives `index` a
    /// value before it calls the code. `check` gives it any value, so the fact holds for each one.
    pub var index: usize = 0;

    const Spec = struct {
        pub fn ensures(result: ?usize, slice: []const u8, start: usize, value: u8) bool {
            const found = result orelse return passed(slice, start, slice.len, value);
            return start <= found and found < slice.len and slice[found] == value and passed(slice, start, found, value);
        }
    };
    const path = "mem.findScalarPos";
    const contract = sapo.Contract(path, Spec);

    /// What a proof that calls `check` names: `.contract = sapo.std_contracts.find_byte.checked`.
    pub const checked = contract.checked;
    /// The stub that stands in for the search in the other proofs of the file.
    pub const stub = contract.stub;

    /// The invariants of the two loops of the search (decision 72), for the options of the proof that
    /// calls `check`. With them CaDiCaL proves any start of 64 bytes in a third of the time, and
    /// of 96 bytes in some minutes.
    pub const loop_invariants: []const sapo.LoopInvariant = &.{
        sapo.loop_invariant_private(path, blocks_hold, .{ .values = &.{ "i", "slice", "start_index", "value" }, .decreases = blocks_left }),
        sapo.loop_invariant_private(path, rest_holds, .{ .loop = 1, .values = &.{ sapo.passes, "i", "slice", "start_index", "value" } }),
    };

    /// Proves the contract for `arguments`: the slice, the start and the value. The search reads 16
    /// bytes at a time, so the proof needs an `.unwind` of 17 at least.
    pub inline fn check(arguments: struct { []const u8, usize, u8 }) void {
        index = sapo.any(usize);
        contract.check(arguments);
    }

    /// Holds before each pass of the loop that takes two blocks: more than two blocks are left, and no
    /// byte before them holds `value`.
    fn blocks_hold(i: usize, slice: []const u8, start: usize, value: u8) bool {
        const blocks_len = 2 * std.simd.suggestVectorLength(u8).?;
        return start <= i and i < slice.len and slice.len - i > blocks_len and passed(slice, start, i, value);
    }

    /// Each pass of that loop takes two blocks, so the loop ends.
    fn blocks_left(i: usize, slice: []const u8, _: usize, _: u8) usize {
        return slice.len - i;
    }

    /// Holds before each pass of the loop over the last bytes, which start at `i`.
    fn rest_holds(passes: usize, i: usize, slice: []const u8, start: usize, value: u8) bool {
        return start <= i and i <= slice.len and passes <= slice.len - i and passed(slice, start, i + passes, value);
    }

    /// Whether the byte at `index` is outside `start` to `end`, or does not hold `value`.
    fn passed(slice: []const u8, start: usize, end: usize, value: u8) bool {
        return index < start or index >= end or slice[index] != value;
    }
};

// Tests.

const testing = std.testing;

test "ensures of find_byte takes the result of the search, and no other result" {
    const text = "a=1;b=2;c";
    defer find_byte.index = 0;
    for (0..text.len + 2) |start| {
        const result = std.mem.findScalarPos(u8, text, start, ';');
        for (0..text.len + 2) |index| {
            find_byte.index = index;
            try testing.expect(find_byte.Spec.ensures(result, text, start, ';'));
        }
    }
    // Each wrong result fails for the index of the byte that shows it.
    find_byte.index = 3;
    try testing.expect(!find_byte.Spec.ensures(null, text, 0, ';'));
    try testing.expect(!find_byte.Spec.ensures(7, text, 0, ';'));
    try testing.expect(find_byte.Spec.ensures(7, text, 4, ';'));
    try testing.expect(!find_byte.Spec.ensures(4, text, 4, ';'));
    try testing.expect(!find_byte.Spec.ensures(3, text, 4, ';'));
    try testing.expect(!find_byte.Spec.ensures(text.len, text, 4, ';'));
}
