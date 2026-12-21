//! Writes what CBMC found for each proof. A failed check prints as the Zig compiler prints an
//! error, `path:line:column: error: [check] message`, followed by the values that `any` gave and
//! the calls that led to the check.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const manifest = @import("manifest.zig");
const memory = @import("memory.zig");
const replay = @import("replay.zig");
const report_verdict = @import("report_verdict.zig");
const report_place = @import("report_place.zig");
const Place = report_place.Place;
const Call = report_place.Call;
const calls_max = report_place.calls_max;
const active_calls = report_place.active_calls;
const locate = @import("locate.zig");
const Locator = locate.Locator;
const report_inputs = @import("report_inputs.zig");
const report_reach = @import("report_reach.zig");

/// What the report says for CBMC's unwinding assertion: a loop ran past the proof's bound.
pub const unwind_message = "a loop here can run more times than the proof's .unwind allows";
/// The check of a call to a function with no body in the C, such as an extern function.
pub const no_body_check = "no-body";
/// What the report adds to CBMC's message of a call to a function with no body (decision 52).
pub const no_body_hint = "; give the proof a stub of it with sapo.stub";

pub const Verdict = report_verdict.Verdict;
const verdict_of = report_verdict.verdict_of;
const is_cover = report_verdict.is_cover;
const is_reach = report_verdict.is_reach;

/// Writes the result of one proof and returns its verdict. `cwd` shortens each path in the report.
pub fn write_proof(
    out: *Io.Writer,
    arena: Allocator,
    locator: *Locator,
    cwd: []const u8,
    proof: manifest.Proof,
    outcome: cbmc.Outcome,
    seconds: f64,
) !Verdict {
    const verdict = verdict_of(proof, outcome);
    try write_header(out, proof.name, verdict, seconds, zig_checks(outcome), outcome.peak_bytes, .{ .object_bits = outcome.object_bits, .cached = outcome.cached_seconds != null });
    for (outcome.errors) |text| try out.print("sapo: cbmc: {s}\n", .{std.mem.trimEnd(u8, text, "\n")});
    // One replay for the proof: a native run stops at its first failure. A test cannot apply the
    // stubs of a proof, so a proof with stubs gets none (decision 15).
    // A function with no body gives any result in the proof, and a replay would run the real one.
    const no_body = calls_no_body(outcome.properties);
    var replay_written = verdict != .failed or proof.stubs > 0 or no_body;
    const failed = try failed_places(arena, locator, outcome.properties);
    for (outcome.properties) |property| {
        if (is_cover(property)) {
            try write_cover(out, cwd, property);
            continue;
        }
        if (property.status == .success or is_reach(property)) continue;
        if (property.status != .failure and shares_line(try report_place.place_of(locator, property), failed)) continue;
        try write_failure(out, arena, locator, cwd, proof, property);
        if (!replay_written) replay_written = try write_replay(out, arena, proof, property);
    }
    if (verdict == .failed) try write_no_replay(out, proof, no_body);
    try report_reach.write(out, locator, cwd, proof, verdict, outcome.properties);
    return verdict;
}

/// The places of the checks that fail. The report leaves out an undecided check at the line of
/// one of them: CBMC leaves undecided the other checks of a read that fails, such as a read of
/// freed memory, and each one names the line of the failure again.
fn failed_places(arena: Allocator, locator: *Locator, properties: []const cbmc.Property) ![]const Place {
    var places: std.ArrayList(Place) = .empty;
    for (properties) |property| {
        if (property.status != .failure or is_cover(property) or is_reach(property)) continue;
        try places.append(arena, try report_place.place_of(locator, property));
    }
    return places.items;
}

/// Whether `place` is at the path and the line of one of `places`, at any column.
fn shares_line(place: Place, places: []const Place) bool {
    for (places) |other| {
        if (other.line == place.line and std.mem.eql(u8, other.path, place.path)) return true;
    }
    return false;
}

