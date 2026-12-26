//! Writes what fails the build to a SARIF file, which GitHub shows as alerts (decision 61): a check
//! that fails as an error, and as a warning a check that CBMC did not decide, a vacuous proof, a
//! proof with no verdict, and a proof that passes against its `.should_fail`. A proof that gives
//! the result it expects adds nothing. The text of each result is the text of the report.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const checks = @import("checks.zig");
const CpuFeatures = @import("stdx").platform.CpuFeatures;
const Locator = @import("locate.zig").Locator;
const manifest = @import("manifest.zig");
const report = @import("report.zig");
const report_calls = @import("report_calls.zig");
const report_check = @import("report_check.zig");
const report_inputs = @import("report_inputs.zig");
const report_place = @import("report_place.zig");
const Place = report_place.Place;
const report_reach = @import("report_reach.zig");
const report_verdict = @import("report_verdict.zig");
const Places = @import("report_sarif_place.zig").Places;
const sarif = @import("sarif.zig");
const sarif_rules = @import("sarif_rules.zig");

/// The results of the proofs of one run of the driver. Each text is in `arena`, since the driver
/// frees the results of CBMC after each proof.
pub const Results = struct {
    arena: Allocator,
    places: Places,
    /// Shortens each path in a text, as in the report.
    cwd: []const u8,
    items: std.ArrayList(sarif.Result) = .empty,

    /// Adds what the report writes for `proof`, when `proof` does not give the result it expects.
    pub fn add_proof(results: *Results, proof: manifest.Proof, outcome: cbmc.Outcome) !void {
        const locator = results.places.locator;
        switch (report_verdict.verdict_of(proof, outcome)) {
            .proved, .failed_as_expected => {},
            .failed => try results.add_checks(proof, outcome.properties),
            .not_decided => {
                const before = results.items.items.len;
                try results.add_checks(proof, outcome.properties);
                if (results.items.items.len == before) try results.add_not_decided(proof, outcome.errors);
            },
            .proved_unexpectedly => try results.add(.warning, sarif_rules.should_fail_rule, try results.places.of_proof(proof), try results.text_of(proof, "the proof passes, but its .should_fail expects a failure", .{})),
            .vacuous => for (outcome.properties) |property| {
                if (!report_verdict.is_unreached(proof, property)) continue;
                var text: Io.Writer.Allocating = .init(results.arena);
                try report_reach.write_message(&text.writer, proof, property);
                const place = try report_reach.place_of(locator, property);
                const inside = if (results.places.holds(place)) place else try results.places.of_proof(proof);
                try results.add(.warning, checks.reach_check, inside, try results.text_of(proof, "{s}", .{text.written()}));
            },
        }
    }

    /// Adds each check of `properties` that the report writes.
    fn add_checks(results: *Results, proof: manifest.Proof, properties: []const cbmc.Property) !void {
        const locator = results.places.locator;
        const written: report_check.Written = try .init(results.arena, locator, properties);
        const replays = proof.takes_replay() and !report_check.calls_no_body(properties);
        for (properties) |property| {
            if (!try written.holds(locator, property)) continue;
            const finding = report_check.finding_of(property);
            const own = try report_place.place_of(locator, property);
            const place = try results.places.of_property(proof, property);
            var text: Io.Writer.Allocating = .init(results.arena);
            const out = &text.writer;
            try out.writeAll(try results.text_of(proof, "{s}{s}{s}", .{ finding.message, finding.hint, finding.status }));
            if (own.line > 0 and !results.places.holds(own)) {
                try out.writeAll("Check: ");
                try report.write_place(out, results.cwd, own);
                try out.writeByte('\n');
            }
            try report_inputs.write_inputs(out, results.arena, results.cwd, locator.library, proof.automatic_function, property.trace);
            if (replays) _ = try report.write_replay(out, results.arena, proof, property);
            try results.add(if (property.status == .failure) .@"error" else .warning, finding.check, place, text.written());
            results.items.items[results.items.items.len - 1].codeFlows = try results.flow_of(property);
        }
    }

    /// Adds a proof that CBMC gave no verdict, with what CBMC wrote.
    fn add_not_decided(results: *Results, proof: manifest.Proof, errors: []const []const u8) !void {
        var text: Io.Writer.Allocating = .init(results.arena);
        try text.writer.writeAll(try results.text_of(proof, "the proof is not decided", .{}));
        for (errors) |one| try text.writer.print("cbmc: {s}\n", .{std.mem.trimEnd(u8, one, "\n")});
        try results.add(.warning, sarif_rules.not_decided_rule, try results.places.of_proof(proof), text.written());
    }

    /// The first two lines of each text: what the report says, and the name of the proof.
    fn text_of(results: *Results, proof: manifest.Proof, comptime format: []const u8, arguments: anytype) ![]const u8 {
        return std.fmt.allocPrint(results.arena, format ++ "\nProof: {s}\n", arguments ++ .{proof.name});
    }

    fn add(results: *Results, level: sarif.Level, rule: []const u8, place: Place, text: []const u8) !void {
        const locations = try results.arena.alloc(sarif.Location, 1);
        locations[0] = try results.places.location(place, null);
        try results.items.append(results.arena, .{
            .ruleId = try results.arena.dupe(u8, rule),
            .level = level,
            .message = .{ .text = try utf8_of(results.arena, std.mem.trimEnd(u8, text, "\n")) },
            .locations = locations,
        });
    }

    /// The calls from the proof to `property`, or null when there is none to follow.
    fn flow_of(results: *Results, property: cbmc.Property) !?[]const sarif.CodeFlow {
        const arena = results.arena;
        const frames = try report_calls.frames_of(arena, results.places.locator, property);
        if (frames.len < 2) return null;
        const steps = try arena.alloc(sarif.ThreadFlowLocation, frames.len);
        for (frames, 0..) |frame, index| {
            const text = try std.fmt.allocPrint(arena, "in {s} at {s}:{d}", .{ frame.name, report.shortened(results.cwd, frame.path), frame.line });
            const place: Place = .{ .path = frame.path, .line = frame.line, .column = if (index == 0) property.column else 0 };
            steps[frames.len - 1 - index] = .{ .location = try results.places.location(place, .{ .text = try utf8_of(arena, text) }) };
        }
        const threads = try arena.alloc(sarif.ThreadFlow, 1);
        threads[0] = .{ .locations = steps };
        const flows = try arena.alloc(sarif.CodeFlow, 1);
        flows[0] = .{ .threadFlows = threads };
        return flows;
    }

    /// The bytes of the file. `name` names the proof file and its architecture.
    pub fn file(results: *Results, features: CpuFeatures, name: []const u8) ![]const u8 {
        const category = try utf8_of(results.arena, try std.fmt.allocPrint(results.arena, "sapo/{s}/", .{name}));
        const rules = try sarif_rules.rules_of(results.arena, results.items.items);
        var bytes: Io.Writer.Allocating = .init(results.arena);
        try sarif.write(&bytes.writer, features, category, rules, results.items.items);
        return bytes.written();
    }
};

