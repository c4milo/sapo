//! Proofs of two functions of Zig 0.16.0's `std.unicode`. A proof calls a function of `std` as it
//! calls the code of a project, and `zig build examples` runs both proofs.

const std = @import("std");
const sapo = @import("sapo");

/// A byte alone is UTF-8 exactly when it is an ASCII byte (RFC 3629 §3). The check reads a table
/// of 256 bytes, which CBMC 6.11.0 misread before the driver wrote its escapes again (design §7).
pub fn proof_one_byte_is_utf8_when_it_is_ascii() void {
    const byte = sapo.any(u8);
    sapo.assert(std.unicode.utf8ValidateSlice(&.{byte}) == (byte < 0x80), "a byte alone is UTF-8 when it is ASCII");
}

/// `calcUtf16LeLen` slices past the end of a text whose last sequence is cut short: in Zig 0.16.0,
/// `calcUtf16LeLen("\xc4")` stops with an index out of bounds, and does not return an error.
pub fn proof_utf16_length_of_a_cut_text_fails() void {
    var storage: [2]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    _ = std.unicode.calcUtf16LeLen(text) catch return;
}

pub const proof_utf16_length_of_a_cut_text_fails_options: sapo.Options = .{ .unwind = 4, .should_fail = true };
