//! Where the report puts a property: its own place, or the place of a call that leads to it. A
//! clause of a contract fails inside sapo's contract code (decision 15). A check of
//! `sapo.allocator` fails inside the allocator, and a leak fails after the proof returns
//! (decision 26).

const std = @import("std");
const cbmc = @import("cbmc.zig");
const checks = @import("checks.zig");
const locate = @import("locate.zig");
const Locator = locate.Locator;

/// The deepest call chain that a failure prints.
pub const calls_max = 32;

/// CBMC's class of the check that `--memory-leak-check` adds, and sapo's name and message for it.
pub const memory_leak_class = "memory-leak";
pub const leak_check = "leak";
pub const leak_message = "the proof ends with memory that it allocated and did not free";

/// The prefix of the C name of each function of `src/sapo_allocator.zig`, which the C backend
/// names after the file, and the externs of the allocator, which the prelude gives a body.
const allocator_prefix = "sapo_allocator_";
const allocator_externs = [_][]const u8{ "sapo_malloc", "sapo_free", "sapo_object_size" };
/// The file of `sapo.allocator`, whose calls the place of a check of the allocator passes over.
const allocator_file = "sapo_allocator.zig";

/// Where the report puts a property: a path, a line, and a column, or 0 when it has none.
pub const Place = struct {
    path: []const u8,
    line: u32,
    column: u32,
};

/// A call that is under way where a trace fails: the function it entered, and where it was made.
pub const Call = struct { function: []const u8, path: []const u8, line: u32 };

/// The place that CBMC gives `property`.
pub fn own(property: cbmc.Property) Place {
    return .{ .path = property.path, .line = property.line, .column = property.column };
}

/// Whether `property` is CBMC's check of a leak.
pub fn is_leak(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, memory_leak_class);
}

/// The place of `property`. A failed `requires` names the line of the function under contract,
/// and a failed `ensures` names the call to `check`. A check of the allocator names the line of
/// its caller outside sapo and Zig's standard library, and a leak names the line of the proof.
pub fn place_of(locator: *Locator, property: cbmc.Property) !Place {
    if (is_leak(property)) return try proof_place(locator, property.trace) orelse own(property);
    var buffer: [calls_max]Call = undefined;
    const calls = active_calls(property.trace, &buffer);
    if (is_clause(property)) return clause_place(calls, property.path) orelse own(property);
    if (is_allocator(property.function)) return caller_place(calls, locator.library) orelse own(property);
    return own(property);
}

/// The calls under way where `trace` fails, the outermost first, at most `calls_max` of them.
pub fn active_calls(trace: []const cbmc.Step, buffer: *[calls_max]Call) []const Call {
    var calls_len: usize = 0;
    for (trace) |step| {
        switch (step.kind) {
            .call => {
                if (calls_len < calls_max) buffer[calls_len] = .{ .function = step.function, .path = step.path, .line = step.line };
                calls_len += 1;
            },
            .@"return" => calls_len -|= 1,
            .failure => break,
            .assignment => {},
        }
    }
    return buffer[0..@min(calls_len, calls_max)];
}

fn is_clause(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, checks.requires_check) or
        std.mem.eql(u8, property.check, checks.ensures_check);
}

fn is_allocator(function: []const u8) bool {
    if (std.mem.startsWith(u8, function, allocator_prefix)) return true;
    for (allocator_externs) |name| {
        if (std.mem.eql(u8, function, name)) return true;
    }
    return false;
}

/// The innermost call made in a Zig file other than `path`, the file of the clause.
fn clause_place(calls: []const Call, path: []const u8) ?Place {
    var index = calls.len;
    while (index > 0) {
        index -= 1;
        const call = calls[index];
        if (std.mem.endsWith(u8, call.path, ".zig") and !std.mem.eql(u8, call.path, path)) {
            return .{ .path = call.path, .line = call.line, .column = 0 };
        }
    }
    return null;
}

/// The innermost call made in a Zig file outside the allocator and outside `library`. A call
/// that the prelude makes is in C, so the search passes over it too.
fn caller_place(calls: []const Call, library: []const u8) ?Place {
    var index = calls.len;
    while (index > 0) {
        index -= 1;
        const call = calls[index];
        if (!std.mem.endsWith(u8, call.path, ".zig")) continue;
        if (std.mem.eql(u8, std.fs.path.basename(call.path), allocator_file)) continue;
        if (is_inside(call.path, library)) continue;
        return .{ .path = call.path, .line = call.line, .column = 0 };
    }
    return null;
}

fn is_inside(path: []const u8, directory: []const u8) bool {
    if (directory.len == 0 or !std.mem.startsWith(u8, path, directory)) return false;
    return path.len > directory.len and path[directory.len] == std.fs.path.sep;
}

/// The line of the declaration of the proof: the first function of the trace that is a Zig
/// function. A leak fails after the proof returns, so no call is under way there.
fn proof_place(locator: *Locator, trace: []const cbmc.Step) !?Place {
    for (trace) |step| {
        if (step.kind != .call) continue;
        const function = try locator.of_c_name(step.function) orelse continue;
        return .{ .path = function.path, .line = function.decl_line, .column = 0 };
    }
    return null;
}

// Tests.

const testing = std.testing;

fn failed_property(check: []const u8, path: []const u8, line: u32, function: []const u8, trace: []const cbmc.Step) cbmc.Property {
    return .{
        .id = "p.assertion.1",
        .check = check,
        .column = 0,
        .message = "m",
        .path = path,
        .line = line,
        .function = function,
        .status = .failure,
        .trace = trace,
    };
}

