//! Proofs of a line that `std.Io.Writer` formats (decision 55). Zig writes the digits of a number
//! at places that depend on its value, and `writeAll` copies them. As one formula of every path,
//! these copies run CBMC out of memory. So each proof checks each path apart with `.paths`.

const std = @import("std");
const sapo = @import("sapo");

const name = "content-length: ";
const line_end = "\r\n";

/// The room of the line: its name, the digits of the largest u16, and its end.
const line_len_max = name.len + 5 + line_end.len;

/// Writes the header line of a body of `len` bytes into `buffer`.
fn content_length(buffer: *[line_len_max]u8, len: u16) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    writer.print(name ++ "{d}" ++ line_end, .{len}) catch unreachable;
    return writer.buffered();
}

/// The slip: a room of four digits, which a length of 10000 or more does not fit.
fn content_length_short(buffer: *[name.len + 4 + line_end.len]u8, len: u16) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    writer.print(name ++ "{d}" ++ line_end, .{len}) catch unreachable;
    return writer.buffered();
}

pub const proof_content_length_options: sapo.Options = .{
    .unwind = 7,
    .paths = true,
};
pub fn proof_content_length() void {
    var buffer: [line_len_max]u8 = undefined;
    const len = sapo.any(u16);
    const line = content_length(&buffer, len);
    sapo.assert(line.len > name.len + line_end.len, "the line holds a digit");
    sapo.assert(std.mem.eql(u8, line[0..name.len], name), "the line starts with its name");
    sapo.assert(std.mem.eql(u8, line[line.len - line_end.len ..], line_end), "the line ends with CRLF");
    // The digits give the length. A check of each digit adds no path, where a branch would.
    var value: u32 = 0;
    for (line[name.len .. line.len - line_end.len]) |digit| {
        sapo.assert(digit -% '0' < 10, "each byte between is a digit");
        value = value * 10 + (digit -% '0');
    }
    sapo.assert(value == len, "the digits give the length");
}

pub const proof_content_length_short_options: sapo.Options = .{
    .unwind = 7,
    .paths = true,
    .should_fail = true,
};
pub fn proof_content_length_short() void {
    var buffer: [name.len + 4 + line_end.len]u8 = undefined;
    _ = content_length_short(&buffer, sapo.any(u16));
}

test "replay proof_content_length_short" {
    sapo.replay(proof_content_length_short, &.{10000});
}
