//! Reads of undefined memory (decision 58). Zig writes the byte 0xaa into memory that a program
//! sets to `undefined`, so a read of that memory gives a value and no safety check fails. With
//! `.undefined_reads`, a read of a byte that `undefined` wrote fails `[undefined]`. A store gives
//! the byte a value. A copy of the byte is undefined too, and so is a byte that crosses a return
//! or an argument.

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

/// The undefined `length` crosses the return of the parse and the argument of `message_len`. A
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

/// A literal that sets one field to `undefined`, and the next field to a value.
fn header_of(kind: u8) Header {
    return .{ .kind = kind, .length = undefined };
}

pub fn proof_literal_field_reads_undefined() void {
    const header = header_of(sapo.any(u8));
    sapo.cover(header.kind == kind_sized, "the kind of the literal has a value");
    _ = message_len(header);
}

pub const proof_literal_field_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// The last header that the program parsed.
var last_header: Header = .{ .kind = 0, .length = undefined };

pub fn proof_global_reads_undefined() void {
    if (sapo.any(bool)) last_header = parse_header(sapo.any([header_len]u8));
    _ = message_len(last_header);
}

pub const proof_global_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// The kinds of `count` headers, in memory that the caller frees. The slip: a count of more than
/// one leaves the last kind undefined.
fn new_kinds(count: usize, kind: u8) ![]u8 {
    const kinds = try sapo.allocator.alloc(u8, count);
    @memset(kinds[0..@max(1, count - 1)], kind);
    return kinds;
}

pub fn proof_allocated_kind_reads_undefined() void {
    const count = sapo.any(usize);
    sapo.assume(count > 0 and count <= buffer_len);
    const kinds = new_kinds(count, kind_sized) catch return;
    defer sapo.allocator.free(kinds);
    sapo.assert(kinds[0] == kind_sized, "the first kind has a value");
    sapo.cover(kinds[count - 1] == kind_sized, "the last kind has a value");
}

pub const proof_allocated_kind_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// Moves the first half of a buffer to its end, over bytes that `undefined` wrote.
pub fn proof_moved_half_reads_defined() void {
    var buffer: [buffer_len]u8 = undefined;
    const half = buffer_len / 2;
    const moved = sapo.any(u8);
    buffer[0..half].* = @splat(moved);
    const offset = sapo.any(usize);
    sapo.assume(offset <= half);
    @memmove(buffer[offset..][0..half], buffer[0..half]);
    const index = sapo.any(usize);
    sapo.assume(index < offset + half);
    sapo.assert(buffer[index] == moved, "each byte up to the end of the move has the value");
}

pub const proof_moved_half_reads_defined_options: sapo.Options = .{ .undefined_reads = true };

/// The length of a header that has one.
fn sized_length(header: Header) ?u16 {
    return if (header.kind == kind_sized) header.length else null;
}

/// The payload of a null is undefined, and a comparison of two optionals does not read it.
pub fn proof_compared_optionals_read_defined() void {
    const header = parse_header(sapo.any([header_len]u8));
    const other = parse_header(sapo.any([header_len]u8));
    sapo.cover(sized_length(header) == sized_length(other), "two headers can have one length");
}

pub const proof_compared_optionals_read_defined_options: sapo.Options = .{ .undefined_reads = true };

/// The second header can leave its length undefined, whatever the first one holds.
pub fn proof_second_header_reads_undefined() void {
    var headers: [2]Header = undefined;
    headers[1] = parse_header_slip(sapo.any([header_len]u8));
    headers[0] = parse_header_slip(sapo.any([header_len]u8));
    sapo.assert(message_len(headers[1]) >= header_len, "a message holds its header");
}

pub const proof_second_header_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// A field that takes `undefined` leaves the value of the field beside it.
pub fn proof_field_beside_reads_defined() void {
    var header = parse_header(sapo.any([header_len]u8));
    header.kind = kind_sized;
    header.length = undefined;
    sapo.assert(header.kind == kind_sized, "the kind keeps its value");
}

pub const proof_field_beside_reads_defined_options: sapo.Options = .{ .undefined_reads = true };

/// A header that waits for its length.
const unread_header: Header = .{ .kind = kind_sized, .length = undefined };

/// A constant gives a value to a field that was undefined, and leaves the field beside it.
pub fn proof_constant_over_undefined_reads_defined() void {
    var header: Header = undefined;
    header = unread_header;
    sapo.assert(header.kind == kind_sized, "the kind of the constant has a value");
}

pub const proof_constant_over_undefined_reads_defined_options: sapo.Options = .{ .undefined_reads = true };

/// The length of the body of a message of each kind. The slip: the last kind has no length.
const body_lens = [_]u16{ 0, 4, undefined };

pub fn proof_table_reads_undefined() void {
    const kind = sapo.any(usize);
    sapo.assume(kind < body_lens.len);
    sapo.cover(body_lens[kind] == 4, "a kind has a body of four bytes");
}

