//! Records in a stream of bytes, for the proofs of `loop_by_path.zig`. A record is a byte that
//! holds its length, then that many bytes. A read can end at any byte.

const std = @import("std");

pub const Scanner = struct {
    /// The bytes of the record that the next read brings.
    left: u8 = 0,

    /// Gives `on_piece` each piece of a record in `bytes`. A record that two reads split arrives in
    /// two pieces.
    pub fn consume(
        scanner: *Scanner,
        bytes: []const u8,
        context: anytype,
        comptime on_piece: fn (@TypeOf(context), []const u8) void,
    ) void {
        var at: usize = 0;
        while (at < bytes.len) {
            if (scanner.left == 0) {
                scanner.left = bytes[at];
                at += 1;
                continue;
            }
            const taken: u8 = @intCast(@min(scanner.left, bytes.len - at));
            on_piece(context, bytes[at..][0..taken]);
            scanner.left -= taken;
            at += taken;
        }
    }

    /// The same loop with a slip: it takes the whole record, also when the read ends inside it.
    pub fn consume_slip(
        scanner: *Scanner,
        bytes: []const u8,
        context: anytype,
        comptime on_piece: fn (@TypeOf(context), []const u8) void,
    ) void {
        var at: usize = 0;
        while (at < bytes.len) {
            scanner.left = bytes[at];
            at += 1;
            on_piece(context, bytes[at..][0..scanner.left]);
            at += scanner.left;
        }
    }
};

/// The text of a record without the spaces at its end.
pub fn trimmed(record: []const u8) []const u8 {
    const text = record[0..text_len(record)];
    std.debug.assert(text.len == 0 or text[text.len - 1] != ' ');
    return text;
}

/// The bytes of `record` up to its last byte that is not a space. Only `trimmed` calls it.
fn text_len(record: []const u8) usize {
    var len = record.len;
    while (len > 0 and record[len - 1] == ' ') len -= 1;
    return len;
}
