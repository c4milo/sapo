//! A module of functions over buffers, each with a precondition, which
//! `examples/automatic_contracts.zig` proves under their contracts. One function holds a slip.

const std = @import("std");

/// The length of the header of a packet.
pub const header_len = 8;

/// Copies `source` to the start of `target`. The caller gives a target as long as the source, or
/// longer.
pub fn copy(target: []u8, source: []const u8) void {
    @memcpy(target[0..source.len], source);
}

/// The last byte of `items`. The caller gives one byte or more. The slip: it gives the first
/// byte, which no safety check of Zig finds.
pub fn last(items: []const u8) u8 {
    return items[0];
}

/// The sum of the header of `packet`, modulo 256. The caller gives a whole header.
pub fn header_sum(packet: []const u8) u8 {
    var sum: u8 = 0;
    for (packet[0..header_len]) |byte| sum +%= byte;
    return sum;
}
