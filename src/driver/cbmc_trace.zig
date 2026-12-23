//! Reads the trace of a failed property from CBMC's JSON: the calls and returns, the assignments,
//! and the failure.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = @import("cbmc_json.zig");
const cbmc = @import("cbmc.zig");
const checks = @import("checks.zig");
const rewrite_nondet = @import("rewrite_nondet.zig");
const Step = cbmc.Step;

/// The steps of a trace. A hidden call or return stays: CBMC shows the call of its `memset` and
/// hides the return, and the calls under way must count both.
pub fn parse(arena: Allocator, trace: json.Value) Allocator.Error![]const Step {
    if (trace != .array) return &.{};
    var steps: std.ArrayList(Step) = .empty;
    for (trace.array) |entry| {
        if (entry != .object) continue;
        if (cbmc.bool_of(entry, "hidden") and !is_call_or_return(entry)) continue;
        const step = parse_step(entry) orelse continue;
        if (!try append_filled(arena, &steps, entry, step)) try steps.append(arena, step);
    }
    return steps.items;
}

/// Appends the values of a fill (decision 67), when `step` gives them, and tells whether it does.
/// CBMC gives the array of a fill as one assignment. Each element becomes the value that a nondet
/// function of the element's type returned, in order, as a fill with a loop gives them. So the
/// inputs of the report and the values of a replay read both kinds of fills the same way.
fn append_filled(arena: Allocator, steps: *std.ArrayList(Step), entry: json.Value, step: Step) Allocator.Error!bool {
    if (step.kind != .assignment or !std.mem.eql(u8, step.lhs, rewrite_nondet.filled_name)) return false;
    if (!std.mem.startsWith(u8, step.function, rewrite_nondet.fill_prefix)) return false;
    const type_name = step.function[rewrite_nondet.fill_prefix.len..];
    const elements = (entry.get("value") orelse return false).get("elements") orelse return false;
    if (elements != .array) return false;
    const lhs = try std.mem.concat(arena, u8, &.{ rewrite_nondet.value_prefix, type_name });
    try steps.ensureUnusedCapacity(arena, elements.array.len);
    for (elements.array) |element| {
        var value = step;
        value.lhs = lhs;
        set_value(&value, element.get("value") orelse .null);
        steps.appendAssumeCapacity(value);
    }
    return true;
}

fn is_call_or_return(entry: json.Value) bool {
    const step_type = cbmc.string_of(entry, "stepType") orelse return false;
    return std.mem.eql(u8, step_type, "function-call") or std.mem.eql(u8, step_type, "function-return");
}

/// The step of a trace entry, or null for a kind of step that sapo does not read.
fn parse_step(entry: json.Value) ?Step {
    const step_type = cbmc.string_of(entry, "stepType") orelse return null;
    const place = cbmc.place_of(entry);
    const step: Step = .{ .kind = undefined, .function = place.function, .path = place.path, .line = place.line };
    if (std.mem.eql(u8, step_type, "function-call")) return parse_call(entry, step, .call);
    if (std.mem.eql(u8, step_type, "function-return")) return parse_call(entry, step, .@"return");
    if (std.mem.eql(u8, step_type, "assignment")) return parse_assignment(entry, step);
    if (std.mem.eql(u8, step_type, "failure")) return if (is_reach(entry)) null else with_kind(step, .failure);
    return null;
}

/// Whether a failure step is that of a reach check. A path to a failure passes each reach check
/// before it, and CBMC writes the failure of each one there (decision 38). The failure of the
/// trace is the one that ends it.
fn is_reach(entry: json.Value) bool {
    const reason = cbmc.string_of(entry, "reason") orelse return false;
    const check_end = std.mem.indexOfScalar(u8, reason, '|') orelse return false;
    return checks.is_reach(reason[0..check_end]);
}

/// The suffix that DFCC gives the body of the function under a contract. A wrapper of the
/// function's own name checks the contract and calls the body.
pub const wrapped_suffix = "_wrapped_for_contract_checking";

/// A call or a return step: its function is the function that the step enters or leaves. CBMC's
/// own functions, such as those of DFCC's library, are left out of the calls under way. So is the
/// call of the body from DFCC's wrapper, so that the wrapper stands for the function, at the line
/// of its body's call.
fn parse_call(entry: json.Value, step: Step, kind: Step.Kind) ?Step {
    const function = entry.get("function") orelse return null;
    var call = with_kind(step, kind);
    call.function = cbmc.string_of(function, "identifier") orelse return null;
    if (std.mem.startsWith(u8, call.function, "__CPROVER_")) return null;
    if (std.mem.endsWith(u8, call.function, wrapped_suffix)) return null;
    return call;
}

