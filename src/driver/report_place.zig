//! Where the report puts a property: its own place, or the place of a call that leads to it. A
//! clause of a contract fails inside sapo's contract code (decision 15). A check of
//! `sapo.allocator` fails inside the allocator, and a leak fails after the proof returns (decision
//! 26). A copy with `.copy_len_max` and a fill write inside sapo's C (decisions 65 and 67).

const std = @import("std");
const cbmc = @import("cbmc.zig");
const checks = @import("checks.zig");
const copies = @import("copies.zig");
const locate = @import("locate.zig");
const rewrite_contract = @import("rewrite_contract.zig");
const rewrite_nondet = @import("rewrite_nondet.zig");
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
/// The files of `sapo.allocator` and of the fills, whose calls the place of a check passes over.
const allocator_file = "sapo_allocator.zig";
const fill_file = "sapo_composite.zig";

/// Where the report puts a property: a path, a line, and a column, or 0 when it has none.
pub const Place = struct {
    path: []const u8,
    line: u32,
    column: u32,
};

/// A call that is under way where a trace fails: the function it entered, and where it was made.
pub const Call = struct { function: []const u8, path: []const u8, line: u32 };

pub fn own(property: cbmc.Property) Place {
    return .{ .path = property.path, .line = property.line, .column = property.column };
}

/// The C function that an automatic proof calls just before it calls the function that it proves
/// (decision 31). The library names it `sapo_argument_0`.
pub const call_marker = "sapo_argument_0";

/// The file of `sapo.Contract`, and the names of its steps: the two that an automatic proof calls
/// around the function under the contract (decision 39), and the two that stand in for an inner
/// call of the function (decision 56).
const contract_file = "sapo_contract.zig";
const contract_steps = [_][]const u8{ "before_call", "after_call", "inner", "abstraction" };

/// Whether `function` is a step of a contract around its function or in its place. The report
/// passes over it, as the rewrite does, since it is sapo's code.
pub fn is_contract_step(function: locate.Function) bool {
    if (!std.mem.eql(u8, std.fs.path.basename(function.path), contract_file)) return false;
    for (contract_steps) |name| {
        if (std.mem.eql(u8, function.name, name)) return true;
    }
    return false;
}

/// The index of the step of `trace` that calls `call_marker`, or null.
fn marker_step(trace: []const cbmc.Step) ?usize {
    for (trace, 0..) |step, index| {
        if (step.kind == .call and std.mem.eql(u8, step.function, call_marker)) return index;
    }
    return null;
}

/// The index, among the calls under way at the failure of `trace`, of the call of the function
/// that an automatic proof proves: the depth of the call of `call_marker`, since the proof calls
/// that function next. The calls outside it are sapo's own. A trace with no marker gives 0.
pub fn first_call(trace: []const cbmc.Step) usize {
    var stack: CallStack = .{};
    for (trace) |step| {
        if (step.kind == .failure) break;
        if (step.kind == .call and std.mem.eql(u8, step.function, call_marker)) return stack.calls_len;
        stack.follow(step);
    }
    return 0;
}

/// Whether `property` is CBMC's check of a leak.
pub fn is_leak(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, memory_leak_class);
}

/// Whether `property` checks the rule of a type after the call of an automatic proof
/// (decision 32).
pub fn is_type_invariant(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, checks.type_invariant_check);
}

/// The place of `property`. A failed `requires` names the line of the function under contract,
/// and a failed `ensures` names the call to `check`. A check of the allocator names the line of
/// its caller outside sapo and Zig's standard library, and a leak names the line of the proof.
/// A check of an item of a copy names the line of the copy, and one of a fill the line of its caller.
/// An automatic proof is sapo's code, so its leak, its check of the rule of a type, and a clause
/// of its contract name the line of the function that it proves (decisions 31, 32 and 39).
pub fn place_of(locator: *Locator, property: cbmc.Property) !Place {
    const automatic_clause = is_clause(property) and marker_step(property.trace) != null;
    if (is_leak(property) or is_type_invariant(property) or automatic_clause) return try proof_place(locator, property.trace) orelse own(property);
    var buffer: [calls_max]Call = undefined;
    const calls = active_calls(property.trace, &buffer);
    if (is_clause(property)) return clause_place(calls, property.path) orelse own(property);
    if (is_allocator(property.function)) return caller_place(calls, locator.library) orelse own(property);
    if (copies.is_copy(property.function) or rewrite_nondet.is_fill(property.function)) return caller_place(calls, "") orelse own(property);
    return own(property);
}

/// The calls under way at a step of a trace, the outermost first. It holds the first `calls_max`
/// of them, and counts the rest.
pub const CallStack = struct {
    calls: [calls_max]Call = undefined,
    calls_len: usize = 0,

    /// Takes the call or the return of `step`.
    pub fn follow(stack: *CallStack, step: cbmc.Step) void {
        switch (step.kind) {
            .call => {
                if (stack.calls_len < calls_max) stack.calls[stack.calls_len] = .{ .function = step.function, .path = step.path, .line = step.line };
                stack.calls_len += 1;
            },
            .@"return" => stack.calls_len -|= 1,
            .failure, .assignment => {},
        }
    }

    /// The calls that the stack holds.
    pub fn held(stack: *const CallStack) []const Call {
        return stack.calls[0..@min(stack.calls_len, calls_max)];
    }

    /// The place of an input that `any` gave, where the last call is the call of its
    /// `sapo_nondet_` function: the line of that call. An input that `sapo.allocator` takes,
    /// whether an allocation fails, takes the line of the allocator's caller, as a check of the
    /// allocator does. A chain deeper than `calls_max` keeps the line of `step`, the last call.
    pub fn input_place(stack: *const CallStack, step: cbmc.Step, library: []const u8) Place {
        std.debug.assert(step.kind == .call and stack.calls_len > 0);
        const site: Place = .{ .path = step.path, .line = step.line, .column = 0 };
        if (stack.calls_len > calls_max) return site;
        if (!std.mem.eql(u8, std.fs.path.basename(step.path), allocator_file)) return site;
        return caller_place(stack.held(), library) orelse site;
    }
};

/// The calls under way where `trace` fails, the outermost first, at most `calls_max` of them.
pub fn active_calls(trace: []const cbmc.Step, buffer: *[calls_max]Call) []const Call {
    var stack: CallStack = .{};
    for (trace) |step| {
        if (step.kind == .failure) break;
        stack.follow(step);
    }
    const calls = stack.held();
    @memcpy(buffer[0..calls.len], calls);
    return buffer[0..calls.len];
}

fn is_clause(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, checks.requires_check) or
        std.mem.eql(u8, property.check, checks.ensures_check) or
        std.mem.eql(u8, property.check, checks.decreases_check);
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

/// The innermost call made in a Zig file outside the allocator, the fills and `library`. The search
/// passes over a call of the prelude too, since it is in C.
fn caller_place(calls: []const Call, library: []const u8) ?Place {
    var index = calls.len;
    while (index > 0) {
        index -= 1;
        const call = calls[index];
        if (!std.mem.endsWith(u8, call.path, ".zig")) continue;
        const file = std.fs.path.basename(call.path);
        if (std.mem.eql(u8, file, allocator_file) or std.mem.eql(u8, file, fill_file)) continue;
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
/// function. In an automatic proof, it is the function that the proof proves: the first one after
/// `call_marker` that the proof calls itself, other than a step of its contract. A call of a
/// dispatcher counts as a call of its function (decision 56). A leak fails after the proof
/// returns, and the check of a rule or of `ensures` after the function returns, so the call of
/// the function is not under way there.
fn proof_place(locator: *Locator, trace: []const cbmc.Step) !?Place {
    const marker = marker_step(trace) orelse return try first_function_place(locator, trace);
    var stack: CallStack = .{};
    for (trace[0..marker]) |step| stack.follow(step);
    const depth = stack.calls_len;
    for (trace[marker..]) |step| {
        defer stack.follow(step);
        if (step.kind != .call or stack.calls_len != depth) continue;
        const function = try locator.of_c_name(rewrite_contract.dispatched(step.function)) orelse continue;
        if (is_contract_step(function)) continue;
        return .{ .path = function.path, .line = function.decl_line, .column = 0 };
    }
    return null;
}

/// The line of the declaration of the first function of `trace` that is a Zig function.
fn first_function_place(locator: *Locator, trace: []const cbmc.Step) !?Place {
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
    property.check = "decreases";
    try expect_place(.{ .path = "/w/f.zig", .line = 39, .column = 0 }, try place_of(&locator, property));
    // With no call outside the file of the clause in a Zig file, the clause keeps its place.
    property.path = "/w/f.zig";
    try expect_place(.{ .path = "/w/f.zig", .line = 2180, .column = 0 }, try place_of(&locator, property));
    property.check = "assert";
    property.path = "/w/proofs.sapo.c";
    property.column = 4;
    try expect_place(.{ .path = "/w/proofs.sapo.c", .line = 2180, .column = 4 }, try place_of(&locator, property));
}

test "place_of puts a check of the allocator at its caller outside sapo and the library, and that of a copy at the copy" {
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
    // A copy that the library makes keeps its line, as each other check of the library does.
    const copy = [_]cbmc.Step{
        trace[1],
        .{ .kind = .call, .function = "sapo_move_slice_0", .path = "/lib/std/mem.zig", .line = 160 },
        .{ .kind = .call, .function = "sapo_copy_slice_0", .path = "/w/proofs.sapo.c", .line = 9000 },
    };
    property = failed_property("modifies", "/w/proofs.sapo.c", 8999, "sapo_copy_slice_0", &copy);
    try expect_place(.{ .path = "/lib/std/mem.zig", .line = 160, .column = 0 }, try place_of(&locator, property));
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
    // An automatic proof puts the leak at the function that it calls after the marker, and not
    // at sapo's proof.
    const sealed: locate.Function = .{ .name = "sealed", .path = "/w/bytes.zig", .decl_line = 12, .last_line = 20, .source = undefined, .node = undefined };
    try locator.functions.put(arena, "bytes_sealed__2", sealed);
    const automatic = [_]cbmc.Step{
        trace[1],
        .{ .kind = .call, .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 195 },
        .{ .kind = .@"return", .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 9 },
        .{ .kind = .call, .function = "bytes_sealed__2", .path = "/w/sapo_automatic.zig", .line = 196 },
    };
    try expect_place(.{ .path = "/w/bytes.zig", .line = 12, .column = 0 }, try place_of(&locator, failed_property(memory_leak_class, "", 0, "", &automatic)));
    // A trace with no Zig function keeps the leak's own place.
    try expect_place(own(property), try place_of(&locator, failed_property(memory_leak_class, "", 0, "", trace[0..1])));
}

test "place_of puts the rule of a type at the function that an automatic proof calls" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const narrow: locate.Function = .{ .name = "narrow", .path = "/w/ranges.zig", .decl_line = 27, .last_line = 30, .source = undefined, .node = undefined };
    try locator.functions.put(arena, "ranges_narrow__2", narrow);
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 195 },
        .{ .kind = .@"return", .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 9 },
        .{ .kind = .call, .function = "ranges_narrow__2", .path = "/w/sapo_automatic.zig", .line = 196 },
        .{ .kind = .@"return", .function = "ranges_narrow__2", .path = "/w/ranges.zig", .line = 30 },
        .{ .kind = .failure, .function = "", .path = "/w/sapo_type.zig", .line = 68 },
    };
    const rule = failed_property(checks.type_invariant_check, "/w/sapo_type.zig", 68, "f_body__1", &trace);
    try testing.expect(is_type_invariant(rule));
    try expect_place(.{ .path = "/w/ranges.zig", .line = 27, .column = 0 }, try place_of(&locator, rule));
    // A loop invariant keeps its own place.
    const loop = failed_property(checks.loop_invariant_check, "/w/loop.zig", 12, "f_count__1", trace[2..]);
    try testing.expect(!is_type_invariant(loop));
    try expect_place(own(loop), try place_of(&locator, loop));
}