test "place_of puts a clause of a contract at the innermost call outside the contract code" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var locator: Locator = try .init(arena_state.allocator(), testing.io, &.{});
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "sapo_proof_a", .path = "", .line = 0 },
        .{ .kind = .call, .function = "f_proof_a__1", .path = "/w/root.c", .line = 20 },
        .{ .kind = .call, .function = "f_helper__2", .path = "/w/f.zig", .line = 30 },
        .{ .kind = .@"return", .function = "f_helper__2", .path = "/w/f.zig", .line = 31 },
        .{ .kind = .call, .function = "f_midpoint__3", .path = "/w/f.zig", .line = 91 },
        .{ .kind = .call, .function = "sapo_contract_stand_in__4", .path = "/w/f.zig", .line = 39 },
        .{ .kind = .call, .function = "sapo_contract_abstraction__5", .path = "/w/proofs.sapo.c", .line = 2170 },
        .{ .kind = .failure, .function = "sapo_contract_abstraction__5", .path = "/w/proofs.sapo.c", .line = 2180 },
    };
    var property = failed_property("requires", "/w/proofs.sapo.c", 2180, "sapo_contract_abstraction__5", &trace);
    try expect_place(.{ .path = "/w/f.zig", .line = 39, .column = 0 }, try place_of(&locator, property));
    property.check = "ensures";
    property.path = "/w/sapo_contract.zig";
    try expect_place(.{ .path = "/w/f.zig", .line = 39, .column = 0 }, try place_of(&locator, property));
    // With no call outside the file of the clause in a Zig file, the clause keeps its place.
    property.path = "/w/f.zig";
    try expect_place(.{ .path = "/w/f.zig", .line = 2180, .column = 0 }, try place_of(&locator, property));
    property.check = "assert";
    property.path = "/w/proofs.sapo.c";
    property.column = 4;
    try expect_place(.{ .path = "/w/proofs.sapo.c", .line = 2180, .column = 4 }, try place_of(&locator, property));
}

test "place_of puts a check of the allocator at its caller outside sapo and the standard library" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var locator: Locator = try .init(arena_state.allocator(), testing.io, &.{});
    locator.library = "/lib/std";
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "proofs_proof_a__1", .path = "/w/proofs.sapo.c", .line = 633 },
        .{ .kind = .call, .function = "mem_Allocator_destroy__2", .path = "/w/proofs.zig", .line = 29 },
        .{ .kind = .call, .function = "sapo_allocator_free__3", .path = "/lib/std/mem/Allocator.zig", .line = 160 },
        .{ .kind = .call, .function = "sapo_free", .path = "/s/src/sapo_allocator.zig", .line = 45 },
        .{ .kind = .call, .function = "free", .path = "/w/proofs.sapo.c", .line = 5997 },
        .{ .kind = .failure, .function = "free", .path = "<builtin-library-free>", .line = 20 },
    };
    const caller: Place = .{ .path = "/w/proofs.zig", .line = 29, .column = 0 };
    var property = failed_property("precondition_instance", "/w/proofs.sapo.c", 5997, "sapo_free", &trace);
    try expect_place(caller, try place_of(&locator, property));
    property = failed_property("assert", "/s/src/sapo_allocator.zig", 44, "sapo_allocator_free__3", trace[0..3]);
    property.column = 16;
    try expect_place(caller, try place_of(&locator, property));
    // A check outside the allocator keeps its place.
    property.function = "sapo_allocated__4";
    try expect_place(own(property), try place_of(&locator, property));
    // With no call outside the allocator and the library, the check keeps its place.
    property = failed_property("assert", "/s/src/sapo_allocator.zig", 44, "sapo_allocator_free__3", trace[2..3]);
    try expect_place(own(property), try place_of(&locator, property));
}

test "place_of puts a leak at the line of the proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const proof: locate.Function = .{ .name = "proof_a", .path = "/w/proofs.zig", .decl_line = 38, .last_line = 40, .source = undefined, .node = undefined };
    try locator.functions.put(arena, "proofs_proof_a__1", proof);
    try locator.functions.put(arena, "sapo_proof_a", null);
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "sapo_proof_a", .path = "/w/proofs.sapo.c", .line = 631 },
        .{ .kind = .call, .function = "proofs_proof_a__1", .path = "/w/proofs.sapo.c", .line = 633 },
        .{ .kind = .@"return", .function = "proofs_proof_a__1", .path = "/w/proofs.zig", .line = 40 },
        .{ .kind = .@"return", .function = "sapo_proof_a", .path = "/w/proofs.sapo.c", .line = 635 },
        .{ .kind = .failure, .function = "", .path = "", .line = 0 },
    };
    const property = failed_property(memory_leak_class, "", 0, "__CPROVER__start", &trace);
    try expect_place(.{ .path = "/w/proofs.zig", .line = 38, .column = 0 }, try place_of(&locator, property));
    // A trace with no Zig function keeps the leak's own place.
    try expect_place(own(property), try place_of(&locator, failed_property(memory_leak_class, "", 0, "", trace[0..1])));
}

test "is_inside reads a directory, not a prefix of a name" {
    try testing.expect(is_inside("/lib/std/mem.zig", "/lib/std"));
    try testing.expect(!is_inside("/lib/stdx/mem.zig", "/lib/std"));
    try testing.expect(!is_inside("/lib/std", "/lib/std"));
    try testing.expect(!is_inside("/lib/std/mem.zig", ""));
}

fn expect_place(expected: Place, actual: Place) !void {
    try testing.expectEqualStrings(expected.path, actual.path);
    try testing.expectEqual(expected.line, actual.line);
    try testing.expectEqual(expected.column, actual.column);
}
