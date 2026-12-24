//! The C names of a loop contract, and the symbol of each one in CBMC's goto program (decision 21).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A value of the function, by its C name.
pub const Place = struct {
    c_name: []const u8,
    type_name: []const u8,
    kind: enum { parameter, variable, constant },
};

/// The `symbol_map` of a contract: each C name once, with its symbol in the goto program. The
/// locals of a function are in its block 1.
pub const Symbols = struct {
    arena: Allocator,
    function: []const u8,
    names: std.ArrayList([]const u8) = .empty,
    text: std.ArrayList(u8) = .empty,

    pub fn add(symbols: *Symbols, place: Place) Allocator.Error!void {
        if (contains(symbols.names.items, place.c_name)) return;
        try symbols.names.append(symbols.arena, place.c_name);
        if (symbols.text.items.len > 0) try symbols.text.appendSlice(symbols.arena, "; ");
        const block = if (place.kind == .parameter) "" else "1::";
        try symbols.text.print(symbols.arena, "{s}, {s}::{s}{s}", .{ place.c_name, symbols.function, block, place.c_name });
    }
};

pub fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |known| {
        if (std.mem.eql(u8, known, name)) return true;
    }
    return false;
}
