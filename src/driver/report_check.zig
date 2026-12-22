//! What the report says of a check that fails or that CBMC did not decide, and which of those
//! checks it writes. The text report and the SARIF file read both here (decision 61).

const std = @import("std");
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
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
pub const Said = struct { check: []const u8, message: []const u8, hint: []const u8, status: []const u8 };

pub fn said_of(property: cbmc.Property) Said {
    const leak = report_place.is_leak(property);
    const check = if (leak) report_place.leak_check else property.check;
    return .{
        .check = check,
        .message = if (leak) report_place.leak_message else if (std.mem.eql(u8, check, unwind_check)) unwind_message else property.message,
        .hint = if (std.mem.eql(u8, check, no_body_check)) no_body_hint else "",
        .status = if (property.status == .failure) "" else " (not decided)",
    };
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
/// fails, such as a read of freed memory, and each one names the line of the failure again.
pub const Written = struct {
    /// The places of the checks that fail.
    failed: []const Place,

    pub fn init(arena: Allocator, locator: *Locator, properties: []const cbmc.Property) !Written {
        var places: std.ArrayList(Place) = .empty;
        for (properties) |property| {
            if (property.status != .failure or !is_check(property)) continue;
            try places.append(arena, try report_place.place_of(locator, property));
        }
        return .{ .failed = places.items };
    }

    pub fn holds(written: Written, locator: *Locator, property: cbmc.Property) !bool {
        if (property.status == .success or !is_check(property)) return false;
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
