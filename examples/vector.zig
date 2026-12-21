//! Proofs of code on `@Vector` (decision 53). `sapo.any_slice` fills each byte of its storage,
//! whatever `.unwind` says, so `.unwind` bounds the loops of the code alone. Each operation on a
//! vector is a loop over its lanes in the C that CBMC reads, so a proof that reaches one sets
//! `.unwind` to the count of lanes plus one: here 17, for a scan of 128 bytes in chunks of 16.

const std = @import("std");
const sapo = @import("sapo");

/// The bytes that one step of the scan compares.
const chunk_len = 16;
const Chunk = @Vector(chunk_len, u8);

/// The bytes at the front of `octets` before the first CR or LF. It compares `chunk_len` bytes at
/// once while that many remain, then one at a time.
fn line_len(octets: []const u8) usize {
    const carriage_returns: Chunk = @splat('\r');
    const line_feeds: Chunk = @splat('\n');
    var at: usize = 0;
    while (at + chunk_len <= octets.len) : (at += chunk_len) {
        const chunk: Chunk = octets[at..][0..chunk_len].*;
        const ends = (chunk == carriage_returns) | (chunk == line_feeds);
        if (std.simd.firstTrue(ends)) |first| return at + first;
    }
    for (octets[at..]) |octet| {
        if (octet == '\r' or octet == '\n') break;
        at += 1;
    }
    return at;
}

/// `line_len` with a slip: it compares a whole chunk while any byte remains, so its last step can
/// read past the end of `octets`.
fn line_len_slip(octets: []const u8) usize {
    const carriage_returns: Chunk = @splat('\r');
    const line_feeds: Chunk = @splat('\n');
    var at: usize = 0;
    while (at < octets.len) : (at += chunk_len) {
        const chunk: Chunk = octets[at..][0..chunk_len].*;
        const ends = (chunk == carriage_returns) | (chunk == line_feeds);
        if (std.simd.firstTrue(ends)) |first| return @min(at + first, octets.len);
    }
    return octets.len;
}

/// The longest input of the proofs.
const input_len_max = 128;

/// `line_len` gives the length of the first line: no CR or LF before it, and one at it or the end
/// of the input.
pub fn proof_line_len_finds_the_first_end() void {
    var storage: [input_len_max]u8 = undefined;
    const octets = sapo.any_slice(u8, &storage);
    const len = line_len(octets);
    sapo.assert(len <= octets.len, "the line is inside the input");
    if (len < octets.len) sapo.assert(octets[len] == '\r' or octets[len] == '\n', "the line ends at an end");
    // Any place before the end of the line, so one assert covers each place.
    const place = sapo.any(usize);
    sapo.assume(place < len);
    sapo.assert(octets[place] != '\r' and octets[place] != '\n', "no end comes before the end of the line");
}

pub const proof_line_len_finds_the_first_end_options: sapo.Options = .{ .unwind = chunk_len + 1 };

/// `line_len_slip` reads past the end of an input whose length is not a whole count of chunks.
pub fn proof_line_len_slip_reads_past_the_end() void {
    var storage: [input_len_max]u8 = undefined;
    _ = line_len_slip(sapo.any_slice(u8, &storage));
}

pub const proof_line_len_slip_reads_past_the_end_options: sapo.Options = .{ .unwind = chunk_len + 1, .should_fail = true };

/// An `.unwind` of the count of lanes cuts the loop of a vector operation, which fails at
/// `[unwind]`.
pub fn proof_line_len_needs_a_pass_past_the_lanes() void {
    var storage: [input_len_max]u8 = undefined;
    _ = line_len(sapo.any_slice(u8, &storage));
}

pub const proof_line_len_needs_a_pass_past_the_lanes_options: sapo.Options = .{ .unwind = chunk_len, .should_fail = true };
