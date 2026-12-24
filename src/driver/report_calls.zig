//! The calls that led to the failure of a check, for each function that maps to Zig.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const report_place = @import("report_place.zig");
const Call = report_place.Call;
const locate = @import("locate.zig");
const Locator = locate.Locator;
const shortened = @import("report.zig").shortened;

/// A function that is under way where a check fails, and the line that it runs there: the line of
/// the check, or of its call of the next function.
pub const Frame = struct { name: []const u8, path: []const u8, line: u32 };

/// The functions under way where `property` fails, the innermost first.
pub fn frames_of(arena: Allocator, locator: *Locator, property: cbmc.Property) ![]const Frame {
    var frames: std.ArrayList(Frame) = .empty;
    var buffer: [report_place.calls_max]Call = undefined;
    const calls = report_place.active_calls(property.trace, &buffer);
    // An automatic proof is Sapo's code, so its calls start at the function that it proves.
    const first = report_place.first_call(property.trace);
    var path = property.path;
    var line = property.line;
    var index = calls.len;
    while (index > first) {
        index -= 1;
        const call = calls[index];
        if (try locator.of_c_name(call.function)) |function| {
            // A step of a contract is Sapo's code, as the calls outside `first` are.
            if (!report_place.is_contract_step(function)) try frames.append(arena, .{ .name = function.name, .path = path, .line = line });
        }
        path = call.path;
        line = call.line;
    }
    return frames.items;
}

/// Writes a line for each function under way where `property` fails, the innermost first.
pub fn write(out: *Io.Writer, arena: Allocator, locator: *Locator, cwd: []const u8, property: cbmc.Property) !void {
    for (try frames_of(arena, locator, property)) |frame| {
        try out.print("    in {s} at {s}:{d}\n", .{ frame.name, shortened(cwd, frame.path), frame.line });
    }
}

const testing = std.testing;

test "write passes over a step of a contract that an automatic proof calls" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const before: locate.Function = .{ .name = "before_call", .path = "/w/sapo/sapo_contract.zig", .decl_line = 120, .last_line = 122, .source = undefined, .node = undefined };
    const old: locate.Function = .{ .name = "old", .path = "/w/proofs.zig", .decl_line = 9, .last_line = 11, .source = undefined, .node = undefined };
    try locator.functions.put(arena, "c_before_call__3", before);
    try locator.functions.put(arena, "spec_old__4", old);
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = report_place.call_marker, .path = "/w/sapo_automatic.zig", .line = 195 },
        .{ .kind = .@"return", .function = report_place.call_marker, .path = "/w/sapo_automatic.zig", .line = 9 },
        .{ .kind = .call, .function = "c_before_call__3", .path = "/w/sapo_automatic_contract.zig", .line = 44 },
        .{ .kind = .call, .function = "spec_old__4", .path = "/w/sapo/sapo_contract.zig", .line = 121 },
        .{ .kind = .failure, .function = "spec_old__4", .path = "/w/proofs.zig", .line = 10 },
    };
    const property: cbmc.Property = .{ .id = "p.overflow.1", .check = "integer_overflow", .column = 0, .message = "m", .path = "/w/proofs.zig", .line = 10, .function = "spec_old__4", .status = .failure, .trace = &trace };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write(&out, arena, &locator, "/w", property);
    try testing.expectEqualStrings("    in old at proofs.zig:10\n", out.buffered());
}
