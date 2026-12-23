//! The contracts of an automatic set (decision 39): the contract of each function that the set
//! proves, the steps of its proof, and the checks of `.contracts`. The proof of a function with a
//! contract assumes `requires`, calls the marker of its call, and calls the function between the
//! two steps of the contract, as `check` does.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_automatic = @import("sapo_automatic.zig");
const AutomaticOptions = sapo_automatic.AutomaticOptions;
const Tables = sapo_automatic.Tables;
const sapo_automatic_walk = @import("sapo_automatic_walk.zig");

/// The contract of `options.contracts` whose function is the function at `path` of `Module`, or
/// null. An instance of a generic function takes none: `sapo.Contract` takes one function.
pub fn of(comptime Module: type, comptime options: AutomaticOptions, comptime path: []const u8) ?sapo.ContractCheck {
    const base = sapo_automatic_walk.base_path(path);
    if (base.len != path.len) return null;
    return of_function(options, pointer_of(Module, path));
}

fn of_function(comptime options: AutomaticOptions, comptime function: *const anyopaque) ?sapo.ContractCheck {
    for (options.contracts) |checked| {
        if (checked.function == function) return checked;
    }
    return null;
}

fn pointer_of(comptime Module: type, comptime path: []const u8) *const anyopaque {
    return @ptrCast(&@field(sapo_automatic_walk.Holder(Module, path), sapo_automatic_walk.last_name(path)));
}

/// Assumes the `requires` of `checked` for `arguments`, the arguments of a function of type `F`.
pub inline fn assume_requires(comptime checked: sapo.ContractCheck, comptime F: type, arguments: std.meta.ArgsTuple(F)) void {
    const requires: *const fn (std.meta.ArgsTuple(F)) bool = @ptrCast(@alignCast(checked.requires));
    sapo.assume(requires(arguments));
}

/// Calls the function of `Call` with `arguments` between the two steps of `checked`, and gives its
/// result. The proof calls the function itself, so that its trace holds no call of Sapo's own
/// between the marker and the function.
pub inline fn call(comptime checked: sapo.ContractCheck, comptime Call: type, arguments: std.meta.ArgsTuple(Call.F)) Result(Call.F) {
    const Arguments = std.meta.ArgsTuple(Call.F);
    const before: *const fn (Arguments) void = @ptrCast(@alignCast(checked.before_call));
    const after: *const fn (Result(Call.F), Arguments) void = @ptrCast(@alignCast(checked.after_call));
    before(arguments);
    const result = Call.call(arguments);
    after(result, arguments);
    return result;
}

fn Result(comptime F: type) type {
    return @typeInfo(F).@"fn".return_type.?;
}

/// Refuses two contracts of one function, and a contract of a function that the set does not
/// prove, as an unknown name of `.exclude` stops the build.
pub fn check_contracts(comptime Module: type, comptime options: AutomaticOptions, comptime tables: Tables) void {
    for (options.contracts, 0..) |checked, index| {
        if (checked.path.len > 0) @compileError("sapo.automatic: .contracts holds the contract of the path " ++ checked.path ++ "; a set takes the contract of a function by its name");
        for (options.contracts[0..index]) |earlier| {
            if (earlier.function == checked.function) @compileError("sapo.automatic: .contracts holds two contracts of one function");
        }
        check_proved(Module, options, tables, checked);
    }
}

fn check_proved(comptime Module: type, comptime options: AutomaticOptions, comptime tables: Tables, comptime checked: sapo.ContractCheck) void {
    for (sapo_automatic_walk.functions(Module, options, tables)) |function| {
        if (!std.mem.eql(u8, sapo_automatic_walk.base_path(function.path), function.path)) continue;
        if (pointer_of(Module, function.path) != checked.function) continue;
        const reason = function.refused orelse return;
        @compileError("sapo.automatic: .contracts holds the contract of " ++ function.path ++ ", which takes no proof: " ++ reason);
    }
    for (options.exclude) |path| {
        if (!std.mem.eql(u8, sapo_automatic_walk.base_path(path), path)) continue;
        if (pointer_of(Module, path) == checked.function) {
            @compileError("sapo.automatic: .contracts holds the contract of " ++ path ++ ", which .exclude names");
        }
    }
    @compileError("sapo.automatic: .contracts holds a contract of a function that the set does not prove");
}

const testing = std.testing;
const replay_taken = @import("sapo_replay.zig").replay_taken;

/// A module of the tests: a function with a precondition, and one that writes through a pointer.
const Sample = struct {
    pub var seen: u8 = 0;

    /// A type with no rule, which the set names as one entry before each function (decision 62).
    pub const Plain = struct {
        x: u8,

        pub fn get(plain: Plain) u8 {
            return plain.x;
        }
    };

    pub fn at(bytes: []const u8, index: usize) u8 {
        seen = bytes[index];
        return bytes[index];
    }

    pub fn bump(count: *u8) void {
        count.* +%= 1;
    }
};

const at_contract = sapo.Contract(Sample.at, struct {
    pub fn requires(bytes: []const u8, index: usize) bool {
        return index < bytes.len;
    }
    pub fn ensures(result: u8, bytes: []const u8, index: usize) bool {
        return result == bytes[index];
    }
});

const bump_contract = sapo.Contract(Sample.bump, struct {
    pub fn modifies(count: *u8) struct { *u8 } {
        return .{count};
    }
    pub fn old(count: *u8) u8 {
        return count.*;
    }
    pub fn ensures(_: void, before: u8, count: *u8) bool {
        return count.* == before +% 1;
    }
});

test "of gives the contract of a function of the set, and none to another function" {
    const options: AutomaticOptions = .{ .contracts = &.{ at_contract.checked, bump_contract.checked } };
    inline for (.{ .{ "at", at_contract }, .{ "bump", bump_contract } }) |entry| {
        const found = comptime of(Sample, options, entry[0]);
        if (found) |checked| try testing.expectEqual(entry[1].checked.check, checked.check) else return error.TestNoContract;
    }
    try testing.expectEqual(null, comptime of(Sample, .{ .contracts = &.{at_contract.checked} }, "bump"));
    try testing.expectEqual(null, comptime of(Sample, options, "at(u8)"));
}

test "a proof with a contract assumes requires and calls the function between its steps" {
    const Set = sapo_automatic.AutomaticWith(Sample, .{ .contracts = &.{at_contract.checked} }, .{});
    // The 4 bytes of the slice, its length 2, and the index 1, which meets `requires`.
    try testing.expectEqual(6, replay_taken(Set.proof("at"), &.{ 4, 9, 7, 2, 2, 1 }));
    try testing.expectEqual(9, Sample.seen);
    // `before_call` keeps the value of `old` for the `ensures` of `after_call`, which panics in a
    // replay when it does not hold.
    const Bumped = sapo_automatic.AutomaticWith(Sample, .{ .contracts = &.{bump_contract.checked} }, .{});
    try testing.expectEqual(1, replay_taken(Bumped.proof("bump"), &.{255}));
}

test "check_contracts takes a contract of each function that the set proves" {
    comptime check_contracts(Sample, .{ .contracts = &.{ at_contract.checked, bump_contract.checked } }, .{});
}