/// `text` with U+FFFD in place of each part that is not UTF-8, which JSON cannot hold.
fn utf8_of(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (std.unicode.utf8ValidateSlice(text)) return text;
    return std.fmt.allocPrint(arena, "{f}", .{std.unicode.fmtUtf8(text)});
}

const testing = std.testing;

const test_property: cbmc.Property = .{ .id = "p.1", .check = "integer_overflow", .column = 3, .message = "integer overflow", .path = "/w/a.zig", .line = 7, .function = "f", .status = .failure, .trace = &.{} };

/// Adds one proof to the results of a project at `/w` that no file holds, and gives its results.
fn results_with(arena: Allocator, locator: *Locator, proof: manifest.Proof, outcome: cbmc.Outcome) ![]const sarif.Result {
    var results: Results = .{ .arena = arena, .places = try .init(arena, testing.io, locator, "/w", ".", "p.zig"), .cwd = "/w" };
    try results.add_proof(proof, outcome);
    return results.items.items;
}

fn expect_result(level: sarif.Level, rule: []const u8, uri: []const u8, line: u32, text: []const u8, result: sarif.Result) !void {
    try testing.expectEqual(level, result.level);
    try testing.expectEqualStrings(rule, result.ruleId);
    try testing.expectEqualStrings(uri, result.locations[0].physicalLocation.artifactLocation.uri);
    try testing.expectEqual(line, result.locations[0].physicalLocation.region.startLine);
    try testing.expectEqualStrings(text, result.message.text);
}

