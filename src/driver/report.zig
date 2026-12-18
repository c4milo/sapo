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

/// What the report says for CBMC's unwinding assertion: a loop ran past the proof's bound.
pub const unwind_message = "a loop here can run more times than the proof's .unwind allows";

pub const Verdict = report_verdict.Verdict;
const verdict_of = report_verdict.verdict_of;
const is_cover = report_verdict.is_cover;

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
    try write_header(out, proof.name, verdict, seconds, zig_checks(outcome), outcome.peak_bytes);
    for (outcome.errors) |text| try out.print("sapo: cbmc: {s}\n", .{std.mem.trimEnd(u8, text, "\n")});
    // One replay for the proof: a native run stops at its first failure. A test cannot apply the
    // stubs of a proof, so a proof with stubs gets none (decision 15).
    var replay_written = verdict != .failed or proof.stubs > 0;
    const failed = try failed_places(arena, locator, outcome.properties);
    for (outcome.properties) |property| {
        if (is_cover(property)) {
            try write_cover(out, cwd, property);
            continue;
        }
        if (property.status == .success) continue;
        if (property.status != .failure and shares_line(try report_place.place_of(locator, property), failed)) continue;
        try write_failure(out, arena, locator, cwd, proof.should_fail, property);
        if (!replay_written) replay_written = try write_replay(out, arena, proof, property);
    }
    if (verdict == .failed and proof.stubs > 0) {
        try out.print("    replay: none, since a test cannot apply the stubs of the proof\n", .{});
    }
    return verdict;
}