/// Writes whether some input makes a cover's condition true.
fn write_cover(out: *Io.Writer, cwd: []const u8, property: cbmc.Property) !void {
    const found = if (property.status == .failure) "SATISFIED" else "UNSATISFIABLE";
    try write_place(out, cwd, report_place.own(property));
    try out.print(": note: [cover] {s}: {s}\n", .{ property.message, found });
}

/// Writes a property that fails or that CBMC did not decide, its inputs and its calls. A proof
/// that `should_fail` writes `note` in place of `error`.
fn write_failure(
    out: *Io.Writer,
    arena: Allocator,
    locator: *Locator,
    cwd: []const u8,
    proof: manifest.Proof,
    property: cbmc.Property,
) !void {
    const level = if (proof.should_fail) "note" else "error";
    const status = if (property.status == .failure) "" else " (not decided)";
    const leak = report_place.is_leak(property);
    const check = if (leak) report_place.leak_check else property.check;
    const message = if (leak) report_place.leak_message else if (std.mem.eql(u8, check, "unwind")) unwind_message else property.message;
    const hint = if (std.mem.eql(u8, check, no_body_check)) no_body_hint else "";
    try write_place(out, cwd, try report_place.place_of(locator, property));
    try out.print(": {s}: [{s}] {s}{s}{s}\n", .{ level, check, message, hint, status });
    try report_inputs.write_inputs(out, arena, cwd, locator.library, proof.automatic_function, property.trace);
    try write_calls(out, locator, cwd, property);
}

/// Writes why a failed proof has no replay, when it has none for a reason of the proof.
fn write_no_replay(out: *Io.Writer, proof: manifest.Proof, no_body: bool) !void {
    if (proof.stubs > 0) {
        try out.print("    replay: none, since a test cannot apply the stubs of the proof\n", .{});
    } else if (no_body) {
        try out.print("    replay: none, since the proof calls a function with no body\n", .{});
    }
}

/// Whether a check of `properties` fails at a call to a function with no body.
fn calls_no_body(properties: []const cbmc.Property) bool {
    for (properties) |property| {
        if (property.status == .failure and std.mem.eql(u8, property.check, no_body_check)) return true;
    }
    return false;
}

/// Writes the replay of a failed property, when it has one, and returns whether it wrote one.
fn write_replay(out: *Io.Writer, arena: Allocator, proof: manifest.Proof, property: cbmc.Property) !bool {
    if (property.status != .failure or !replay.replays(property)) return false;
    const values = try replay.values_of(arena, property.trace) orelse return false;
    try replay.write(out, proof, values);
    return true;
}

/// The checks whose place is in Zig source: sapo's, and CBMC's own in code that maps to Zig. A
/// reach check is no check of the code, so the count leaves it out (decision 38).
fn zig_checks(outcome: cbmc.Outcome) usize {
    var count: usize = 0;
    for (outcome.properties) |property| {
        if (std.mem.endsWith(u8, property.path, ".zig") and !is_reach(property)) count += 1;
    }
    return count;
}

pub fn write_place(out: *Io.Writer, cwd: []const u8, place: Place) !void {
    try out.print("{s}:{d}", .{ shortened(cwd, place.path), place.line });
    if (place.column != 0) try out.print(":{d}", .{place.column});
}

/// The marks at the end of the first line of a proof's report.
const Marks = struct {
    /// The object bits of a run after the first ran out of objects (decision 57).
    object_bits: ?u32 = null,
    /// Whether the result came from the cache (decision 36).
    cached: bool = false,
};

/// Writes the first line of a proof's report: its verdict, its time, the count of its checks and
/// the peak memory of its run of CBMC, in MiB rounded up (decision 19), then `object_bits_mark`
/// and `cached_mark` where `marks` holds them.
fn write_header(out: *Io.Writer, name: []const u8, verdict: Verdict, seconds: f64, count: usize, peak_bytes: u64, marks: Marks) !void {
    const peak_mib = std.math.divCeil(u64, peak_bytes, memory.mib_bytes) catch unreachable;
    try out.print("sapo: {s}: {s} in {d:.2} s, {d} {s}, {d} MiB", .{
        name, verdict.text(), seconds, count, if (count == 1) "check" else "checks", peak_mib,
    });
    if (marks.object_bits) |bits| try out.print(object_bits_mark, .{bits});
    try out.print("{s}\n", .{if (marks.cached) cached_mark else ""});
}