pub const proof_table_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// The element of `lens` at `kind`, read through the slice.
noinline fn len_at(lens: []const u16, kind: usize) u16 {
    return lens[kind];
}

pub fn proof_table_slice_reads_undefined() void {
    const kind = sapo.any(usize);
    sapo.assume(kind < body_lens.len);
    sapo.cover(len_at(&body_lens, kind) == 4, "a kind has a body of four bytes");
}

pub const proof_table_slice_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

pub fn proof_table_reads_defined() void {
    const kind = sapo.any(usize);
    sapo.assume(kind < body_lens.len - 1);
    sapo.assert(body_lens[kind] == len_at(&body_lens, kind), "both reads give the length of the kind");
}

pub const proof_table_reads_defined_options: sapo.Options = .{ .undefined_reads = true };

/// The lengths of the first `count` messages, each one `header_len` until its header arrives, and
/// the length at `index`. The C backend writes a `@memset` of `u16` as a loop.
fn first_len(count: usize, index: usize) u16 {
    var lens: [buffer_len]u16 = undefined;
    @memset(lens[0..count], header_len);
    return lens[index];
}

pub fn proof_filled_lens_read_defined() void {
    const count = sapo.any(usize);
    sapo.assume(count <= buffer_len);
    const index = sapo.any(usize);
    sapo.assume(index < count);
    sapo.assert(first_len(count, index) == header_len, "each message takes the length of a header");
}

pub const proof_filled_lens_read_defined_options: sapo.Options = .{ .undefined_reads = true, .unwind = buffer_len + 1 };

/// An index past the lengths that the `@memset` wrote reads one that `undefined` wrote.
pub fn proof_filled_lens_read_past_the_fill() void {
    const count = sapo.any(usize);
    sapo.assume(count <= buffer_len);
    const index = sapo.any(usize);
    sapo.assume(index < buffer_len);
    _ = first_len(count, index);
}

pub const proof_filled_lens_read_past_the_fill_options: sapo.Options = .{ .undefined_reads = true, .unwind = buffer_len + 1, .should_fail = true };

/// A comparison of an optional with a constant reads the payload only when the optional has one.
pub fn proof_optional_compares_with_a_constant() void {
    const header = parse_header(sapo.any([header_len]u8));
    const has_no_body = sized_length(header) == 0;
    sapo.assert(!has_no_body or message_len(header) == header_len, "such a message is its header alone");
}

pub const proof_optional_compares_with_a_constant_options: sapo.Options = .{ .undefined_reads = true };

/// A slot for a limit at any address of a buffer, so its alignment is 1 and not 4.
const LimitSlot = *align(1) ?u32;

/// The limit in `slot`, or 0 when the slot holds null.
fn limit_of(slot: *align(1) const ?u32) u32 {
    return if (slot.*) |*limit| limit.* else 0;
}

/// The slip: the slot takes a value only when the message has a limit.
pub fn proof_unaligned_slot_reads_undefined() void {
    var buffer: [@sizeOf(?u32) + 1]u8 = undefined;
    const slot: LimitSlot = @ptrCast(buffer[1..]);
    if (sapo.any(bool)) slot.* = sapo.any(u32);
    _ = limit_of(slot);
}

pub const proof_unaligned_slot_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// The slip: the constant says that the slot has a limit, and leaves the limit undefined.
pub fn proof_unaligned_constant_reads_undefined() void {
    var buffer: [@sizeOf(?u32) + 1]u8 = undefined;
    const slot: LimitSlot = @ptrCast(buffer[1..]);
    slot.* = @as(u32, undefined);
    _ = limit_of(slot);
}

pub const proof_unaligned_constant_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };

/// The fix: the slot holds null until the message gives a limit. The payload of a null is undefined,
/// and no read reaches it.
pub fn proof_unaligned_slot_reads_defined() void {
    var buffer: [@sizeOf(?u32) + 1]u8 = undefined;
    const slot: LimitSlot = @ptrCast(buffer[1..]);
    slot.* = null;
    const limit = sapo.any(u32);
    const has_limit = sapo.any(bool);
    if (has_limit) slot.* = limit;
    sapo.assert(limit_of(slot) == if (has_limit) limit else 0, "the slot gives the limit of the message");
}

pub const proof_unaligned_slot_reads_defined_options: sapo.Options = .{ .undefined_reads = true };

/// A limit and its unit.
const Limit = struct { value: u32, unit: u8 };

fn is_high(limit: *const Limit) bool {
    return limit.value > 100;
}

/// The slip: no store gives `limit.value` a value, so the `value` of the copy is undefined too.
/// `limit` has the alignment of a cache line.
pub fn proof_copy_of_aligned_limit_reads_undefined() void {
    var limit: Limit align(64) = .{ .value = undefined, .unit = 1 };
    limit.unit = sapo.any(u8);
    const copy = limit;
    _ = is_high(&copy);
}

pub const proof_copy_of_aligned_limit_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };
