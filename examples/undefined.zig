//! Reads of undefined memory (decision 58). Zig writes the byte 0xaa into memory that a program
//! sets to `undefined`, so a read of that memory gives a value and no safety check fails. With
//! `.undefined_reads`, each byte that `undefined` writes carries a mark. A store clears the mark,
//! and a copy moves it, through a return and an argument too. A read of a value whose bytes carry
//! a mark fails `[undefined]`.

const sapo = @import("sapo");

/// The header of a message: its kind, and the length that a message of `kind_sized` gives.
const Header = struct {
    kind: u8,
    length: u16,
};

const kind_sized = 1;
/// The bytes of a header in a message: the kind, then the length, most significant byte first.
const header_len = 3;

/// The slip: a message of another kind leaves `length` undefined.
fn parse_header_slip(bytes: [header_len]u8) Header {
    var header: Header = undefined;
    header.kind = bytes[0];
    if (header.kind == kind_sized) header.length = @as(u16, bytes[1]) << 8 | bytes[2];
    return header;
}

/// The fix: each field takes a value on each path.
fn parse_header(bytes: [header_len]u8) Header {
    var header: Header = .{ .kind = bytes[0], .length = 0 };
    if (header.kind == kind_sized) header.length = @as(u16, bytes[1]) << 8 | bytes[2];
    return header;
}

/// The bytes of the message that `header` starts.
fn message_len(header: Header) u32 {
    return header_len + @as(u32, header.length);
}

/// The marks of `length` cross the return of the parse and the argument of `message_len`. A
/// header of another kind fails at the read in `message_len`.
pub fn proof_header_slip_reads_undefined() void {
    const header = parse_header_slip(sapo.any([header_len]u8));
    sapo.assert(message_len(header) >= header_len, "a message holds its header");
}

pub const proof_header_slip_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

pub fn proof_header_reads_defined() void {
    const header = parse_header(sapo.any([header_len]u8));
    sapo.assert(message_len(header) >= header_len, "a message holds its header");
}

pub const proof_header_reads_defined_options: sapo.Options = .{ .undefined_reads = true };

/// The most bytes that `copied_byte` keeps.
const buffer_len = 8;

/// Copies the first `len` bytes of `source` into a buffer, and gives the byte at `index`.
fn copied_byte(source: []const u8, len: usize, index: usize) u8 {
    var buffer: [buffer_len]u8 = undefined;
    @memcpy(buffer[0..len], source[0..len]);
    return buffer[index];
}

/// An index past the copy reads a byte that `undefined` wrote.
pub fn proof_copy_reads_past_the_copy() void {
    const source = sapo.any([buffer_len]u8);
    const len = sapo.any(usize);
    sapo.assume(len <= buffer_len);
    const index = sapo.any(usize);
    sapo.assume(index < buffer_len);
    _ = copied_byte(&source, len, index);
}

pub const proof_copy_reads_past_the_copy_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

pub fn proof_copy_reads_the_copy() void {
    const source = sapo.any([buffer_len]u8);
    const len = sapo.any(usize);
    sapo.assume(len <= buffer_len);
    const index = sapo.any(usize);
    sapo.assume(index < len);
    _ = copied_byte(&source, len, index);
}

pub const proof_copy_reads_the_copy_options: sapo.Options = .{ .undefined_reads = true };
