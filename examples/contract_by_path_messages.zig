//! Messages that `examples/contract_by_path.zig` proves. A message is a length of two bytes, high
//! byte first, then that many bytes. No proof outside this file can name `Reader.int`, and a
//! generic function has no address.

const std = @import("std");

pub const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    /// The next integer, high byte first, or null when too few bytes are left.
    fn int(reader: *Reader, comptime Int: type) ?Int {
        const len = @sizeOf(Int);
        if (reader.bytes.len - reader.at < len) return null;
        defer reader.at += len;
        return std.mem.readInt(Int, reader.bytes[reader.at..][0..len], .big);
    }
};

/// The bytes that the messages hold after their lengths.
pub fn payload_len(bytes: []const u8) error{Cut}!usize {
    var reader: Reader = .{ .bytes = bytes };
    var total: usize = 0;
    while (reader.at < bytes.len) {
        const len = reader.int(u16) orelse return error.Cut;
        if (bytes.len - reader.at < len) return error.Cut;
        reader.at += len;
        total += len;
    }
    return total;
}