/// The end of the first line of a proof whose result came from the cache (decision 36).
pub const cached_mark = ", from the cache";
/// The mark of a proof that ran again at more object bits, with the bits of the run that the
/// report gives (decision 57).
pub const object_bits_mark = ", at {d} object bits";

/// The calls that led to the failure, the innermost first, for each function that maps to Zig.
fn write_calls(out: *Io.Writer, locator: *Locator, cwd: []const u8, property: cbmc.Property) !void {
    var buffer: [calls_max]Call = undefined;
    const calls = active_calls(property.trace, &buffer);
    // An automatic proof is sapo's code, so its calls start at the function that it proves.
    const first = report_place.first_call(property.trace);
    var path = property.path;
    var line = property.line;
    var index = calls.len;
    while (index > first) {
        index -= 1;
        const call = calls[index];
        if (try locator.of_c_name(call.function)) |function| {
            // A step of a contract is sapo's code, as the calls outside `first` are.
            if (!report_place.is_contract_step(function)) try out.print("    in {s} at {s}:{d}\n", .{ function.name, shortened(cwd, path), line });
        }
        path = call.path;
        line = call.line;
    }
}

pub fn shortened(cwd: []const u8, path: []const u8) []const u8 {
    if (cwd.len == 0 or !std.mem.startsWith(u8, path, cwd)) return path;
    const rest = path[cwd.len..];
    if (rest.len == 0 or rest[0] != std.fs.path.sep) return path;
    return rest[1..];
}

// Tests.

const testing = std.testing;

test "shortened gives a path from cwd" {
    try testing.expectEqualStrings("examples/basic.zig", shortened("/home/sapo", "/home/sapo/examples/basic.zig"));
    try testing.expectEqualStrings("/home/sapology/a.zig", shortened("/home/sapo", "/home/sapology/a.zig"));
}

test "write_failure names CBMC's check of a leak [leak], at the line of the proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const proof: locate.Function = .{ .name = "proof_a", .path = "/w/p.zig", .decl_line = 12, .last_line = 14, .source = undefined, .node = undefined };
    try locator.functions.put(arena, "p_proof_a__1", proof);
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "p_proof_a__1", .path = "/w/proofs.sapo.c", .line = 633 },
        .{ .kind = .@"return", .function = "p_proof_a__1", .path = "/w/p.zig", .line = 14 },
        .{ .kind = .failure, .function = "", .path = "", .line = 0 },
    };
    const property: cbmc.Property = .{
        .id = "__CPROVER__start.memory-leak.1",
        .check = "memory-leak",
        .column = 0,
        .message = "dynamically allocated memory never freed in __CPROVER_memory_leak == NULL",
        .path = "",
        .line = 0,
        .function = "__CPROVER__start",
        .status = .failure,
        .trace = &trace,
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_failure(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = false }, property);
    try testing.expectEqualStrings("p.zig:12: error: [leak] the proof ends with memory that it allocated and did not free\n", out.buffered());
}

test "write_calls passes over a step of a contract that an automatic proof calls" {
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
    try write_calls(&out, &locator, "/w", property);
    try testing.expectEqualStrings("    in old at proofs.zig:10\n", out.buffered());
}