test "add_proof gives an error for a check that fails, and a warning for one that is not decided" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    var proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    var undecided = test_property;
    undecided.status = .unknown;
    undecided.line = 8;
    var outside = test_property;
    outside.path = "/lib/std/mem.zig";
    var same_line = undecided;
    same_line.line = 7;
    var cover = test_property;
    cover.check = checks.cover_check;
    const properties: []const cbmc.Property = &.{ cover, test_property, same_line, undecided, outside };
    const outcome: cbmc.Outcome = .{ .properties = properties, .errors = &.{}, .complete = true };
    const replay = "\n    replay: add this test to the proof file, and run it with zig test:\ntest \"replay proof_a\" {\n    sapo.replay(proof_a, &.{});\n}";
    const results = try results_with(arena, &locator, proof, outcome);
    try testing.expectEqual(3, results.len);
    try expect_result(.@"error", "integer_overflow", "a.zig", 7, "integer overflow\nProof: proof_a" ++ replay, results[0]);
    try expect_result(.warning, "integer_overflow", "a.zig", 8, "integer overflow (not decided)\nProof: proof_a", results[1]);
    try expect_result(.@"error", "integer_overflow", "p.zig", 1, "integer overflow\nProof: proof_a\nCheck: /lib/std/mem.zig:7:3" ++ replay, results[2]);
    // A test cannot apply the stubs of a proof.
    proof.stubs = 1;
    try testing.expectEqualStrings("integer overflow\nProof: proof_a", (try results_with(arena, &locator, proof, outcome))[0].message.text);
    // A function with no body gives any result in the proof, and a replay would run the real one.
    proof.stubs = 0;
    var no_body = test_property;
    no_body.check = report_check.no_body_check;
    const calls = try results_with(arena, &locator, proof, .{ .properties = &.{ test_property, no_body }, .errors = &.{}, .complete = true });
    try testing.expectEqualStrings("integer overflow\nProof: proof_a", calls[0].message.text);
    try testing.expectEqualStrings("integer overflow; give the proof a stub of it with sapo.stub\nProof: proof_a", calls[1].message.text);
    // The failure that a proof expects is no result.
    proof.should_fail = true;
    try testing.expectEqual(0, (try results_with(arena, &locator, proof, outcome)).len);
}

test "add_proof gives a warning at the proof for a proof with no verdict, or that passes against should_fail" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    var proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    const stopped: cbmc.Outcome = .{ .properties = &.{}, .errors = &.{ "out of \xff memory\n", "b" }, .complete = false };
    const not_decided = try results_with(arena, &locator, proof, stopped);
    try testing.expectEqual(1, not_decided.len);
    try expect_result(.warning, "not_decided", "p.zig", 1, "the proof is not decided\nProof: proof_a\ncbmc: out of \u{fffd} memory\ncbmc: b", not_decided[0]);
    var undecided = test_property;
    undecided.status = .unknown;
    const one = try results_with(arena, &locator, proof, .{ .properties = &.{undecided}, .errors = &.{"b"}, .complete = true });
    try testing.expectEqual(1, one.len);
    try testing.expectEqualStrings("integer_overflow", one[0].ruleId);
    const passed: cbmc.Outcome = .{ .properties = &.{}, .errors = &.{}, .complete = true };
    try testing.expectEqual(0, (try results_with(arena, &locator, proof, passed)).len);
    proof.should_fail = true;
    const unexpected = try results_with(arena, &locator, proof, passed);
    try testing.expectEqual(1, unexpected.len);
    try expect_result(.warning, "should_fail", "p.zig", 1, "the proof passes, but its .should_fail expects a failure\nProof: proof_a", unexpected[0]);
}

