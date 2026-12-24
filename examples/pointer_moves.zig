//! A slice that moves on one of two paths (decision 74). `skip` moves the slice, or returns an error
//! and leaves it. CBMC 6.11.0 alone loses a write through such a slice, and Sapo's C avoids that.

const sapo = @import("sapo");

const header_len = 4;

fn skip(rest: *[]u8) error{NoSpace}!void {
    if (rest.len < header_len) return error.NoSpace;
    rest.* = rest.*[header_len..];
}

/// Writes a byte after the header, and gives false when the slice has no place for it.
fn write_after_header(bytes: []u8, value: u8) bool {
    var rest = bytes;
    skip(&rest) catch return false;
    if (rest.len == 0) return false;
    rest[0] = value;
    return true;
}

pub fn proof_the_write_is_after_the_header() void {
    var storage: [8]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    const value = sapo.any(u8);
    const first = if (bytes.len > 0) bytes[0] else 0;
    if (!write_after_header(bytes, value)) return sapo.assert(bytes.len <= header_len, "only a short slice is refused");
    sapo.assert(bytes[header_len] == value, "the byte after the header has the value");
    sapo.assert(bytes[0] == first, "the header stays");
}

/// The slip: the byte after the header does change. Under CBMC 6.11.0 alone, this proof passed.
pub fn proof_the_write_changes_nothing_slip() void {
    var storage: [8]u8 = @splat(0);
    const bytes = storage[0..sapo.any(u3)];
    if (!write_after_header(bytes, 1)) return;
    sapo.assert(bytes[header_len] == 0, "the byte after the header stays");
}

pub const proof_the_write_changes_nothing_slip_options: sapo.Options = .{ .should_fail = true };

/// The end of the text without its spaces, read through a pointer that moves back.
fn trimmed_len(text: []const u8) usize {
    var end: [*]const u8 = text.ptr + text.len;
    var len = text.len;
    while (len > 0 and (end - 1)[0] == ' ') : (len -= 1) end -= 1;
    return len;
}

pub fn proof_trimmed_text_ends_in_no_space() void {
    var storage: [8]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    const len = trimmed_len(text);
    if (len > 0) sapo.assert(text[len - 1] != ' ', "the last byte is no space");
    if (len < text.len) sapo.assert(text[len] == ' ', "a space comes after it");
}

pub const proof_trimmed_text_ends_in_no_space_options: sapo.Options = .{ .unwind = 9 };