test "write_inputs puts an input of sapo.allocator at the line of the allocator's caller" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const value = "goto_symex$$return_value$$sapo_nondet_bool";
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "p_proof_a__1", .path = "/w/proofs.sapo.c", .line = 633 },
        .{ .kind = .call, .function = "mem_Allocator_dupe__2", .path = "/w/p.zig", .line = 56 },
        .{ .kind = .call, .function = "sapo_allocator_alloc__3", .path = "/lib/std/mem/Allocator.zig", .line = 142 },
        .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/s/sapo_allocator.zig", .line = 26 },
        .{ .kind = .@"return", .function = "sapo_nondet_bool", .path = "/w/proofs.sapo.c", .line = 20 },
        .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = value, .value = "FALSE", .binary = "00000000" },
        .{ .kind = .@"return", .function = "sapo_allocator_alloc__3", .path = "/s/sapo_allocator.zig", .line = 31 },
        .{ .kind = .@"return", .function = "mem_Allocator_dupe__2", .path = "/lib/std/mem/Allocator.zig", .line = 456 },
        .{ .kind = .call, .function = "mem_Allocator_dupe__2", .path = "/w/p.zig", .line = 57 },
        .{ .kind = .call, .function = "sapo_allocator_alloc__3", .path = "/lib/std/mem/Allocator.zig", .line = 142 },
        .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/s/sapo_allocator.zig", .line = 26 },
        .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = value, .value = "TRUE", .binary = "00001000" },
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try report_inputs.write_inputs(&out, arena_state.allocator(), "/w", "/lib/std", "", &trace);
    try testing.expectEqualStrings(
        \\    input bool = FALSE at p.zig:56
        \\    input bool = TRUE at p.zig:57
        \\
    , out.buffered());
}

test "write_proof leaves out an undecided check at the line of a check that fails" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const failed: cbmc.Property = .{
        .id = "p.pointer_dereference.1",
        .check = "pointer_dereference",
        .column = 0,
        .message = "dereference failure: deallocated dynamic object in *t0",
        .path = "/w/p.zig",
        .line = 29,
        .function = "p",
        .status = .failure,
        .trace = &.{},
    };
    var same_line = failed;
    same_line.check = "assert";
    same_line.column = 16;
    same_line.message = "the item keeps its value";
    same_line.status = .unknown;
    var other_line = same_line;
    other_line.line = 30;
    var other_file = same_line;
    other_file.path = "/w/q.zig";
    var cover = failed;
    cover.check = "cover";
    cover.line = 30;
    const properties: []const cbmc.Property = &.{ same_line, failed, other_line, other_file, cover };
    const outcome: cbmc.Outcome = .{ .properties = properties, .errors = &.{}, .complete = true };
    var buffer: [2048]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    _ = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = true }, outcome, 0.5);
    const text = out.buffered();
    try testing.expectEqual(1, std.mem.count(u8, text, "p.zig:29"));
    try testing.expectEqual(1, std.mem.count(u8, text, "p.zig:30:16: note: [assert] the item keeps its value (not decided)\n"));
    try testing.expectEqual(1, std.mem.count(u8, text, "q.zig:29:16: note: [assert] the item keeps its value (not decided)\n"));
}

test "write_proof counts no reach check, and writes no failure of a reach check that an input reaches" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const reached: cbmc.Property = .{
        .id = "p.assertion.1",
        .check = "reach",
        .column = 16,
        .message = "the item keeps its value",
        .path = "/w/p.zig",
        .line = 29,
        .function = "p",
        .status = .failure,
        .trace = &.{},
    };
    var undecided = reached;
    undecided.check = "assert";
    undecided.status = .unknown;
    var held = undecided;
    held.status = .success;
    const outcome: cbmc.Outcome = .{ .properties = &.{ reached, undecided, held }, .errors = &.{}, .complete = true };
    var buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    _ = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = false }, outcome, 0.5);
    const text = out.buffered();
    try testing.expectEqual(1, std.mem.count(u8, text, "sapo: proof_a: NOT DECIDED in 0.50 s, 2 checks, "));
    // The reach check fails, but it is no failure, so the undecided assert at its line stays.
    try testing.expectEqual(1, std.mem.count(u8, text, "p.zig:29:16: error: [assert] the item keeps its value (not decided)\n"));
    try testing.expectEqual(0, std.mem.count(u8, text, "reach"));
}

