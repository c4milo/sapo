//! A scanner that gives the same messages however the reads of a socket split them. A proof of one
//! call, from each state that the scanner can be in, covers each call of each read (induction).

const std = @import("std");
const sapo = @import("sapo");

const header_len = 2;
const payload_len_max = 16;
const message_len_max = header_len + payload_len_max;

/// Joins the parts of each message: a length of two bytes, and then that many bytes.
pub const Scanner = struct {
    buffer: [message_len_max]u8 = undefined,
    have: usize = 0,

    /// Takes bytes from the front of `rest` up to the end of one message, and gives that message.
    /// Gives null when `rest` ends first. The message is good until the next call.
    pub fn next(scanner: *Scanner, rest: *[]const u8) error{TooLong}!?[]const u8 {
        if (!scanner.fill(rest, header_len)) return null;
        const len = std.mem.readInt(u16, scanner.buffer[0..header_len], .big);
        if (len > payload_len_max) return error.TooLong;
        if (!scanner.fill(rest, header_len + len)) return null;
        scanner.have = 0;
        return scanner.buffer[0 .. header_len + len];
    }

    /// Copies bytes until the buffer holds `wanted`. Gives false when `rest` ends first.
    fn fill(scanner: *Scanner, rest: *[]const u8, wanted: usize) bool {
        const take = @min(wanted -| scanner.have, rest.len);
        @memcpy(scanner.buffer[scanner.have..][0..take], rest.*[0..take]);
        scanner.have += take;
        rest.* = rest.*[take..];
        return scanner.have >= wanted;
    }
};

/// The slip: it takes each read as whole messages, and drops the part of a message at its end.
fn next_slip(rest: *[]const u8) ?[]const u8 {
    const bytes = rest.*;
    if (bytes.len < header_len) return null;
    const whole = header_len + @as(usize, std.mem.readInt(u16, bytes[0..header_len], .big));
    if (whole > bytes.len) return null;
    rest.* = bytes[whole..];
    return bytes[0..whole];
}

/// Any index of a message. The proof takes each one, so a fact about this one holds for all.
var index: usize = 0;

/// The bytes of the message at the front of `stream`, with its header.
fn whole_len(stream: []const u8) usize {
    return header_len + @as(usize, std.mem.readInt(u16, stream[0..header_len], .big));
}

/// Whether the scanner holds the first bytes of `stream`, and they are no whole message. The
/// stream starts at the message that the scanner is in, since no byte before it matters.
fn agrees(scanner: *const Scanner, stream: []const u8) bool {
    if (scanner.have > stream.len or scanner.have >= message_len_max) return false;
    if (index < scanner.have and scanner.buffer[index] != stream[index]) return false;
    inline for (0..header_len) |byte| {
        if (byte < scanner.have and scanner.buffer[byte] != stream[byte]) return false;
    }
    return scanner.have < header_len or scanner.have < whole_len(stream);
}

/// The most bytes of a stream in the proofs.
const stream_len_max = 64;

/// Before the first read, the scanner agrees with each stream.
pub fn proof_an_empty_scanner_agrees() void {
    var storage: [stream_len_max]u8 = undefined;
    const scanner: Scanner = .{};
    index = sapo.any(usize);
    sapo.assert(agrees(&scanner, sapo.any_slice(u8, &storage)), "the scanner holds nothing");
}

/// One call gives the message at the front of the stream, or takes the whole read. Then the
/// scanner agrees with the rest of the stream. The read ends anywhere.
pub fn proof_next_gives_the_message_of_the_stream() void {
    var storage: [stream_len_max]u8 = undefined;
    const stream: []const u8 = sapo.any_slice(u8, &storage);
    index = sapo.any(usize);
    var scanner: Scanner = .{ .buffer = sapo.any([message_len_max]u8), .have = sapo.any(usize) };
    sapo.assume(agrees(&scanner, stream));
    const held = scanner.have;
    const end = sapo.any(usize);
    sapo.assume(held <= end and end <= stream.len);
    var rest = stream[held..end];
    const message = scanner.next(&rest) catch {
        return sapo.assert(whole_len(stream) > message_len_max, "only a long message is refused");
    } orelse {
        sapo.assert(rest.len == 0 and scanner.have == end, "the scanner took the whole read");
        return sapo.assert(agrees(&scanner, stream), "it holds the start of the message");
    };
    const whole = whole_len(stream);
    sapo.assert(message.len == whole, "the message has its own length");
    if (index < whole) sapo.assert(message[index] == stream[index], "each byte is the stream's");
    sapo.assert(rest.ptr == stream.ptr + whole and rest.len == end - whole, "the rest starts after the message");
    sapo.assert(agrees(&scanner, stream[whole..]), "the scanner is ready for the next message");
    sapo.cover(held == 1 and rest.len > 0, "a read ended in the header, and this one holds more");
}

/// Two reads of a stream of one message.
pub fn proof_next_slip() void {
    var storage: [4]u8 = undefined;
    const stream: []const u8 = sapo.any_slice(u8, &storage);
    const split = sapo.any(usize);
    sapo.assume(split <= stream.len and stream.len >= header_len and whole_len(stream) == stream.len);
    var first = stream[0..split];
    var second = stream[split..];
    const message = next_slip(&first) orelse next_slip(&second);
    sapo.assert(message != null and message.?.len == stream.len, "one of the reads gives the message");
}

pub const proof_next_slip_options: sapo.Options = .{ .should_fail = true };
