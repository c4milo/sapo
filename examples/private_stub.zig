//! A stub of a private function of another file (decision 49). `line_len` of
//! `private_stub_lines.zig` is private, so no proof here can name it in Zig. `sapo.stub_private`
//! names it by its path: the path of its file inside its module, with dots, then its name.

const sapo = @import("sapo");
const lines = @import("private_stub_lines.zig");

/// The longest text of the proofs. The stub holds no loop, so the proofs need no `.unwind`.
const text_len_max = 64;

/// Any count that `line_len` can give: at most the length of the text, and at most `width_max`.
fn line_len_bounded(text: []const u8, width_max: usize) usize {
    const len = sapo.any(usize);
    sapo.assume(len <= text.len and len <= width_max);
    return len;
}

const line_len_stub = sapo.stub_private("private_stub_lines.line_len", line_len_bounded);

/// `rest` gives a part of the text for each text of up to 64 bytes and each width.
pub fn proof_rest_fits() void {
    var storage: [text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    const after = lines.rest(text, sapo.any(usize));
    sapo.assert(after.len <= text.len, "the rest is a part of the text");
    sapo.cover(after.len + 1 < text.len, "a line and its newline can come before the rest");
}

pub const proof_rest_fits_options: sapo.Options = .{ .stubs = &.{line_len_stub} };

/// `rest_slip` reads past the text when no `\n` ends the line.
pub fn proof_rest_slip_skips_a_missing_newline() void {
    var storage: [text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    _ = lines.rest_slip(text, sapo.any(usize));
}

pub const proof_rest_slip_skips_a_missing_newline_options: sapo.Options = .{
    .stubs = &.{line_len_stub},
    .should_fail = true,
};