/// The places of the checks that fail. The report leaves out an undecided check at the line of
/// one of them: CBMC leaves undecided the other checks of a read that fails, such as a read of
/// freed memory, and each one names the line of the failure again.
fn failed_places(arena: Allocator, locator: *Locator, properties: []const cbmc.Property) ![]const Place {
    var places: std.ArrayList(Place) = .empty;
    for (properties) |property| {
        if (property.status != .failure or is_cover(property)) continue;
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
    should_fail: bool,
    property: cbmc.Property,
) !void {
    const level = if (should_fail) "note" else "error";
    const status = if (property.status == .failure) "" else " (not decided)";
    const leak = report_place.is_leak(property);
    const check = if (leak) report_place.leak_check else property.check;
    const message = if (leak) report_place.leak_message else if (std.mem.eql(u8, check, "unwind")) unwind_message else property.message;
    try write_place(out, cwd, try report_place.place_of(locator, property));
    try out.print(": {s}: [{s}] {s}{s}\n", .{ level, check, message, status });
    try write_inputs(out, arena, cwd, locator.library, property.trace);
    try write_calls(out, locator, cwd, property);
}

/// Writes the replay of a failed property, when it has one, and returns whether it wrote one.
fn write_replay(out: *Io.Writer, arena: Allocator, proof: manifest.Proof, property: cbmc.Property) !bool {
    if (property.status != .failure or !replay.replays(property)) return false;
    const values = try replay.values_of(arena, property.trace) orelse return false;
    try replay.write(out, proof.name, proof.namespace, values);
    return true;
}

/// The checks whose place is in Zig source: sapo's, and CBMC's own in code that maps to Zig.
fn zig_checks(outcome: cbmc.Outcome) usize {
    var count: usize = 0;
    for (outcome.properties) |property| {
        if (std.mem.endsWith(u8, property.path, ".zig")) count += 1;
    }
    return count;
}

fn write_place(out: *Io.Writer, cwd: []const u8, place: Place) !void {
    try out.print("{s}:{d}", .{ shortened(cwd, place.path), place.line });
    if (place.column != 0) try out.print(":{d}", .{place.column});
}

/// Writes the line of a proof's verdict, its time, the count of its checks and the peak memory of
/// its run of CBMC, in MiB rounded up (decision 19).
fn write_header(out: *Io.Writer, name: []const u8, verdict: Verdict, seconds: f64, count: usize, peak_bytes: u64) !void {
    const peak_mib = std.math.divCeil(u64, peak_bytes, memory.mib_bytes) catch unreachable;
    try out.print("sapo: {s}: {s} in {d:.2} s, {d} {s}, {d} MiB\n", .{ name, verdict.text(), seconds, count, if (count == 1) "check" else "checks", peak_mib });
}

/// Each value that `any` gave on the way to the failure, in order, where the proof asked for it.
/// CBMC writes the value inside the prelude's `sapo_nondet_` function, so the place is the call's.
fn write_inputs(out: *Io.Writer, arena: Allocator, cwd: []const u8, library: []const u8, trace: []const cbmc.Step) !void {
    const inputs = try inputs_of(arena, library, trace);
    var start: usize = 0;
    while (start < inputs.len) {
        var end = start + 1;
        while (end < inputs.len and inputs[end].same_call(inputs[start])) end += 1;
        try write_run(out, cwd, inputs[start..end]);
        start = end;
    }
}

/// One value that a `sapo_nondet_` function gave, and the line of its call.
const Input = struct {
    type_name: []const u8,
    value: []const u8,
    binary: []const u8,
    path: []const u8,
    line: u32,

    /// Whether `other` came from the same line, with the same type: `sapo.any` of an array gives
    /// one input for each element.
    fn same_call(input: Input, other: Input) bool {
        return input.line == other.line and std.mem.eql(u8, input.type_name, other.type_name) and
            std.mem.eql(u8, input.path, other.path);
    }
};

/// The inputs of a trace, in the order the proof took them. `library` is the directory of Zig's
/// standard library, which the place of an input of `sapo.allocator` passes over.
fn inputs_of(arena: Allocator, library: []const u8, trace: []const cbmc.Step) ![]const Input {
    const function_prefix = "sapo_nondet_";
    const value_prefix = "goto_symex$$return_value$$sapo_nondet_";
    var inputs: std.ArrayList(Input) = .empty;
    var stack: report_place.CallStack = .{};
    var place: Place = .{ .path = "", .line = 0, .column = 0 };
    for (trace) |step| {
        stack.follow(step);
        if (step.kind == .call and std.mem.startsWith(u8, step.function, function_prefix)) {
            place = stack.input_place(step, library);
        }
        if (step.kind != .assignment or !std.mem.startsWith(u8, step.lhs, value_prefix)) continue;
        try inputs.append(arena, .{
            .type_name = step.lhs[value_prefix.len..],
            .value = try value_text(arena, step.lhs[value_prefix.len..], step.value, step.binary),
            .binary = step.binary,
            .path = place.path,
            .line = place.line,
        });
    }
    return inputs.items;
}

/// Writes one input as `input u32 = 7 (0x7) at path:line`, and a run of more from one call as
/// `input u8 (3 values) = 41 c3 a9 at path:line`: bytes in hexadecimal, other values as they are.
/// A bool is `TRUE` or `FALSE` alone.
fn write_run(out: *Io.Writer, cwd: []const u8, run: []const Input) !void {
    const first = run[0];
    if (run.len == 1) {
        try out.print("    input {s} = {s}", .{ first.type_name, first.value });
        // CBMC gives a bool all the bits of a byte, and any of them can make it TRUE.
        const bool_input = std.mem.eql(u8, first.type_name, "bool");
        if (!bool_input) if (hexadecimal(first.binary)) |value| try out.print(" (0x{x})", .{value});
    } else {
        try out.print("    input {s} ({d} values) =", .{ first.type_name, run.len });
        const bytes = std.mem.eql(u8, first.type_name, "u8");
        for (run, 0..) |input, index| try write_value(out, input, bytes, index == 0);
    }
    if (first.path.len > 0) try out.print(" at {s}:{d}", .{ shortened(cwd, first.path), first.line });
    try out.writeByte('\n');
}

/// Writes one value of a run after its separator: a byte in two hexadecimal digits, and another
/// value as CBMC wrote it.
fn write_value(out: *Io.Writer, input: Input, bytes: bool, first: bool) !void {
    const separator = if (bytes or first) " " else ", ";
    if (bytes) {
        if (hexadecimal(input.binary)) |value| return out.print("{s}{x:0>2}", .{ separator, value });
    }
    try out.print("{s}{s}", .{ separator, input.value });
}

/// The calls that led to the failure, the innermost first, for each function that maps to Zig.
fn write_calls(out: *Io.Writer, locator: *Locator, cwd: []const u8, property: cbmc.Property) !void {
    var buffer: [calls_max]Call = undefined;
    const calls = active_calls(property.trace, &buffer);
    var path = property.path;
    var line = property.line;
    var index = calls.len;
    while (index > 0) {
        index -= 1;
        const call = calls[index];
        if (try locator.of_c_name(call.function)) |function| {
            try out.print("    in {s} at {s}:{d}\n", .{ function.name, shortened(cwd, path), line });
        }
        path = call.path;
        line = call.line;
    }
}

/// The text of an input: the decimal of the bits of an unsigned integer, and CBMC's text of a
/// `bool`. CBMC writes some integers as the C expression that gave them, as
/// `sizeof(struct arr_10_u8_1286) /*10ul*/`, but their bits are exact.
fn value_text(arena: Allocator, type_name: []const u8, value: []const u8, binary: []const u8) Allocator.Error![]const u8 {
    if (std.mem.startsWith(u8, type_name, "u")) {
        if (hexadecimal(binary)) |number| return std.fmt.allocPrint(arena, "{d}", .{number});
    }
    return literal(value);
}

/// `value` without the suffix that CBMC writes after a C integer literal.
fn literal(value: []const u8) []const u8 {
    return std.mem.trimEnd(u8, value, "uUlL");
}

/// The value of a bit string of at most 64 bits, highest first.
fn hexadecimal(binary: []const u8) ?u64 {
    if (binary.len == 0 or binary.len > 64 or binary.len == 1) return null;
    return std.fmt.parseInt(u64, binary, 2) catch null;
}

pub fn shortened(cwd: []const u8, path: []const u8) []const u8 {
    if (cwd.len == 0 or !std.mem.startsWith(u8, path, cwd)) return path;
    const rest = path[cwd.len..];
    if (rest.len == 0 or rest[0] != std.fs.path.sep) return path;
    return rest[1..];
}

// Tests.

const testing = std.testing;

test "literal, hexadecimal and shortened format a value and a path" {
    try testing.expectEqualStrings("2147483648", literal("2147483648u"));
    try testing.expectEqual(0x80, hexadecimal("10000000").?);
    try testing.expectEqual(null, hexadecimal("1"));
    try testing.expectEqualStrings("examples/basic.zig", shortened("/home/sapo", "/home/sapo/examples/basic.zig"));
    try testing.expectEqualStrings("/home/sapology/a.zig", shortened("/home/sapo", "/home/sapology/a.zig"));
}

test "write_inputs joins the inputs of one call, and writes bytes in hexadecimal" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const call: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u8", .path = "/w/p.zig", .line = 4, .lhs = "", .value = "", .binary = "" };
    const wide: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u32", .path = "/w/p.zig", .line = 9, .lhs = "", .value = "", .binary = "" };
    const byte = "goto_symex$$return_value$$sapo_nondet_u8";
    const word = "goto_symex$$return_value$$sapo_nondet_u32";
    const trace = [_]cbmc.Step{
        call, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = byte, .value = "241u", .binary = "11110001" },
        call, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = byte, .value = "10u", .binary = "00001010" },
        wide, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = word, .value = "7u", .binary = "00000000000000000000000000000111" },
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena, "/w", "", &trace);
    try testing.expectEqualStrings(
        \\    input u8 (2 values) = f1 0a at p.zig:4
        \\    input u32 = 7 (0x7) at p.zig:9
        \\
    , out.buffered());
}

