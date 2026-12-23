//! The parser that `std_contracts.zig` proves. A message has a tag byte, a length word that counts
//! itself and the payload, and the payload. A payload of settings has pairs of C strings, a name
//! and a value, and ends with an empty name.

const std = @import("std");

pub const Error = error{ TooShort, BadLength, NoEnd, BytesLeft };

/// The bytes of the length word, high byte first.
const length_len = 4;

pub const Message = struct {
    tag: u8,
    payload: []const u8,
};

/// The message at the start of `bytes`.
pub fn parse(bytes: []const u8) Error!Message {
    if (bytes.len < 1 + length_len) return error.TooShort;
    const len = std.mem.readInt(u32, bytes[1..][0..length_len], .big);
    if (len < length_len) return error.BadLength;
    if (len > bytes.len - 1) return error.TooShort;
    return .{ .tag = bytes[0], .payload = bytes[1..][length_len..len] };
}

/// Takes one C string after another from `bytes`.
pub const Strings = struct {
    bytes: []const u8,
    at: usize = 0,

    /// The next string, without its zero byte.
    pub fn next(strings: *Strings) Error![]const u8 {
        const start = strings.at;
        const end = std.mem.findScalarPos(u8, strings.bytes, start, 0) orelse return error.NoEnd;
        strings.at = end + 1;
        return strings.bytes[start..end];
    }
};

/// The count of the settings in `payload`.
pub fn count_settings(payload: []const u8) Error!usize {
    var strings: Strings = .{ .bytes = payload };
    var count: usize = 0;
    while ((try strings.next()).len > 0) {
        _ = try strings.next();
        count += 1;
    }
    if (strings.at != payload.len) return error.BytesLeft;
    return count;
}
