//! A variable-length integer, as Protocol Buffers, WebAssembly and DWARF write it (unsigned
//! LEB128). Each byte holds seven bits of the value, low bits first, and its top bit says that
//! another byte follows.
//!
//! Two properties matter to a format that a program hashes, signs or compares:
//! - A round trip: decode gives back each value that encode wrote.
//! - One form for each value: decode accepts only the bytes that encode writes. A lenient decoder
//!   also accepts a longer form, such as `0x80 0x00` for 0. Two programs that hash the bytes then
//!   disagree on one value.
//!
//! The technique: a proof over any bytes up to a length, which decodes them, encodes the value
//! again, and requires the same bytes.

const std = @import("std");
const sapo = @import("sapo");

/// The bits of the value in each byte.
const group_bits = 7;
/// The bits of a group in a byte.
const group_mask = 0x7f;
/// The top bit of a byte, set when another byte follows.
const continuation_bit = 0x80;
/// The most bytes of a `u64`: ten groups of seven bits hold its 64 bits.
const bytes_max = 10;

/// A decoded value, and the count of bytes that it took.
const Decoded = struct { value: u64, len: usize };

/// Writes `value` to `out`, and gives the count of bytes that it wrote.
fn encode(value: u64, out: *[bytes_max]u8) usize {
    var rest = value;
    for (out, 0..) |*byte, index| {
        const group: u8 = @truncate(rest & group_mask);
        rest >>= group_bits;
        if (rest == 0) {
            byte.* = group;
            return index + 1;
        }
        byte.* = group | continuation_bit;
    }
    unreachable; // Ten groups of seven bits hold the 64 bits of a `u64`.
}

/// The value at the start of `bytes`, or null when the bytes end before the value does, when the
/// value does not fit in a `u64`, or when the bytes are a longer form of a shorter encoding.
fn decode(bytes: []const u8) ?Decoded {
    var value: u64 = 0;
    for (bytes[0..@min(bytes.len, bytes_max)], 0..) |byte, index| {
        // The tenth byte holds bit 63 alone, so a larger byte names a value above `maxInt(u64)`.
        if (index == bytes_max - 1 and byte > 1) return null;
        const shift: u6 = @intCast(index * group_bits);
        value |= @as(u64, byte & group_mask) << shift;
        if (byte & continuation_bit == 0) {
            // A last group of zero after another group adds nothing to the value.
            if (byte == 0 and index > 0) return null;
            return .{ .value = value, .len = index + 1 };
        }
    }
    return null;
}

/// The same decoder without the check of a last group of zero, as many decoders are written.
fn decode_lenient(bytes: []const u8) ?Decoded {
    var value: u64 = 0;
    for (bytes[0..@min(bytes.len, bytes_max)], 0..) |byte, index| {
        if (index == bytes_max - 1 and byte > 1) return null;
        const shift: u6 = @intCast(index * group_bits);
        value |= @as(u64, byte & group_mask) << shift;
        if (byte & continuation_bit == 0) return .{ .value = value, .len = index + 1 };
    }
    return null;
}

/// Each `u64` survives a round trip, and decode takes each byte that encode wrote.
pub fn proof_decode_gives_back_the_encoded_value() void {
    const value = sapo.any(u64);
    var buffer: [bytes_max]u8 = undefined;
    const len = encode(value, &buffer);
    // `.?` is a Zig safety check: the proof fails when decode refuses the bytes.
    const decoded = decode(buffer[0..len]).?;
    sapo.assert(decoded.value == value, "decode gives the value that encode wrote");
    sapo.assert(decoded.len == len, "decode takes each byte that encode wrote");
    sapo.cover(len == bytes_max, "a value can take ten bytes");
}

pub const proof_decode_gives_back_the_encoded_value_options: sapo.Options = .{ .unwind = bytes_max + 1 };

/// Requires that `decoded`, from the start of `bytes`, is the one form that encode writes.
fn expect_one_form(bytes: []const u8, decoded: Decoded) void {
    var buffer: [bytes_max]u8 = undefined;
    const len = encode(decoded.value, &buffer);
    sapo.assert(len == decoded.len, "the value has no longer form");
    sapo.assert(std.mem.eql(u8, buffer[0..len], bytes[0..len]), "the bytes are the ones encode writes");
}

/// Decode accepts only the bytes that encode writes, for each input of up to eleven bytes. The
/// proof also shows that decode reads no byte past the end of its input.
pub fn proof_decode_accepts_one_form_of_each_value() void {
    var storage: [bytes_max + 1]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    if (decode(bytes)) |decoded| {
        expect_one_form(bytes, decoded);
        sapo.cover(decoded.len < bytes.len, "decode can stop before the end of its input");
    }
}

pub const proof_decode_accepts_one_form_of_each_value_options: sapo.Options = .{ .unwind = bytes_max + 2 };

/// The lenient decoder accepts `0x80 0x00`, a second form of 0.
pub fn proof_decode_lenient_accepts_two_forms() void {
    var storage: [bytes_max + 1]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    if (decode_lenient(bytes)) |decoded| expect_one_form(bytes, decoded);
}

pub const proof_decode_lenient_accepts_two_forms_options: sapo.Options = .{
    .unwind = bytes_max + 2,
    .should_fail = true,
};
