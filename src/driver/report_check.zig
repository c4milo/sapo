//! What the report says of a check that fails or that CBMC did not decide, and which of those
//! checks it writes. The text report and the SARIF file read both here (decision 61).

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const copies = @import("copies.zig");
const report_place = @import("report_place.zig");
const Place = report_place.Place;
const Locator = @import("locate.zig").Locator;
const report_verdict = @import("report_verdict.zig");

/// The check of a loop that runs past the bound, and what the report says for it: CBMC's message
/// of its unwinding assertion does not name `.unwind`.
pub const unwind_check = "unwind";
pub const unwind_message = "a loop here can run more times than the proof's .unwind allows";
/// The check of a call to a function with no body in the C, such as an extern function.
pub const no_body_check = "no-body";
/// What the report adds to CBMC's message of a call to a function with no body (decision 52).
pub const no_body_hint = "; give the proof a stub of it with sapo.stub";

/// The check name of a property and the three parts of its message.
pub const Finding = struct { check: []const u8, message: []const u8, hint: []const u8, status: []const u8 };

pub fn finding_of(property: cbmc.Property) Finding {
    const leak = report_place.is_leak(property);
    const check = if (leak) report_place.leak_check else property.check;
    return .{
        .check = check,
        .message = if (leak) report_place.leak_message else if (is_loop_bound(property)) unwind_message else property.message,
        .hint = if (std.mem.eql(u8, check, no_body_check)) no_body_hint else "",
        .status = if (property.status == .failure) "" else " (not decided)",
    };
}

/// Whether `property` is CBMC's check of the bound of a loop. The check of a copy has its name, and a
/// message of its own (decision 65).
fn is_loop_bound(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, unwind_check) and !std.mem.eql(u8, property.message, copies.message);
}

/// Whether a check of `properties` fails at a call to a function with no body.
pub fn calls_no_body(properties: []const cbmc.Property) bool {
    for (properties) |property| {
        if (property.status == .failure and std.mem.eql(u8, property.check, no_body_check)) return true;
    }
    return false;
}

/// The checks of a proof that the report writes: each one that fails, and each one that CBMC did
/// not decide at a line where none fails. CBMC leaves undecided the other checks of a read that
/// fails, such as a read of freed memory, and each one names the line of the failure again. A copy of
/// a proof with `.copy_len_max` has a check for each of its items, and the report writes the first
/// one that fails.
pub const Written = struct {
    /// The places of the checks that fail.
    failed: []const Place,
    /// The names of the checks that fail for one more item of a copy.
    repeated: []const []const u8,

    pub fn init(arena: Allocator, locator: *Locator, properties: []const cbmc.Property) !Written {
        var places: std.ArrayList(Place) = .empty;
        var copied: std.ArrayList(Place) = .empty;
        var repeated: std.ArrayList([]const u8) = .empty;
        for (properties) |property| {
            if (property.status != .failure or !is_check(property)) continue;
            const place = try report_place.place_of(locator, property);
            try places.append(arena, place);
            if (!copies.is_copy(property.function)) continue;
            if (shares_line(place, copied.items)) try repeated.append(arena, property.id);
            try copied.append(arena, place);
        }
        return .{ .failed = places.items, .repeated = repeated.items };
    }

    pub fn holds(written: Written, locator: *Locator, property: cbmc.Property) !bool {
        if (property.status == .success or !is_check(property)) return false;
        for (written.repeated) |id| if (std.mem.eql(u8, id, property.id)) return false;
        return property.status == .failure or !shares_line(try report_place.place_of(locator, property), written.failed);
    }
};

/// Whether `property` is a check of the code, and not a cover or a reach check.
fn is_check(property: cbmc.Property) bool {
    return !report_verdict.is_cover(property) and !report_verdict.is_reach(property);
}

/// Whether `place` is at the path and the line of one of `places`, at any column.
fn shares_line(place: Place, places: []const Place) bool {
    for (places) |other| {
        if (other.line == place.line and std.mem.eql(u8, other.path, place.path)) return true;
    }
    return false;
}

// Tests.

const testing = std.testing;

test "finding_of gives a loop past its bound sapo's message, and a copy past its limit its own" {
    var property: cbmc.Property = .{
        .id = "f.unwind.0",
        .check = unwind_check,
        .column = 0,
        .message = "unwinding assertion loop 0",
        .path = "f.zig",
        .line = 3,
        .function = "f",
        .status = .failure,
        .trace = &.{},
    };
    try testing.expectEqualStrings(unwind_message, finding_of(property).message);
    property.message = copies.message;
    try testing.expectEqualStrings(copies.message, finding_of(property).message);
}

test "Written holds the first check that fails for an item of a copy, and each other check" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const names = [_][2][]const u8{ .{ "a.assigns.1", "sapo_copy_slice_0" }, .{ "a.assigns.2", "sapo_copy_slice_0" }, .{ "b.assigns.1", "f" }, .{ "b.assigns.2", "f" } };
    var properties: [names.len]cbmc.Property = undefined;
    for (names, &properties) |name, *property| property.* = .{
        .id = name[0],
        .check = "modifies",
        .column = 0,
        .message = "m",
        .path = "/w/proofs.sapo.c",
        .line = 9,
        .function = name[1],
        .status = .failure,
        .trace = &.{.{ .kind = .call, .function = name[1], .path = "/w/f.zig", .line = 3 }},
    };
    const written: Written = try .init(arena, &locator, &properties);
    for ([_]bool{ true, false, true, true }, properties) |held, property| {
        try testing.expectEqual(held, try written.holds(&locator, property));
    }
}