test "add_proof gives a warning for each assert that no input reaches, in the project" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    var reach = test_property;
    reach.check = checks.reach_check;
    reach.message = "m";
    reach.status = .success;
    var outside = reach;
    outside.path = "/lib/std/mem.zig";
    var reached = reach;
    reached.status = .failure;
    const results = try results_with(arena, &locator, proof, .{ .properties = &.{ reach, reached, outside }, .errors = &.{}, .complete = true });
    try testing.expectEqual(2, results.len);
    try expect_result(.warning, "reach", "a.zig", 7, "no input reaches this assert: m\nProof: proof_a", results[0]);
    try expect_result(.warning, "reach", "p.zig", 1, "no input reaches this assert: m\nProof: proof_a", results[1]);
}

test "a result keeps its texts and follows the calls from the proof to the check" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zig", .data = "const a = 1;\n" });
    const file = try tmp.dir.realPathFileAlloc(testing.io, "a.zig", arena);
    try locator.functions.put(arena, "p_proof_a__1", .{ .name = "proof_a", .path = "/w/p.zig", .decl_line = 2, .last_line = 4, .source = undefined, .node = undefined });
    try locator.functions.put(arena, "a_f__2", .{ .name = "f", .path = "/w/a.zig", .decl_line = 6, .last_line = 8, .source = undefined, .node = undefined });
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "p_proof_a__1", .path = "/w/proofs.sapo.c", .line = 9 },
        .{ .kind = .call, .function = "a_f__2", .path = "/w/p.zig", .line = 3 },
        .{ .kind = .failure, .function = "a_f__2", .path = file, .line = 1 },
    };
    var check = "pointer".*;
    var property = test_property;
    property.trace = &trace;
    property.check = &check;
    property.path = file;
    property.line = 1;
    const results = try results_with(arena, &locator, .{ .name = "proof_a", .unwind = null, .should_fail = false }, .{ .properties = &.{property}, .errors = &.{}, .complete = true });
    @memset(&check, 'x');
    try testing.expectEqualStrings("pointer", results[0].ruleId);
    const steps = results[0].codeFlows.?[0].threadFlows[0].locations;
    try testing.expectEqual(2, steps.len);
    try testing.expectEqualStrings("in proof_a at p.zig:3", steps[0].location.message.?.text);
    try testing.expectEqual(3, steps[0].location.physicalLocation.region.startLine);
    try testing.expectStringStartsWith(steps[1].location.message.?.text, "in f at /");
    try testing.expectStringStartsWith(steps[1].location.physicalLocation.artifactLocation.uri, "file:///");
    try testing.expectEqual(3, steps[1].location.physicalLocation.region.startColumn);
}

test "file names the category, and lists the rule of each result" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    var results: Results = .{ .arena = arena, .places = try .init(arena, testing.io, &locator, "/w", ".", "p.zig"), .cwd = "/w" };
    var property = test_property;
    property.check = "pointer_dereference";
    try results.add_proof(.{ .name = "proof_a", .unwind = null, .should_fail = false }, .{ .properties = &.{property}, .errors = &.{}, .complete = true });
    const text = try results.file(CpuFeatures.detect(), "p\xff.x86_64");
    try testing.expect(std.mem.indexOf(u8, text, "\"automationDetails\":{\"id\":\"sapo/p\u{fffd}.x86_64/\"}") != null);
    try testing.expect(std.mem.indexOf(u8, text, "{\"id\":\"pointer_dereference\",") != null);
    try testing.expect(std.mem.indexOf(u8, text, "\"results\":[{\"ruleId\":\"pointer_dereference\",\"level\":\"error\"") != null);
}
