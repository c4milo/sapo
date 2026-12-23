//! Casts of vectors whose items fill no whole bytes (decision 70). A fast scan compares 16 bytes at
//! once, and `@bitCast` gives it one bit for each lane. Zig 0.16's C gets such a cast wrong, and sapo
//! writes it as Zig defines it: item `i` has the bits after those of item `i - 1`.

const std = @import("std");
const sapo = @import("sapo");

/// The bytes that one step of the scan compares.
const block_len = 16;
const Block = @Vector(block_len, u8);

/// The index of the first `byte` in `bytes`, or null. It compares `block_len` bytes at once while that
/// many remain, then one at a time.
fn index_of(bytes: []const u8, byte: u8) ?usize {
    const wanted: Block = @splat(byte);
    var at: usize = 0;
    while (at + block_len <= bytes.len) : (at += block_len) {
        const block: Block = bytes[at..][0..block_len].*;
        const equal: u16 = @bitCast(block == wanted);
        if (equal != 0) return at + @ctz(equal);
    }
    for (bytes[at..], at..) |one, index| {
        if (one == byte) return index;
    }
    return null;
}

const each_lane: sapo.Options = .{ .unwind = block_len + 1 };

/// The scan gives the first place of the byte, or null when no place holds it.
pub fn proof_index_of_finds_the_first() void {
    var storage: [40]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    const byte = sapo.any(u8);
    const found = index_of(bytes, byte) orelse bytes.len;
    if (found < bytes.len) sapo.assert(bytes[found] == byte, "the byte is at the index");
    // Any place before the index, so one assert covers each place.
    const place = sapo.any(usize);
    sapo.assume(place < found);
    sapo.assert(bytes[place] != byte, "no place before it holds the byte");
}

pub const proof_index_of_finds_the_first_options = each_lane;

/// Bit `i` of the integer is lane `i`, in both directions.
pub fn proof_a_bit_for_each_lane() void {
    const lanes = sapo.any(@Vector(block_len, bool));
    const mask: u16 = @bitCast(lanes);
    const back: [block_len]bool = @as(@Vector(block_len, bool), @bitCast(mask));
    const lane = sapo.any(u4);
    const each: [block_len]bool = lanes;
    sapo.assert((mask >> lane) & 1 == @intFromBool(each[lane]), "the bit is the lane");
    sapo.assert(back[lane] == each[lane], "the cast back gives the lane");
}

/// The mask of 16 lanes has more values than its first bit has.
pub fn proof_a_mask_is_more_than_its_first_bit() void {
    const mask: u16 = @bitCast(sapo.any(@Vector(block_len, bool)));
    sapo.assert(mask <= 1, "only the first lane counts");
}

pub const proof_a_mask_is_more_than_its_first_bit_options: sapo.Options = .{ .should_fail = true };

/// Items of 4 and of 24 bits, with a sign and without one, and items that share a byte.
pub fn proof_items_of_other_widths() void {
    const bits = sapo.any(u16);
    const nibbles: [4]u4 = @as(@Vector(4, u4), @bitCast(bits));
    const signed: [4]i4 = @as(@Vector(4, i4), @bitCast(bits));
    const place = sapo.any(u2);
    const nibble: u4 = @truncate(bits >> (@as(u4, place) * 4));
    sapo.assert(nibbles[place] == nibble, "each item of 4 bits");
    sapo.assert(signed[place] == @as(i4, @bitCast(nibble)), "each signed item");
    sapo.assert(@as(u16, @bitCast(@as(@Vector(4, i4), signed))) == bits, "the signed items give the bits back");

    const bytes = sapo.any([6]u8);
    const pair: [2]u24 = @as(@Vector(2, u24), @bitCast(bytes));
    sapo.assert(pair[1] == std.mem.readInt(u24, bytes[3..6], .little), "each item of 24 bits");
    const triples: [4]u12 = @as(@Vector(4, u12), @bitCast(bytes));
    sapo.assert(triples[1] == @as(u12, bytes[2]) << 4 | bytes[1] >> 4, "an item that starts inside a byte");
}

/// A mask of 128 lanes, and one as a packed struct.
pub fn proof_a_wide_mask_and_flags() void {
    const lanes = sapo.any(@Vector(128, bool));
    const mask: u128 = @bitCast(lanes);
    sapo.assert(mask >> 127 == @intFromBool(lanes[127]), "the highest bit is the last lane");
    const Flags = packed struct { first: bool, rest: u7 };
    const eight = sapo.any(@Vector(8, bool));
    const flags: Flags = @bitCast(eight);
    sapo.assert(flags.first == eight[0] and flags.rest >> 6 == @intFromBool(eight[7]), "a field takes the bits of its lanes");
}

/// sapo does not write a cast to a float, so this proof is NOT DECIDED, and the report names the line.
pub fn proof_a_cast_to_a_float_is_not_decided() void {
    const float: f32 = @bitCast(sapo.any(@Vector(32, bool)));
    sapo.assert(float != 1.5, "some lanes give 1.5");
}