test "place_of puts an ensures of an automatic proof at its function, past the steps of the contract" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const functions = [_]struct { []const u8, locate.Function }{
        .{ "c_before_call__3", .{ .name = "before_call", .path = "/w/sapo/sapo_contract.zig", .decl_line = 120, .last_line = 122, .source = undefined, .node = undefined } },
        .{ "spec_old__4", .{ .name = "old", .path = "/w/proofs.zig", .decl_line = 9, .last_line = 11, .source = undefined, .node = undefined } },
        .{ "buffers_last__5", .{ .name = "last", .path = "/w/buffers.zig", .decl_line = 17, .last_line = 19, .source = undefined, .node = undefined } },
        .{ "c_after_call__6", .{ .name = "after_call", .path = "/w/sapo/sapo_contract.zig", .decl_line = 124, .last_line = 126, .source = undefined, .node = undefined } },
    };
    for (functions) |entry| try locator.functions.put(arena, entry[0], entry[1]);
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 195 },
        .{ .kind = .@"return", .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 9 },
        .{ .kind = .call, .function = "c_before_call__3", .path = "/w/sapo_automatic_contract.zig", .line = 44 },
        .{ .kind = .call, .function = "spec_old__4", .path = "/w/sapo/sapo_contract.zig", .line = 121 },
        .{ .kind = .@"return", .function = "spec_old__4", .path = "/w/proofs.zig", .line = 11 },
        .{ .kind = .@"return", .function = "c_before_call__3", .path = "/w/sapo/sapo_contract.zig", .line = 122 },
        .{ .kind = .call, .function = "sapo_dispatch_buffers_last__5", .path = "/w/sapo_automatic_contract.zig", .line = 45 },
        .{ .kind = .call, .function = "buffers_last__5", .path = "out.c", .line = 30 },
        .{ .kind = .@"return", .function = "buffers_last__5", .path = "/w/buffers.zig", .line = 19 },
        .{ .kind = .@"return", .function = "sapo_dispatch_buffers_last__5", .path = "out.c", .line = 31 },
        .{ .kind = .call, .function = "c_after_call__6", .path = "/w/sapo_automatic_contract.zig", .line = 46 },
        .{ .kind = .failure, .function = "c_after_call__6", .path = "/w/sapo/sapo_contract.zig", .line = 125 },
    };
    const ensures = failed_property(checks.ensures_check, "/w/sapo/sapo_contract.zig", 125, "c_after_call__6", &trace);
    try expect_place(.{ .path = "/w/buffers.zig", .line = 17, .column = 0 }, try place_of(&locator, ensures));
    try testing.expect(is_contract_step(functions[0][1]) and is_contract_step(functions[3][1]));
    // A function of another name, or in another file, is no step of a contract.
    var other = functions[0][1];
    other.name = "check";
    try testing.expect(!is_contract_step(other) and !is_contract_step(functions[1][1]));
    // The stand-in of an inner call is sapo's code too (decision 56).
    for ([_][]const u8{ "inner", "abstraction" }) |name| {
        other.name = name;
        try testing.expect(is_contract_step(other));
    }
    other = functions[3][1];
    other.path = "/w/contract.zig";
    try testing.expect(!is_contract_step(other));
}

