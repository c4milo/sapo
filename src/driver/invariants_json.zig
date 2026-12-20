//! The file that `goto-instrument --loop-contracts-file` reads, written from the loop contracts
//! of `invariants.zig` (decision 21).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Contract = @import("invariants.zig").Contract;

/// The file that `--loop-contracts-file` reads: the contracts of each function, in the order of
/// their first contract.
pub fn json(arena: Allocator, contracts: []const Contract) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "{\"functions\": [");
    var functions: usize = 0;
    for (contracts, 0..) |contract, index| {
        if (first_of_function(contracts, index) != index) continue;
        if (functions > 0) try out.appendSlice(arena, ", ");
        try write_function(arena, &out, contract.function, contracts[index..]);
        functions += 1;
    }
    try out.appendSlice(arena, "]}\n");
    return out.items;
}

/// Writes `{"<function>": [...]}` with each contract of `contracts` on a loop of `function`.
fn write_function(arena: Allocator, out: *std.ArrayList(u8), function: []const u8, contracts: []const Contract) Allocator.Error!void {
    try out.print(arena, "{{\"{s}\": [", .{function});
    var written: usize = 0;
    for (contracts) |contract| {
        if (!std.mem.eql(u8, contract.function, function)) continue;
        if (written > 0) try out.appendSlice(arena, ", ");
        try out.print(arena, "{{\"loop_id\": \"{d}\", \"invariants\": \"{s}\", ", .{ contract.goto_id, contract.invariant });
        if (contract.assigns.len > 0) try out.print(arena, "\"assigns\": \"{s}\", ", .{contract.assigns});
        if (contract.decreases) |decreases| try out.print(arena, "\"decreases\": \"{s}\", ", .{decreases.expression});
        try out.print(arena, "\"symbol_map\": \"{s}\"}}", .{contract.symbol_map});
        written += 1;
    }
    try out.appendSlice(arena, "]}");
}

fn first_of_function(contracts: []const Contract, index: usize) usize {
    for (contracts[0..index], 0..) |earlier, position| {
        if (std.mem.eql(u8, earlier.function, contracts[index].function)) return position;
    }
    return index;
}

// Tests.

const testing = std.testing;

test "json writes the contracts of each function together, with a decreases when one has it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const contracts = [_]Contract{
        .{ .function = "f", .holds = "h", .goto_id = 1, .invariant = "h(t1) != 0", .assigns = "t1", .symbol_map = "t1, f::1::t1", .targets = 1 },
        .{ .function = "g", .holds = "k", .goto_id = 0, .invariant = "k(a0) != 0", .assigns = "", .symbol_map = "a0, g::a0", .targets = 0, .decreases = .{ .function = "d", .expression = "d(a0).f0, d(a0).f1" } },
        .{ .function = "f", .holds = "h", .goto_id = 0, .invariant = "h(t2) != 0", .assigns = "t2", .symbol_map = "t2, f::1::t2", .targets = 1 },
    };
    try testing.expectEqualStrings(
        "{\"functions\": [{\"f\": [{\"loop_id\": \"1\", \"invariants\": \"h(t1) != 0\", \"assigns\": \"t1\", \"symbol_map\": \"t1, f::1::t1\"}, " ++
            "{\"loop_id\": \"0\", \"invariants\": \"h(t2) != 0\", \"assigns\": \"t2\", \"symbol_map\": \"t2, f::1::t2\"}]}, " ++
            "{\"g\": [{\"loop_id\": \"0\", \"invariants\": \"k(a0) != 0\", \"decreases\": \"d(a0).f0, d(a0).f1\", \"symbol_map\": \"a0, g::a0\"}]}]}\n",
        try json(arena_state.allocator(), &contracts),
    );
}
