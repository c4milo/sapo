//! Reads the loop invariants of a proof from its entry in the manifest (decision 21).

const std = @import("std");
const Allocator = std.mem.Allocator;
const legal = @import("legal.zig");
const manifest = @import("manifest.zig");
const Error = manifest.Error;
const parse_number = manifest.parse_number;

/// One loop invariant of a proof, as the manifest lists it:
/// `<loop>/<values>/<modifies>/<decreases>/<legal>`, each list joined by commas, then `/<path>` when
/// a path names its function. The driver reads the C names of its functions from the C.
pub const LoopInvariant = struct {
    loop: u32,
    values: []const []const u8,
    modifies: []const []const u8,
    /// Null for no `.decreases`, 0 for one that gives an unsigned integer, and else the fields of
    /// the tuple that it gives (decision 47).
    decreases: ?u32 = null,
    /// The legal values of each of `values` (decision 62), or none when a test names none.
    legal: []const []const legal.Range = &.{},
    /// The path of the function when no pointer names it, and the C name of that function.
    path: []const u8 = "",
    function: []const u8 = "",
};

/// The most loop invariants of one proof: the library's `sapo.loop_invariants_max`.
pub const loop_invariants_max = 16;
/// The most names in the values, or in the `.modifies`, of one invariant: the library's
/// `values_max`.
pub const names_max = 16;
/// The most fields of the tuple of a `.decreases`: the library's `decreases_fields_max`.
pub const decreases_fields_max = 8;

/// The loop invariants of `value`, joined by `;`, or none when it is empty.
pub fn parse(arena: Allocator, value: []const u8) Error![]const LoopInvariant {
    if (value.len == 0) return &.{};
    var invariants: std.ArrayList(LoopInvariant) = .empty;
    var entries = std.mem.splitScalar(u8, value, ';');
    while (entries.next()) |entry| {
        if (invariants.items.len == loop_invariants_max) return error.ManifestMalformed;
        var parts = std.mem.splitScalar(u8, entry, '/');
        const loop = parts.next() orelse return error.ManifestMalformed;
        const values = parts.next() orelse return error.ManifestMalformed;
        const modifies = parts.next() orelse return error.ManifestMalformed;
        const decreases = parts.next() orelse return error.ManifestMalformed;
        const legal_text = parts.next() orelse return error.ManifestMalformed;
        const path = parts.next() orelse "";
        if (parts.next() != null) return error.ManifestMalformed;
        const names = try parse_names(arena, values);
        try invariants.append(arena, .{
            .loop = try parse_number(loop),
            .values = names,
            .legal = try legal.parse(arena, legal_text, names.len),
            .modifies = try parse_names(arena, modifies),
            .decreases = try parse_decreases(decreases),
            .path = try arena.dupe(u8, path),
        });
    }
    return invariants.items;
}

/// The decreases of an invariant: null when `value` is empty, else the fields of its tuple.
fn parse_decreases(value: []const u8) Error!?u32 {
    if (value.len == 0) return null;
    const fields = try parse_number(value);
    if (fields > decreases_fields_max) return error.ManifestMalformed;
    return fields;
}

/// The names of `value`, joined by commas, or none when it is empty.
fn parse_names(arena: Allocator, value: []const u8) Error![]const []const u8 {
    if (value.len == 0) return &.{};
    var names: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |name| {
        if (names.items.len == names_max) return error.ManifestMalformed;
        try names.append(arena, name);
    }
    return names.items;
}

// Tests.

const testing = std.testing;

test "parse refuses more loop invariants, names or fields than a proof may have" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const at_limit = ("0/a///;" ** (loop_invariants_max - 1)) ++ "0/a///";
    try testing.expectEqual(loop_invariants_max, (try parse(arena, at_limit)).len);
    try testing.expectError(error.ManifestMalformed, parse(arena, at_limit ++ ";0/a///"));
    const widest = std.fmt.comptimePrint("0/a//{d}/", .{decreases_fields_max});
    try testing.expectEqual(decreases_fields_max, (try parse(arena, widest))[0].decreases);
    const too_wide = std.fmt.comptimePrint("0/a//{d}/", .{decreases_fields_max + 1});
    try testing.expectError(error.ManifestMalformed, parse(arena, too_wide));
    const names = ("a," ** (names_max - 1)) ++ "a";
    try testing.expectEqual(names_max, (try parse_names(arena, names)).len);
    try testing.expectError(error.ManifestMalformed, parse_names(arena, names ++ ",a"));
}
