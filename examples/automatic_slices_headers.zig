//! A module whose functions take values that hold slices, as the headers of a request, which
//! `sapo.automatic` proves (decision 62). Two functions have a slip.

const std = @import("std");

/// A header holds two strings, so `[]const Header` is a slice of structs of slices.
pub const Header = struct { name: []const u8, value: []const u8 };

/// The value of the first header with the name `name`, in any case, or null.
pub fn find(headers: []const Header, name: []const u8) ?[]const u8 {
    for (headers) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, name)) return header.value;
    }
    return null;
}

/// How many headers have a name that starts with a colon. The slip: a name can be empty.
pub fn pseudo_count(headers: []const Header) usize {
    var count: usize = 0;
    for (headers) |header| {
        if (header.name[0] == ':') count += 1;
    }
    return count;
}

/// Whether a request with the header `origin`, or with none, may take a resource that `permitted`
/// may read.
pub fn is_permitted(origin: ?[]const u8, permitted: []const []const u8) bool {
    const given = origin orelse return true;
    for (permitted) |one| {
        if (std.ascii.eqlIgnoreCase(one, given)) return true;
    }
    return false;
}

/// A reader of bytes that it does not own. The rule needs no `sapo_any`: a set makes the bytes.
pub const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    pub fn sapo_invariant(reader: Reader) bool {
        return reader.at <= reader.bytes.len;
    }

    /// The next byte, or null at the end.
    pub fn next(reader: *Reader) ?u8 {
        if (reader.at == reader.bytes.len) return null;
        defer reader.at += 1;
        return reader.bytes[reader.at];
    }

    /// The next `len` bytes, or null when fewer are left. The slip: the sum can overflow.
    pub fn take(reader: *Reader, len: usize) ?[]const u8 {
        if (reader.at + len > reader.bytes.len) return null;
        defer reader.at += len;
        return reader.bytes[reader.at..][0..len];
    }
};

/// The rows of a table, five levels deep: the set skips the function.
pub const Table = struct { rows: []const Row };
pub const Row = struct { cells: []const []const u8 };

pub fn cell_count(table: Table) usize {
    var count: usize = 0;
    for (table.rows) |row| count += row.cells.len;
    return count;
}
