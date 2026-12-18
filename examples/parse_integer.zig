//! A parser of a decimal number from untrusted text, such as a port number in a URL, a
//! configuration file or a command line. A parser that multiplies and adds in the type of its
//! result wraps on a large number: "65536" then gives 0 in a `u16`.
//!
//! Three techniques:
//! - Compare the parser with a reference that computes in a wider type, over each text up to a
//!   length. A `u32` holds every number of up to 6 digits, so the reference cannot overflow.
//! - Write each value as text, and parse it back: the round trip must give the same value.
//! - Bound the length of the text with `sapo.any_slice`, and each loop with `.unwind`.

const std = @import("std");
const sapo = @import("sapo");

/// The most digits of a `u16`: 65535 has 5.
const digits_max = 5;

/// The longest text that the proofs give the parsers: one digit more than a `u16` holds.
const text_len_max = digits_max + 1;

/// The value of the decimal digits of `text`, or null when the text is empty, holds a byte that is
/// not a digit, or names a number above `maxInt(u16)`.
fn parse_u16(text: []const u8) ?u16 {
    if (text.len == 0) return null;
    var value: u16 = 0;
    for (text) |byte| {
        if (byte < '0' or byte > '9') return null;
        value = std.math.mul(u16, value, 10) catch return null;
        value = std.math.add(u16, value, byte - '0') catch return null;
    }
    return value;
}

/// The same parser with wrapping operations, as C writes it.
fn parse_u16_wrapping(text: []const u8) ?u16 {
    if (text.len == 0) return null;
    var value: u16 = 0;
    for (text) |byte| {
        if (byte < '0' or byte > '9') return null;
        value = value *% 10 +% (byte - '0');
    }
    return value;
}

/// What a parser must give for a text of at most `text_len_max` bytes: the number in a `u32`,
/// which holds it, and then a check against `maxInt(u16)`.
fn parse_reference(text: []const u8) ?u16 {
    std.debug.assert(text.len <= text_len_max);
    if (text.len == 0) return null;
    var value: u32 = 0;
    for (text) |byte| {
        if (byte < '0' or byte > '9') return null;
        value = value * 10 + (byte - '0');
    }
    if (value > std.math.maxInt(u16)) return null;
    return @intCast(value);
}

/// Writes `value` in decimal at the end of `buffer`, and gives the digits.
fn format_u16(value: u16, buffer: *[digits_max]u8) []const u8 {
    var rest = value;
    var start: usize = buffer.len;
    while (start > 0) {
        start -= 1;
        buffer[start] = '0' + @as(u8, @intCast(rest % 10));
        rest /= 10;
        if (rest == 0) return buffer[start..];
    }
    unreachable; // A `u16` has at most `digits_max` digits.
}

/// The parser agrees with the reference on each text of up to 6 bytes: each byte value, each
/// length, and each number up to 999999.
pub fn proof_parse_matches_the_reference() void {
    var storage: [text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    const parsed = parse_u16(text);
    sapo.assert(parsed == parse_reference(text), "the parser agrees with the reference");
    sapo.cover(parsed != null and parsed.? == std.math.maxInt(u16), "the parser can give the largest u16");
    sapo.cover(parsed == null and text.len == digits_max, "five digits can be too many");
}

pub const proof_parse_matches_the_reference_options: sapo.Options = .{ .unwind = text_len_max + 1 };

/// The wrapping parser gives a value for a number above `maxInt(u16)`.
pub fn proof_parse_wrapping_accepts_a_large_number() void {
    var storage: [text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    sapo.assert(parse_u16_wrapping(text) == parse_reference(text), "the parser agrees with the reference");
}

pub const proof_parse_wrapping_accepts_a_large_number_options: sapo.Options = .{
    .unwind = text_len_max + 1,
    .should_fail = true,
};

/// Each `u16` survives a round trip through its text.
pub fn proof_format_then_parse_gives_the_value() void {
    const value = sapo.any(u16);
    var buffer: [digits_max]u8 = undefined;
    const text = format_u16(value, &buffer);
    sapo.assert(parse_u16(text) == value, "parse gives back the value that format wrote");
}

pub const proof_format_then_parse_gives_the_value_options: sapo.Options = .{ .unwind = digits_max + 1 };
