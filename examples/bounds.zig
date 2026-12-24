//! Range checks on an offset and a length that come from untrusted input, as a parser of a
//! network frame or a file format reads them. The classic check `offset + len <= total`
//! overflows. In Zig the addition halts the program. With a wrapping addition, as C writes it, the
//! check accepts a range past the end of the buffer.
//!
//! The technique: compare the check with a reference that computes in a wider type. A `u128`
//! holds the sum of two `usize` values, so the reference cannot overflow.

const std = @import("std");
const sapo = @import("sapo");

/// The classic check. `offset + len` overflows for a large offset or length.
fn range_fits_naive(offset: usize, len: usize, total: usize) bool {
    return offset + len <= total;
}

/// The classic check with a wrapping addition, as C writes it.
fn range_fits_wrapping(offset: usize, len: usize, total: usize) bool {
    return offset +% len <= total;
}

/// The check that cannot overflow: `total - len` runs only when `len <= total`.
fn range_fits(offset: usize, len: usize, total: usize) bool {
    return len <= total and offset <= total - len;
}

/// What each check must give: the sum in a type that holds it.
fn range_fits_reference(offset: usize, len: usize, total: usize) bool {
    return @as(u128, offset) + len <= total;
}

/// The `len` bytes at `offset` in `bytes`, or null when the range does not fit.
fn sub_slice(bytes: []const u8, offset: usize, len: usize) ?[]const u8 {
    if (!range_fits(offset, len, bytes.len)) return null;
    return bytes[offset..][0..len];
}

/// The bytes of one record of the table. The size is fixed: the input names the count of records.
const record_bytes = 24;

/// The bytes of a table: a header, then `count` records. Null when the total does not fit in a
/// `u32`, so the caller refuses the input before it reserves any memory.
fn table_bytes(header: u32, count: u32) ?u32 {
    const records = std.math.mul(u32, count, record_bytes) catch return null;
    return std.math.add(u32, header, records) catch return null;
}

/// The same total with each operation in a `u32`, as C writes it: a large count wraps the total to
/// a small number, and the caller reserves too little memory.
fn table_bytes_wrapping(header: u32, count: u32) u32 {
    return header +% count *% record_bytes;
}

/// The naive check halts on an overflow: Sapo finds it with no assertion in the proof.
pub fn proof_range_fits_naive_overflows() void {
    _ = range_fits_naive(sapo.any(usize), sapo.any(usize), sapo.any(usize));
}

pub const proof_range_fits_naive_overflows_options: sapo.Options = .{ .should_fail = true };

/// The wrapping check does not halt, but it accepts an offset of `maxInt(usize)` and a length of
/// 1, which wrap to 0.
pub fn proof_range_fits_wrapping_accepts_past_the_end() void {
    const offset = sapo.any(usize);
    const len = sapo.any(usize);
    const total = sapo.any(usize);
    const fits = range_fits_wrapping(offset, len, total);
    sapo.assert(fits == range_fits_reference(offset, len, total), "the check agrees with the wide sum");
}

pub const proof_range_fits_wrapping_accepts_past_the_end_options: sapo.Options = .{ .should_fail = true };

/// The safe check gives the same answer as the wide sum, for each offset, length and total.
pub fn proof_range_fits_matches_the_wide_sum() void {
    const offset = sapo.any(usize);
    const len = sapo.any(usize);
    const total = sapo.any(usize);
    const fits = range_fits(offset, len, total);
    sapo.assert(fits == range_fits_reference(offset, len, total), "the check agrees with the wide sum");
    sapo.cover(fits and len > 0 and offset + len == total, "a range can end at the last byte");
}

/// `sub_slice` stays inside `bytes` for each offset and length. Each slice operation is a Zig
/// safety check, so this proof needs no assertion to show that no index goes past the end.
pub fn proof_sub_slice_stays_in_bounds() void {
    var storage: [8]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    const offset = sapo.any(usize);
    const len = sapo.any(usize);
    if (sub_slice(bytes, offset, len)) |part| {
        sapo.assert(part.len == len, "the part has the length that the input asks for");
        sapo.cover(len > 0, "a part can hold bytes");
    } else {
        sapo.cover(offset < bytes.len, "an offset inside the bytes can still give no part");
    }
}

/// The checked total agrees with the total in a `u64` wherever that total fits in a `u32`, and
/// gives null everywhere else.
pub fn proof_table_bytes_matches_the_wide_total() void {
    const header = sapo.any(u32);
    const count = sapo.any(u32);
    const wide = @as(u64, header) + @as(u64, count) * record_bytes;
    if (table_bytes(header, count)) |total| {
        sapo.assert(total == wide, "the total is the sum of the header and the records");
    } else {
        sapo.assert(wide > std.math.maxInt(u32), "a null total does not fit in a u32");
    }
}

/// The wrapping total can be smaller than the records that the input names.
pub fn proof_table_bytes_wrapping_is_too_small() void {
    const header = sapo.any(u32);
    const count = sapo.any(u32);
    const wide = @as(u64, header) + @as(u64, count) * record_bytes;
    sapo.assert(table_bytes_wrapping(header, count) == wide, "the total holds each record");
}

pub const proof_table_bytes_wrapping_is_too_small_options: sapo.Options = .{ .should_fail = true };
