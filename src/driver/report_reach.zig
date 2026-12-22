//! Writes each reach check that no input reaches (decision 38): an assert that no input reaches,
//! or the call of an automatic proof that no input reaches.

const std = @import("std");
const Io = std.Io;
const cbmc = @import("cbmc.zig");
const checks = @import("checks.zig");
const manifest = @import("manifest.zig");
const report = @import("report.zig");
const report_place = @import("report_place.zig");
const report_verdict = @import("report_verdict.zig");
const locate = @import("locate.zig");
const Locator = locate.Locator;
const Place = report_place.Place;
const Verdict = report_verdict.Verdict;

/// Writes a line for each reach check of `properties` that no input reaches. A vacuous proof
/// writes each one as an error. A proof that sets `should_fail` and that no check fails writes
/// each one as a note, since the line can tell why no check fails. Each other proof writes none.
pub fn write(
    out: *Io.Writer,
    locator: *Locator,
    cwd: []const u8,
    proof: manifest.Proof,
    verdict: Verdict,
    properties: []const cbmc.Property,
) !void {
    const level = switch (verdict) {
        .vacuous => "error",
        .proved_unexpectedly => if (proof.reach_checks) "note" else return,
        else => return,
    };
    for (properties) |property| {
        if (!report_verdict.is_unreached(proof, property)) continue;
        try report.write_place(out, cwd, try place_of(locator, property));
        try out.print(": {s}: [{s}] ", .{ level, checks.reach_check });
        try write_message(out, proof, property);
        try out.writeByte('\n');
    }
}

/// Writes what the report says of a reach check that no input reaches.
pub fn write_message(out: *Io.Writer, proof: manifest.Proof, property: cbmc.Property) Io.Writer.Error!void {
    if (is_call(property)) return out.print("no input reaches the call of {s}", .{proof.automatic_function});
    try out.print("no input reaches this assert: {s}", .{property.message});
}

fn is_call(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, checks.reach_call_check);
}

/// The place of a reach check: the place of its assert, or the line of the function that an
/// automatic proof calls. A call whose function the locator does not find keeps its own place.
pub fn place_of(locator: *Locator, property: cbmc.Property) !Place {
    if (!is_call(property)) return report_place.own(property);
    const function = try locator.of_c_name(property.message) orelse return report_place.own(property);
    return .{ .path = function.path, .line = function.decl_line, .column = 0 };
}

// Tests.

const testing = std.testing;

fn reach(check: []const u8, message: []const u8, status: cbmc.Status) cbmc.Property {
    return .{ .id = "f.assertion.1", .check = check, .column = 16, .message = message, .path = "/w/p.zig", .line = 9, .function = "f", .status = status, .trace = &.{} };
}

fn written(locator: *Locator, proof: manifest.Proof, verdict: Verdict, properties: []const cbmc.Property, buffer: []u8) ![]const u8 {
    var out: Io.Writer = .fixed(buffer);
    try write(&out, locator, "/w", proof, verdict, properties);
    return out.buffered();
}

test "write names each assert and each call that no input reaches, as errors of a vacuous proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const function: locate.Function = .{ .name = "width", .path = "/w/ranges.zig", .decl_line = 17, .last_line = 19, .source = undefined, .node = undefined };
    try locator.functions.put(arena, "ranges_width__4", function);
    const properties = [_]cbmc.Property{
        reach("reach", "the sum fits", .success),
        reach("reach", "the sum grows", .failure),
        reach("reach_call", "ranges_width__4", .success),
        reach("reach_call", "", .success),
        reach("assert", "the sum fits", .success),
    };
    const proof: manifest.Proof = .{ .name = "automatic_width", .unwind = null, .should_fail = false, .automatic_function = "width" };
    var buffer: [512]u8 = undefined;
    try testing.expectEqualStrings(
        \\p.zig:9:16: error: [reach] no input reaches this assert: the sum fits
        \\ranges.zig:17: error: [reach] no input reaches the call of width
        \\p.zig:9:16: error: [reach] no input reaches the call of width
        \\
    , try written(&locator, proof, .vacuous, &properties, &buffer));
}

test "write gives notes to a proof that should fail and proves, and nothing to a stubbed function or another verdict" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var locator: Locator = try .init(arena_state.allocator(), testing.io, &.{});
    const properties = [_]cbmc.Property{reach("reach", "the sum fits", .success)};
    const expected: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = true };
    var buffer: [256]u8 = undefined;
    try testing.expectEqualStrings(
        "p.zig:9:16: note: [reach] no input reaches this assert: the sum fits\n",
        try written(&locator, expected, .proved_unexpectedly, &properties, &buffer),
    );
    var unchecked = expected;
    unchecked.reach_checks = false;
    try testing.expectEqualStrings("", try written(&locator, unchecked, .proved_unexpectedly, &properties, &buffer));
    var stubbed = expected;
    stubbed.defines = &.{"SAPO_STUB_f=g"};
    try testing.expectEqualStrings("", try written(&locator, stubbed, .proved_unexpectedly, &properties, &buffer));
    for ([_]Verdict{ .proved, .failed, .failed_as_expected, .not_decided }) |verdict| {
        try testing.expectEqualStrings("", try written(&locator, expected, verdict, &properties, &buffer));
    }
}
