//! One safety check of the LLVM IR, and the places of the C where its code is (decision 63). It is a
//! piece of `missing_checks.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const llvm_ir = @import("llvm_ir.zig");
const marks = @import("marks.zig");

pub const Site = struct {
    at: marks.Place,
    legal: Legal,
    /// The checks that the IR holds here: one for each copy of the code, since an inline function
    /// has a copy in each caller, and two instances of a generic function share a name.
    count: usize = 1,
    /// The lines of the C that give this place.
    places: std.ArrayList(Place) = .empty,
    /// The lines of the C where a function with this place starts, or an inline block of it.
    functions: std.ArrayList(usize) = .empty,

    pub const Legal = union(enum) {
        /// The name of an enum, less the numbers that differ between two compiles, and its values.
        names: struct { type_name: []const u8, values: llvm_ir.Names },
        /// The names of the errors of a set.
        errors: []const []const u8,

        fn eql(a: Legal, b: Legal) bool {
            return switch (a) {
                .names => |known| b == .names and std.mem.eql(u8, known.type_name, b.names.type_name) and
                    std.mem.eql(u128, known.values.values, b.names.values.values),
                .errors => |known| b == .errors and known.len == b.errors.len and for (known, b.errors) |left, right| {
                    if (!std.mem.eql(u8, left, right)) break false;
                } else true,
            };
        }
    };

    const Place = struct { line: usize, is_checked: bool };

    pub fn is_at(site: *const Site, at: marks.Place) bool {
        return site.at.line == at.line and site.at.column == at.column;
    }

    /// Whether `site` and another check at `at` with the values `legal` are one site.
    pub fn is_same(site: *const Site, at: marks.Place, legal: Legal) bool {
        return site.is_at(at) and site.legal.eql(legal);
    }

    /// Notes that the line `line` of the C gives the place.
    pub fn add_place(site: *Site, arena: Allocator, line: usize) Allocator.Error!void {
        try site.places.append(arena, .{ .line = line, .is_checked = false });
    }

    /// Notes that a statement at the last place, or at line `line` with no place before it, took the
    /// check.
    pub fn check_place(site: *Site, arena: Allocator, line: usize) Allocator.Error!void {
        if (site.places.items.len == 0) try site.add_place(arena, line);
        site.places.items[site.places.items.len - 1].is_checked = true;
    }

    /// The lines of the C where the check must fail: none when a statement took each check of the
    /// IR, else the places where no statement did, or the starts of the functions.
    pub fn unchecked_lines(site: *const Site, arena: Allocator) Allocator.Error![]const usize {
        var lines: std.ArrayList(usize) = .empty;
        var checked: usize = 0;
        for (site.places.items) |place| {
            if (place.is_checked) checked += 1 else try lines.append(arena, place.line);
        }
        if (checked >= site.count) return &.{};
        return if (lines.items.len > 0) lines.items else site.functions.items;
    }
};

const testing = std.testing;

test "unchecked_lines counts the places that took a check against those of the IR" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var site: Site = .{ .at = .{ .line = 2, .column = 9 }, .legal = .{ .errors = &.{"One"} }, .count = 2 };
    try site.functions.append(arena, 1);
    try testing.expectEqualSlices(usize, &.{1}, try site.unchecked_lines(arena));
    try site.add_place(arena, 5);
    try site.check_place(arena, 6);
    try site.check_place(arena, 7);
    try testing.expectEqualSlices(usize, &.{1}, try site.unchecked_lines(arena));
    try site.add_place(arena, 9);
    try testing.expectEqualSlices(usize, &.{9}, try site.unchecked_lines(arena));
    try site.add_place(arena, 12);
    try site.check_place(arena, 13);
    try testing.expectEqual(0, (try site.unchecked_lines(arena)).len);
}

test "is_same compares the place, the type and the values" {
    const at: marks.Place = .{ .line = 2, .column = 9 };
    const names: Site.Legal = .{ .names = .{ .type_name = "a.Day", .values = .{ .values = &.{ 1, 2 }, .bits = 8 } } };
    const site: Site = .{ .at = at, .legal = names };
    try testing.expect(site.is_same(at, names));
    try testing.expect(!site.is_same(.{ .line = 2, .column = 8 }, names));
    try testing.expect(!site.is_same(at, .{ .names = .{ .type_name = "a.Day", .values = .{ .values = &.{1}, .bits = 8 } } }));
    try testing.expect(!site.is_same(at, .{ .names = .{ .type_name = "a.Neg", .values = .{ .values = &.{ 1, 2 }, .bits = 8 } } }));
    try testing.expect(!site.is_same(at, .{ .errors = &.{"One"} }));
    const errors: Site = .{ .at = at, .legal = .{ .errors = &.{ "One", "Two" } } };
    try testing.expect(errors.is_same(at, .{ .errors = &.{ "One", "Two" } }));
    try testing.expect(!errors.is_same(at, .{ .errors = &.{ "One", "Three" } }));
    try testing.expect(!errors.is_same(at, .{ .errors = &.{"One"} }));
}