test "write_header names one check and more as checks, gives the peak in MiB rounded up, and marks the bits of a run again and a result from the cache" {
    var buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_header(&out, "proof_a", .proved, 0.5, 1, 412 * memory.mib_bytes, .{});
    try write_header(&out, "proof_b", .failed, 2, 3, 412 * memory.mib_bytes + 1, .{});
    try write_header(&out, "proof_c", .proved, 0.26, 4, 37 * memory.mib_bytes, .{ .cached = true });
    try write_header(&out, "proof_d", .proved, 3.1, 4, 37 * memory.mib_bytes, .{ .object_bits = 12 });
    try write_header(&out, "proof_e", .failed, 0.1, 2, 37 * memory.mib_bytes, .{ .object_bits = 16, .cached = true });
    try testing.expectEqualStrings(
        \\sapo: proof_a: PROVED in 0.50 s, 1 check, 412 MiB
        \\sapo: proof_b: FAILED in 2.00 s, 3 checks, 413 MiB
        \\sapo: proof_c: PROVED in 0.26 s, 4 checks, 37 MiB, from the cache
        \\sapo: proof_d: PROVED in 3.10 s, 4 checks, 37 MiB, at 12 object bits
        \\sapo: proof_e: FAILED in 0.10 s, 2 checks, 37 MiB, at 16 object bits, from the cache
        \\
    , out.buffered());
}

test "write_proof prints a replay for an unexpected failure alone, through its namespace" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const value = "goto_symex$$return_value$$sapo_nondet_u32";
    const trace = [_]cbmc.Step{
        .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = value, .value = "7u", .binary = "00000000000000000000000000000111" },
    };
    const property: cbmc.Property = .{
        .id = "p.assertion.1",
        .check = "integer_overflow",
        .column = 5,
        .message = "integer overflow",
        .path = "/w/p.zig",
        .line = 3,
        .function = "p",
        .status = .failure,
        .trace = &trace,
    };
    const outcome: cbmc.Outcome = .{ .properties = &.{ property, property }, .errors = &.{}, .complete = true };
    var buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    const failed = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = false }, outcome, 0.5);
    try testing.expectEqual(.failed, failed);
    const text = out.buffered();
    try testing.expectEqual(1, std.mem.count(u8, text, "sapo.replay(proof_a, &.{ 0x7 });"));
    out = .fixed(&buffer);
    const expected = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = true }, outcome, 0.5);
    try testing.expectEqual(.failed_as_expected, expected);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "replay") == null);
    out = .fixed(&buffer);
    _ = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = false, .stubs = 1 }, outcome, 0.5);
    try testing.expect(std.mem.indexOf(u8, out.buffered(), "sapo.replay(") == null);
    try testing.expectEqual(1, std.mem.count(u8, out.buffered(), "replay: none, since a test cannot apply the stubs of the proof"));
    out = .fixed(&buffer);
    _ = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = false, .namespace = "proofs" }, outcome, 0.5);
    try testing.expectEqual(1, std.mem.count(u8, out.buffered(), "sapo.replay(proofs.proof_a, &.{ 0x7 });"));
}

test "write_proof adds the stub to a call with no body, and writes no replay" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const assertion: cbmc.Property = .{ .id = "p.assertion.1", .check = "assert", .column = 5, .message = "the result is zero", .path = "/w/p.zig", .line = 4, .function = "p", .status = .failure, .trace = &.{} };
    const no_body: cbmc.Property = .{ .id = "p.no-body.c_fill", .check = no_body_check, .column = 0, .message = "no body for callee c_fill", .path = "/w/p.zig", .line = 3, .function = "p", .status = .failure, .trace = &.{} };
    const outcome: cbmc.Outcome = .{ .properties = &.{ assertion, no_body }, .errors = &.{}, .complete = true };
    var buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    _ = try write_proof(&out, arena, &locator, "/w", .{ .name = "proof_a", .unwind = null, .should_fail = false }, outcome, 0.5);
    const text = out.buffered();
    try testing.expect(std.mem.indexOf(u8, text, "[no-body] no body for callee c_fill; give the proof a stub of it with sapo.stub\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "sapo.replay(") == null);
    try testing.expectEqual(1, std.mem.count(u8, text, "replay: none, since the proof calls a function with no body"));
}

test {
    _ = report_reach;
}