fn parse_assignment(entry: json.Value, step: Step) ?Step {
    var assignment = with_kind(step, .assignment);
    assignment.lhs = cbmc.string_of(entry, "lhs") orelse return null;
    set_value(&assignment, entry.get("value") orelse return null);
    return assignment;
}

/// Gives `step` the value that CBMC writes, with no bits when CBMC gives none.
fn set_value(step: *Step, value: json.Value) void {
    step.value = cbmc.string_of(value, "data") orelse "";
    step.binary = cbmc.string_of(value, "binary") orelse "";
}

fn with_kind(step: Step, kind: Step.Kind) Step {
    var result = step;
    result.kind = kind;
    return result;
}

// Tests.

const testing = std.testing;

test "parse gives each element of a fill as the value of a nondet function of its type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const place = "\"sourceLocation\": {\"file\": \"p.c\", \"function\": \"sapo_nondet_fill_i16\", \"line\": \"9\"}";
    const array = "\"value\": {\"name\": \"array\", \"elements\": [{\"index\": 0, \"value\": {\"binary\": \"0000000000000111\", \"data\": \"7\"}}, " ++
        "{\"index\": 1, \"value\": {\"binary\": \"1111111111111111\", \"data\": \"-1\"}}]}";
    const text = "[{\"hidden\": false, \"stepType\": \"assignment\", \"lhs\": \"sapo_filled\", " ++ array ++ ", " ++ place ++ "}, " ++
        "{\"hidden\": false, \"stepType\": \"assignment\", \"lhs\": \"storage\", " ++ array ++ ", " ++ place ++ "}, " ++
        "{\"hidden\": false, \"stepType\": \"assignment\", \"lhs\": \"sapo_filled\", " ++ array ++ ", " ++
        "\"sourceLocation\": {\"file\": \"p.c\", \"function\": \"p_other__4\", \"line\": \"9\"}}]";
    const steps = try parse(arena, try json.parse(arena, text, .{}));
    try testing.expectEqual(4, steps.len);
    for (steps[0..2]) |step| try testing.expectEqualStrings("goto_symex$$return_value$$sapo_nondet_i16", step.lhs);
    try testing.expectEqualStrings("7", steps[0].value);
    try testing.expectEqualStrings("1111111111111111", steps[1].binary);
    try testing.expectEqualStrings("storage", steps[2].lhs);
    // A local of the code under proof can have the same name.
    try testing.expectEqualStrings("sapo_filled", steps[3].lhs);
}

test "parse keeps each call and return, hidden or not, and leaves out CBMC's own functions, the body that DFCC wraps and the failure of a reach check" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\[{"hidden": true, "stepType": "function-call", "function": {"identifier": "__CPROVER_initialize"}},
        \\ {"hidden": true, "stepType": "assignment", "lhs": "hidden_value", "value": {"data": "1"}},
        \\ {"hidden": false, "stepType": "function-call", "function": {"identifier": "p_fill__4"},
        \\  "sourceLocation": {"file": "fill.zig", "function": "p_proof__2", "line": "9"}},
        \\ {"hidden": false, "stepType": "function-call", "function": {"identifier": "p_fill__4_wrapped_for_contract_checking"},
        \\  "sourceLocation": {"file": "fill.zig", "function": "p_fill__4", "line": "1"}},
        \\ {"hidden": false, "stepType": "function-call", "function": {"identifier": "__CPROVER_contracts_write_set_create"}},
        \\ {"hidden": true, "stepType": "function-return", "function": {"identifier": "__CPROVER_contracts_write_set_create"}},
        \\ {"hidden": false, "stepType": "function-call", "function": {"identifier": "memset"}},
        \\ {"hidden": true, "stepType": "function-return", "function": {"identifier": "memset"}},
        \\ {"hidden": false, "stepType": "failure", "reason": "reach|16|the fill holds", "sourceLocation": {"file": "fill.zig", "line": "3"}},
        \\ {"hidden": false, "stepType": "failure", "reason": "reach_call|0|p_fill__4", "sourceLocation": {"file": "fill.zig", "line": "3"}},
        \\ {"hidden": false, "stepType": "failure", "reason": "assert|16|the fill holds", "sourceLocation": {"file": "fill.zig", "line": "4"}}]
    ;
    const steps = try parse(arena, try json.parse(arena, text, .{}));
    try testing.expectEqual(4, steps.len);
    try testing.expectEqual(Step.Kind.call, steps[0].kind);
    try testing.expectEqualStrings("p_fill__4", steps[0].function);
    try testing.expectEqual(9, steps[0].line);
    try testing.expectEqual(Step.Kind.call, steps[1].kind);
    try testing.expectEqual(Step.Kind.@"return", steps[2].kind);
    try testing.expectEqualStrings("memset", steps[2].function);
    try testing.expectEqual(Step.Kind.failure, steps[3].kind);
    try testing.expectEqual(4, steps[3].line);
}