test "write_inputs gives an integer from its bits where CBMC writes it as a C expression" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const long: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u64", .path = "/w/p.zig", .line = 20 };
    const short: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u16", .path = "/w/p.zig", .line = 21 };
    const flag: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/w/p.zig", .line = 22 };
    const prefix = "goto_symex$$return_value$$sapo_nondet_";
    const ten = "0000000000000000000000000000000000000000000000000000000000001010";
    const trace = [_]cbmc.Step{
        long,  .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u64", .value = "sizeof(struct arr_10_u8_1286) /*10ul*/ ", .binary = ten },
        short, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u16", .value = "3u", .binary = "0000000000000011" },
        short, .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "u16", .value = "sizeof(int [75]) /*300ul*/ ", .binary = "0000000100101100" },
        flag,  .{ .kind = .assignment, .function = "", .path = "", .line = 0, .lhs = prefix ++ "bool", .value = "TRUE", .binary = "00001000" },
    };
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_inputs(&out, arena_state.allocator(), "/w", "", &trace);
    try testing.expectEqualStrings(
        \\    input u64 = 10 (0xa) at p.zig:20
        \\    input u16 (2 values) = 3, 300 at p.zig:21
        \\    input bool = TRUE at p.zig:22
        \\
    , out.buffered());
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
    try write_failure(&out, arena, &locator, "/w", false, property);
    try testing.expectEqualStrings("p.zig:12: error: [leak] the proof ends with memory that it allocated and did not free\n", out.buffered());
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
    try write_inputs(&out, arena_state.allocator(), "/w", "/lib/std", &trace);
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

test "write_header names one check and more as checks, and gives the peak in MiB rounded up" {
    var buffer: [128]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write_header(&out, "proof_a", .proved, 0.5, 1, 412 * memory.mib_bytes);
    try write_header(&out, "proof_b", .failed, 2, 3, 412 * memory.mib_bytes + 1);
    try testing.expectEqualStrings(
        \\sapo: proof_a: PROVED in 0.50 s, 1 check, 412 MiB
        \\sapo: proof_b: FAILED in 2.00 s, 3 checks, 413 MiB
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
