//! The rules of a SARIF file: what each check name of the report means (decision 61). A file lists
//! each rule of this table, whatever its results are, since GitHub expects the rules of a tool to
//! change with the tool alone. A check of CBMC's own that a result names joins them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assembly = @import("assembly.zig");
const bit_casts = @import("bit_casts.zig");
const cbmc_contracts = @import("cbmc_contracts.zig");
const checks = @import("checks.zig");
const report_check = @import("report_check.zig");
const report_place = @import("report_place.zig");
const sarif = @import("sarif.zig");
const undefined_check = @import("undefined.zig").check_name;

/// The rule of a proof that CBMC gave no verdict, and that names no check.
pub const not_decided_rule = "not_decided";
/// The rule of a proof that passes and whose options say that it must fail.
pub const should_fail_rule = "should_fail";

const Named = struct { id: []const u8, text: []const u8 };

/// Each check name of the report that is not the name of a Zig safety check, and the two rules above.
const named = [_]Named{
    .{ .id = checks.assert_check, .text = "a std.debug.assert or a sapo.assert that an input makes false" },
    .{ .id = undefined_check, .text = "a read of a byte that undefined wrote" },
    .{ .id = report_check.unwind_check, .text = "a loop that can run more passes than .unwind allows, or a copy of more items than .copy_len_max allows" },
    .{ .id = assembly.assembly_check, .text = "inline assembly that Sapo cannot model" },
    .{ .id = bit_casts.check_name, .text = "a @bitCast of a vector that Sapo cannot write" },
    .{ .id = report_check.no_body_check, .text = "a call of a function with no body, such as an extern function with no stub" },
    .{ .id = report_place.leak_check, .text = report_place.leak_message },
    .{ .id = checks.requires_check, .text = "a call that breaks the requires of a contract" },
    .{ .id = checks.ensures_check, .text = "a result that breaks the ensures of a contract" },
    .{ .id = cbmc_contracts.modifies_check, .text = "a write outside the modifies of a contract or of a loop invariant" },
    .{ .id = checks.decreases_check, .text = "a recursive call that does not make the decreases of a contract less" },
    .{ .id = cbmc_contracts.contract_check, .text = "a contract that CBMC cannot check" },
    .{ .id = checks.loop_invariant_check, .text = "a loop invariant that the entry or a pass of the loop breaks" },
    .{ .id = checks.loop_decreases_check, .text = "a pass of a loop that does not make its decreases less" },
    .{ .id = checks.type_invariant_check, .text = "a call that breaks the rule of a type" },
    .{ .id = checks.reach_check, .text = "an assert, or the call of an automatic proof, that no input reaches" },
    .{ .id = not_decided_rule, .text = "a proof that has no verdict" },
    .{ .id = should_fail_rule, .text = "a proof that passes, and whose .should_fail expects a failure" },
};

const help = "https://github.com/c4milo/sapo/blob/main/docs/guide.md#check-names tells what each check is.";

/// The rules of a file with `results`.
pub fn rules_of(arena: Allocator, results: []const sarif.Result) Allocator.Error![]const sarif.Rule {
    var rules: std.ArrayList(sarif.Rule) = .empty;
    for (checks.kinds) |kind| try rules.append(arena, rule(kind.check, kind.message));
    for (named) |one| try rules.append(arena, rule(one.id, one.text));
    for (results) |result| {
        if (holds(rules.items, result.ruleId)) continue;
        const text = try std.fmt.allocPrint(arena, "a check of CBMC's own, {s}", .{result.ruleId});
        try rules.append(arena, rule(result.ruleId, text));
    }
    return rules.items;
}

fn rule(id: []const u8, text: []const u8) sarif.Rule {
    return .{ .id = id, .shortDescription = .{ .text = text }, .fullDescription = .{ .text = text }, .help = .{ .text = help } };
}

fn holds(rules: []const sarif.Rule, id: []const u8) bool {
    for (rules) |one| {
        if (std.mem.eql(u8, one.id, id)) return true;
    }
    return false;
}

const testing = std.testing;

test "rules_of gives each rule of the table once, and a check of CBMC's own that a result names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const table = try rules_of(arena, &.{});
    try testing.expectEqual(checks.kinds.len + named.len, table.len);
    for (table, 0..) |one, index| {
        try testing.expect(!holds(table[0..index], one.id));
        try testing.expect(one.shortDescription.text.len > 0);
    }
    const plain: sarif.Result = .{ .ruleId = "pointer_dereference", .level = .@"error", .message = .{ .text = "m" }, .locations = &.{} };
    var known = plain;
    known.ruleId = "integer_overflow";
    const used = try rules_of(arena, &.{ plain, known, plain });
    try testing.expectEqual(table.len + 1, used.len);
    try testing.expectEqualStrings("pointer_dereference", used[table.len].id);
    try testing.expectEqualStrings("a check of CBMC's own, pointer_dereference", used[table.len].fullDescription.text);
}
