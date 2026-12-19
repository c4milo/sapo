//! A module whose types state how sapo makes their values (decision 32). `Range` states its rule.
//! `Reader` holds a slice, so it also makes its values. Two functions have a slip.

const sapo = @import("sapo");

/// A range of indexes, from `low` to `high`. Its low end is at most its high end.
pub const Range = struct {
    low: u32,
    high: u32,

    pub fn sapo_invariant(range: Range) bool {
        return range.low <= range.high;
    }
};

/// The count of indexes in the range. The rule keeps the subtraction from an overflow.
pub fn width(range: Range) u32 {
    return range.high - range.low;
}

/// The range from `a` to `b`, in either order.
pub fn between(a: u32, b: u32) Range {
    return .{ .low = @min(a, b), .high = @max(a, b) };
}

/// Narrows the range by `amount` at each end. The slip: the low end can pass the high end.
pub fn narrow(range: *Range, amount: u32) void {
    range.low +|= amount;
    range.high -|= amount;
}

/// A reader of bytes. Its index is at most the count of its bytes.
pub const Reader = struct {
    bytes: []const u8,
    index: usize,

    /// A reader of up to 4 bytes, on memory that no other reader shares.
    pub fn sapo_any() Reader {
        return .{ .bytes = sapo.any_new_slice(u8, 4), .index = sapo.any(usize) };
    }

    pub fn sapo_invariant(reader: Reader) bool {
        return reader.index <= reader.bytes.len;
    }
};

/// The next byte, or null at the end.
pub fn next(reader: *Reader) ?u8 {
    if (reader.index == reader.bytes.len) return null;
    defer reader.index += 1;
    return reader.bytes[reader.index];
}

/// The count of bytes that the reader has not read. The rule keeps the subtraction from an
/// overflow.
pub fn remaining(reader: Reader) usize {
    return reader.bytes.len - reader.index;
}

/// Skips `count` bytes. The slip: it does not stop at the end.
pub fn skip(reader: *Reader, count: usize) void {
    reader.index +|= count;
}
