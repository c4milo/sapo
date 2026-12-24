//! A `for` loop with an invariant (decision 72), in a writer of quoted text. `sapo.passes` gives the
//! invariant the passes that the loop finished, so one proof covers each count of passes at once.

const sapo = @import("sapo");

/// Writes `text` with two quotes for each one, and returns the bytes it wrote. `output` holds two
/// bytes at least for each byte of `text`.
pub fn escape(output: []u8, text: []const u8) []const u8 {
    var len: usize = 0;
    for (text) |byte| {
        if (byte == '\'') {
            output[len] = '\'';
            len += 1;
        }
        output[len] = byte;
        len += 1;
    }
    return output[0..len];
}

/// Holds before each pass: each byte of the text gave one byte or two.
fn escape_holds(passes: usize, len: usize, text: []const u8) bool {
    return passes <= text.len and passes <= len and len <= 2 * passes;
}

const escape_invariant = sapo.loop_invariant(escape, escape_holds, .{
    .values = &.{ sapo.passes, "len", "text" },
    .modifies = &.{"output"},
});

/// The most bytes of a text in the proofs.
const text_len_max = 1024;

/// Each write is in the output, for each text of up to 1,024 bytes.
pub fn proof_escape_fits_in_two_bytes_each() void {
    var text_storage: [text_len_max]u8 = undefined;
    var output: [2 * text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &text_storage);
    const escaped = escape(output[0 .. 2 * text.len], text);
    sapo.assert(escaped.len >= text.len, "no byte of the text is lost");
}

pub const proof_escape_fits_in_two_bytes_each_options: sapo.Options = .{ .loop_invariants = &.{escape_invariant} };

/// An output of one byte less is too short for a text of quotes alone.
pub fn proof_escape_needs_two_bytes_each_fails() void {
    var text_storage: [text_len_max]u8 = undefined;
    var output: [2 * text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &text_storage);
    sapo.assume(text.len > 0);
    _ = escape(output[0 .. 2 * text.len - 1], text);
}

pub const proof_escape_needs_two_bytes_each_fails_options: sapo.Options = .{
    .should_fail = true,
    .loop_invariants = &.{escape_invariant},
};