test "input_place puts an input of the allocator at its caller, and another input at its call" {
    const steps = [_]cbmc.Step{
        .{ .kind = .call, .function = "proofs_proof_a__1", .path = "/w/proofs.sapo.c", .line = 633 },
        .{ .kind = .call, .function = "mem_Allocator_create__2", .path = "/w/proofs.zig", .line = 45 },
        .{ .kind = .call, .function = "sapo_allocator_alloc__3", .path = "/lib/std/mem/Allocator.zig", .line = 142 },
        .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/s/src/sapo_allocator.zig", .line = 26 },
    };
    var stack: CallStack = .{};
    for (steps) |step| stack.follow(step);
    try expect_place(.{ .path = "/w/proofs.zig", .line = 45, .column = 0 }, stack.input_place(steps[3], "/lib/std"));
    // With no call outside the allocator and the library, the input keeps the line of its call.
    var inner: CallStack = .{};
    for (steps[2..]) |step| inner.follow(step);
    try expect_place(.{ .path = "/s/src/sapo_allocator.zig", .line = 26, .column = 0 }, inner.input_place(steps[3], "/lib/std"));
    // An input outside the allocator keeps the line of its call.
    const any: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_u32", .path = "/w/proofs.zig", .line = 12 };
    var outside: CallStack = .{};
    outside.follow(steps[0]);
    outside.follow(any);
    try expect_place(.{ .path = "/w/proofs.zig", .line = 12, .column = 0 }, outside.input_place(any, "/lib/std"));
}

test "input_place keeps the line of the call for a chain deeper than the stack holds" {
    var stack: CallStack = .{};
    const outer: cbmc.Step = .{ .kind = .call, .function = "f__1", .path = "/w/proofs.zig", .line = 7 };
    for (0..calls_max) |_| stack.follow(outer);
    const any: cbmc.Step = .{ .kind = .call, .function = "sapo_nondet_bool", .path = "/s/src/sapo_allocator.zig", .line = 26 };
    stack.follow(any);
    try expect_place(.{ .path = "/s/src/sapo_allocator.zig", .line = 26, .column = 0 }, stack.input_place(any, "/lib/std"));
}

test "active_calls holds the calls under way at the failure, and counts no return past the first call" {
    const steps = [_]cbmc.Step{
        .{ .kind = .call, .function = "a", .path = "/w/a.zig", .line = 1 },
        .{ .kind = .call, .function = "b", .path = "/w/a.zig", .line = 2 },
        .{ .kind = .@"return", .function = "b", .path = "/w/a.zig", .line = 3 },
        .{ .kind = .call, .function = "c", .path = "/w/a.zig", .line = 4 },
        .{ .kind = .failure, .function = "c", .path = "/w/a.zig", .line = 5 },
        .{ .kind = .@"return", .function = "c", .path = "/w/a.zig", .line = 6 },
    };
    var buffer: [calls_max]Call = undefined;
    const calls = active_calls(&steps, &buffer);
    try testing.expectEqual(2, calls.len);
    try testing.expectEqualStrings("a", calls[0].function);
    try testing.expectEqualStrings("c", calls[1].function);
    var stack: CallStack = .{};
    stack.follow(steps[2]);
    try testing.expectEqual(0, stack.held().len);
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

test "first_call gives the depth of the call of the marker, and 0 in a trace without it" {
    const trace = [_]cbmc.Step{
        .{ .kind = .call, .function = "sapo_automatic_sealed", .path = "", .line = 0 },
        .{ .kind = .call, .function = "body__4", .path = "/w/sapo_automatic.zig", .line = 177 },
        .{ .kind = .call, .function = "sapo_argument_1", .path = "/w/sapo_automatic.zig", .line = 188 },
        .{ .kind = .@"return", .function = "sapo_argument_1", .path = "/w/sapo_automatic.zig", .line = 9 },
        .{ .kind = .call, .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 195 },
        .{ .kind = .@"return", .function = call_marker, .path = "/w/sapo_automatic.zig", .line = 9 },
        .{ .kind = .call, .function = "bytes_sealed__2", .path = "/w/sapo_automatic.zig", .line = 196 },
        .{ .kind = .failure, .function = "", .path = "", .line = 0 },
    };
    try testing.expectEqual(2, first_call(&trace));
    try testing.expectEqual(0, first_call(trace[0..2]));
    // A failure before the marker, as in the making of an argument, keeps each call.
    try testing.expectEqual(0, first_call(&(trace[0..2].* ++ .{trace[7]} ++ trace[4..7].*)));
}
