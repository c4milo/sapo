//! A long input (decision 67). `any_slice` gives each byte of its storage any value in one step, so
//! a proof over a packet of 10,000 bytes needs no bound for the fill, and little memory.

const std = @import("std");
const sapo = @import("sapo");

/// The longest packet that the reader takes.
const packet_len_max = 10_000;

/// The bytes before the content of a record: a tag, and the length of the content in two bytes, the
/// high byte first.
const head_len = 3;

const Record = struct { tag: u8, content: []const u8 };

/// Reads the records of a packet, one after the other.
const Reader = struct {
    packet: []const u8,
    at: usize = 0,

    fn next(reader: *Reader) error{Truncated}!?Record {
        const rest = reader.packet[reader.at..];
        if (rest.len == 0) return null;
        if (rest.len < head_len) return error.Truncated;
        const content_len = std.mem.readInt(u16, rest[1..head_len], .big);
        if (rest.len - head_len < content_len) return error.Truncated;
        reader.at += head_len + content_len;
        return .{ .tag = rest[0], .content = rest[head_len..][0..content_len] };
    }
};

/// The bytes of content of the records with `tag`.
fn content_len_of(packet: []const u8, tag: u8) error{Truncated}!usize {
    var reader: Reader = .{ .packet = packet };
    var len: usize = 0;
    while (try reader.next()) |record| {
        if (record.tag == tag) len += record.content.len;
    }
    return len;
}

/// The reader stays inside the packet, and counts no byte that it did not pass.
fn read_holds(reader: Reader, len: usize, packet: []const u8) bool {
    return reader.packet.ptr == packet.ptr and reader.packet.len == packet.len and
        reader.at <= packet.len and len <= reader.at;
}

fn bytes_left(reader: Reader, len: usize, packet: []const u8) usize {
    _ = len;
    return packet.len - reader.at;
}

/// The read of any packet of up to 10,000 bytes stays inside it, and ends.
pub const proof_content_len_of_any_packet_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(content_len_of, read_holds, .{ .values = &.{ "reader", "len", "packet" }, .decreases = bytes_left }),
} };
pub fn proof_content_len_of_any_packet() void {
    var storage: [packet_len_max]u8 = undefined;
    const packet = sapo.any_slice(u8, &storage);
    const len = content_len_of(packet, sapo.any(u8)) catch return;
    sapo.assert(len <= packet.len, "the content is inside the packet");
}

/// One record can take the whole packet, and its last byte has any value.
pub fn proof_a_record_ends_at_the_last_byte() void {
    var storage: [packet_len_max]u8 = undefined;
    const packet = sapo.any_slice(u8, &storage);
    var reader: Reader = .{ .packet = packet };
    const record = (reader.next() catch return) orelse return;
    const content = record.content;
    sapo.cover(content.len == packet_len_max - head_len and content[content.len - 1] == 7, "a record takes the last byte");
    sapo.assert(content.len + head_len == reader.at, "the reader passes the head and the content");
}

/// The digit of each nibble. An integer of 4 bits lies in a byte, and only 16 values of that byte
/// are legal, so its fill keeps a pass for each item.
pub fn proof_each_nibble_has_a_digit() void {
    const digits = "0123456789abcdef";
    for (sapo.any([8]u4)) |nibble| sapo.assert(std.ascii.isHex(digits[nibble]), "the digit is hexadecimal");
}
