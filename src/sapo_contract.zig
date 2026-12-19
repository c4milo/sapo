//! Stubs and contracts (decisions 15 and 22), as Kani's `#[kani::stub]`, `#[kani::requires]`,
//! `#[kani::ensures]`, `#[kani::modifies]`, `#[kani::proof_for_contract]` and
//! `#[kani::stub_verified]` give them.
//!
//! A stub makes a proof call one function in place of another. A contract states what a function
//! needs from its arguments, `requires`, what it may write, `modifies`, and what it gives back,
//! `ensures`. A proof checks the contract once, and other proofs stub the function with the
//! contract: CBMC then reasons about the contract in place of the function's body.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_replay = @import("sapo_replay.zig");
const replay_taken = sapo_replay.replay_taken;
const sapo_check = @import("sapo_check.zig");

/// The message of a failed `requires`: the report names the check `requires`.
pub const requires_message = "the arguments meet the requires of the contract";
/// The message of a failed `ensures`: the report names the check `ensures`.
pub const ensures_message = "the result meets the ensures of the contract";

/// The most parameters that a function under a contract takes.
pub const parameters_max = 8;

/// The most places that the `modifies` of a contract gives.
pub const places_max = 16;

/// One place that a function under a contract may write: `bytes` bytes from `ptr`. The C contract
/// that CBMC checks the function against reads the places (design §9).
pub const Place = extern struct {
    ptr: ?*anyopaque,
    bytes: usize,
};

/// The contract that a proof checks, as `.contract = <contract>.checked` names it, or that an
/// automatic set checks, as `.contracts` lists it (decision 39).
pub const ContractCheck = struct {
    /// The contract's `check`, which the proof calls.
    check: *const anyopaque,
    /// The `requires` of the contract over the arguments as a tuple: a `fn (Arguments) bool`. An
    /// automatic proof assumes it before it calls the marker of its call.
    requires: *const anyopaque,
    /// The steps of `check` before the call, a `fn (Arguments) void`: it keeps the value of `old`
    /// and the places of `modifies`. An automatic proof calls it, then the function.
    before_call: *const anyopaque,
    /// The step of `check` after the call, a `fn (Result, Arguments) void`: it checks `ensures`
    /// with the value of `old` that `before_call` kept.
    after_call: *const anyopaque,
    /// The function under the contract.
    function: *const anyopaque,
    /// The places that `check` writes before it calls the function: a `[places_len]Place`.
    places: *const anyopaque,
    /// The count of the places: 0 when the spec declares no `modifies`.
    places_len: u32,
};

/// One stub of a proof: each call to `original` calls `replacement`.
pub const Stub = struct {
    original: *const anyopaque,
    replacement: *const anyopaque,
    /// The `check` of the contract that `replacement` stands for, or null for a stub that `stub`
    /// made. A field of type `type` would make the C backend write a struct of the wrong size.
    contract: ?*const anyopaque = null,
};

/// A stub: the proof calls `replacement` in place of each call to `original`. The two take the
/// same parameters and give the same result.
pub fn stub(comptime original: anytype, comptime replacement: @TypeOf(original)) Stub {
    comptime check_function(@TypeOf(original));
    return .{ .original = @ptrCast(&original), .replacement = @ptrCast(&replacement) };
}

/// The contract of `function`. `Spec` declares one or more of these clauses, each a `pub fn`:
///
/// - `requires` takes the arguments of `function` and gives a `bool`. A missing one holds.
/// - `modifies` takes the arguments and gives a tuple of the mutable pointers and slices that
///   `function` may write. A missing one lets `function` write only its own locals.
/// - `old` takes the arguments before the call and gives a value of any type.
/// - `ensures` takes the result, then the value of `old` when the spec declares it, then the
///   arguments, and gives a `bool`. A missing one holds.
///
/// `check(arguments)` proves the contract for each argument that meets `requires`. The proof that
/// calls it names the contract in its options: `.contract = <contract>.checked`. `stub` stands in
/// for `function` in another proof. It asserts `requires`, gives each place of `modifies` any
/// value, and then gives any result that meets `ensures`.
pub fn Contract(comptime function: anytype, comptime Spec: type) type {
    const Function = @TypeOf(function);
    comptime check_function(Function);
    comptime check_spec(Function, Spec);
    const Result = @typeInfo(Function).@"fn".return_type.?;
    const Arguments = std.meta.ArgsTuple(Function);
    const Targets = if (@hasDecl(Spec, "modifies")) result_of(Spec.modifies) else @TypeOf(.{});
    const targets_len = @typeInfo(Targets).@"struct".fields.len;
    const Old = if (@hasDecl(Spec, "old")) result_of(Spec.old) else void;
    return struct {
        /// The places that `modifies` gave for the last call of `check`. CBMC checks each write
        /// of `function` against them.
        pub var places: [targets_len]Place = undefined;
        /// The value of `old` that `before_call` kept for `after_call`.
        var kept: Old = undefined;

        /// Proves the contract for `arguments`: when they meet `requires`, `function` writes only
        /// the places of `modifies`, and its result meets `ensures`.
        pub fn check(arguments: Arguments) void {
            sapo.assume(requires(arguments));
            const before = start(arguments);
            const result = @call(.auto, function, arguments);
            finish(result, before, arguments);
        }

        /// The contract that a proof checks: `.contract = <contract>.checked`.
        pub const checked: ContractCheck = .{
            .check = @ptrCast(&check),
            .requires = @ptrCast(&requires),
            .before_call = @ptrCast(&before_call),
            .after_call = @ptrCast(&after_call),
            .function = @ptrCast(&function),
            .places = @ptrCast(&places),
            .places_len = targets_len,
        };

        /// The stub that stands in for `function` with this contract.
        pub const stub: Stub = .{
            .original = @ptrCast(&function),
            .replacement = @ptrCast(&stand_in_of(Function, abstraction)),
            .contract = @ptrCast(&check),
        };

        fn before_call(arguments: Arguments) void {
            kept = start(arguments);
        }

        fn after_call(result: Result, arguments: Arguments) void {
            finish(result, kept, arguments);
        }

        /// The value of `old`, after it keeps the places of `modifies` for CBMC. It is inline, as
        /// `finish` is, so that a trace of `check` holds no call of sapo's own.
        inline fn start(arguments: Arguments) Old {
            const before = old(arguments);
            places = places_of(targets_len, modifies(arguments));
            return before;
        }

        inline fn finish(result: Result, before: Old, arguments: Arguments) void {
            clause(sapo_check.ensures_prefix, ensures(result, before, arguments), ensures_message);
        }

        fn abstraction(arguments: Arguments) Result {
            clause(sapo_check.requires_prefix, requires(arguments), requires_message);
            const before = old(arguments);
            havoc(modifies(arguments));
            const result = sapo.any(Result);
            sapo.assume(ensures(result, before, arguments));
            return result;
        }

        fn requires(arguments: Arguments) bool {
            if (!@hasDecl(Spec, "requires")) return true;
            return @call(.auto, Spec.requires, arguments);
        }

        fn modifies(arguments: Arguments) Targets {
            if (!@hasDecl(Spec, "modifies")) return .{};
            return @call(.auto, Spec.modifies, arguments);
        }

        fn old(arguments: Arguments) Old {
            if (!@hasDecl(Spec, "old")) return {};
            return @call(.auto, Spec.old, arguments);
        }

        fn ensures(result: Result, before: Old, arguments: Arguments) bool {
            if (!@hasDecl(Spec, "ensures")) return true;
            if (@hasDecl(Spec, "old")) return @call(.auto, Spec.ensures, .{ result, before } ++ arguments);
            return @call(.auto, Spec.ensures, .{result} ++ arguments);
        }
    };
}

/// The result type of the function `clause`.
fn result_of(comptime clause_function: anytype) type {
    return @typeInfo(@TypeOf(clause_function)).@"fn".return_type.?;
}

/// The place of each pointer and slice of `targets`, the tuple that `modifies` gave.
fn places_of(comptime len: usize, targets: anytype) [len]Place {
    var result: [len]Place = undefined;
    inline for (targets, 0..) |target, index| {
        const info = @typeInfo(@TypeOf(target)).pointer;
        result[index] = switch (info.size) {
            .one => .{ .ptr = target, .bytes = @sizeOf(info.child) },
            .slice => .{ .ptr = target.ptr, .bytes = target.len * @sizeOf(info.child) },
            .many, .c => unreachable,
        };
    }
    return result;
}

/// Checks one clause of a contract. Outside a proof build, a clause that does not hold panics,
/// as `sapo.assert` does.
inline fn clause(comptime prefix: []const u8, condition: bool, comptime message: []const u8) void {
    if (!sapo_replay.proof_build) {
        if (!condition) @panic("sapo.Contract: " ++ message);
        return;
    }
    const check = @extern(*const fn (bool) callconv(.c) void, .{ .name = sapo_check.symbol(prefix, message) });
    check(condition);
}

/// Gives any value to each value of each place in `targets`, the tuple that `modifies` gave: the
/// function under the contract may write there.
inline fn havoc(targets: anytype) void {
    inline for (targets) |target| {
        const info = @typeInfo(@TypeOf(target)).pointer;
        switch (info.size) {
            .one => target.* = sapo.any(info.child),
            .slice => for (target) |*element| {
                element.* = sapo.any(info.child);
            },
            .many, .c => unreachable,
        }
    }
}

/// A function with the parameters of `Function` that passes its arguments to `body` as a tuple.
fn stand_in_of(
    comptime Function: type,
    comptime body: fn (std.meta.ArgsTuple(Function)) @typeInfo(Function).@"fn".return_type.?,
) Function {
    const params = @typeInfo(Function).@"fn".params;
    const R = @typeInfo(Function).@"fn".return_type.?;
    const P = struct {
        fn at(comptime index: usize) type {
            return params[index].type.?;
        }
    };
    return switch (params.len) {
        0 => struct {
            fn call() R {
                return body(.{});
            }
        }.call,
        1 => struct {
            fn call(a0: P.at(0)) R {
                return body(.{a0});
            }
        }.call,
        2 => struct {
            fn call(a0: P.at(0), a1: P.at(1)) R {
                return body(.{ a0, a1 });
            }
        }.call,
        3 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2)) R {
                return body(.{ a0, a1, a2 });
            }
        }.call,
        4 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3)) R {
                return body(.{ a0, a1, a2, a3 });
            }
        }.call,
        5 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4)) R {
                return body(.{ a0, a1, a2, a3, a4 });
            }
        }.call,
        6 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4), a5: P.at(5)) R {
                return body(.{ a0, a1, a2, a3, a4, a5 });
            }
        }.call,
        7 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4), a5: P.at(5), a6: P.at(6)) R {
                return body(.{ a0, a1, a2, a3, a4, a5, a6 });
            }
        }.call,
        8 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4), a5: P.at(5), a6: P.at(6), a7: P.at(7)) R {
                return body(.{ a0, a1, a2, a3, a4, a5, a6, a7 });
            }
        }.call,
        else => unreachable,
    };
}

/// The clauses that a spec declares.
const clause_names = [_][]const u8{ "requires", "ensures", "modifies", "old" };

/// Refuses a spec with no clause, a public declaration with another name, and a clause of the
/// wrong shape. sapo cannot see a declaration that is not `pub`, so a `requires` without `pub`
/// would hold for each value.
fn check_spec(comptime Function: type, comptime Spec: type) void {
    const decls = @typeInfo(Spec).@"struct".decls;
    if (decls.len == 0) @compileError("sapo.Contract: the spec declares no clause; declare pub fn requires, ensures, modifies or old");
    for (decls) |decl| {
        if (!is_clause_name(decl.name)) {
            @compileError("sapo.Contract: the spec declares " ++ decl.name ++ "; a spec declares only requires, ensures, modifies and old");
        }
    }
    const parameters_len = @typeInfo(Function).@"fn".params.len;
    if (@hasDecl(Spec, "requires")) check_clause("requires", Spec.requires, parameters_len, bool);
    if (@hasDecl(Spec, "modifies")) {
        check_clause("modifies", Spec.modifies, parameters_len, null);
        check_targets(result_of(Spec.modifies));
    }
    if (@hasDecl(Spec, "old")) {
        if (!@hasDecl(Spec, "ensures")) @compileError("sapo.Contract: old gives a value to ensures, and the spec declares no ensures");
        check_clause("old", Spec.old, parameters_len, null);
        const ensures_parameters = @typeInfo(@TypeOf(Spec.ensures)).@"fn".params;
        if (ensures_parameters.len > 1 and ensures_parameters[1].type != result_of(Spec.old)) {
            @compileError("sapo.Contract: ensures takes the value of old after the result, a " ++ @typeName(result_of(Spec.old)));
        }
    }
    if (@hasDecl(Spec, "ensures")) {
        const values_len = parameters_len + 1 + @intFromBool(@hasDecl(Spec, "old"));
        check_clause("ensures", Spec.ensures, values_len, bool);
    }
}

fn is_clause_name(name: []const u8) bool {
    for (clause_names) |clause_name| {
        if (std.mem.eql(u8, name, clause_name)) return true;
    }
    return false;
}

/// Refuses a clause that is not a function of `len` parameters, or whose result is not `Result`.
fn check_clause(comptime name: []const u8, comptime clause_function: anytype, comptime len: usize, comptime Result: ?type) void {
    const info = switch (@typeInfo(@TypeOf(clause_function))) {
        .@"fn" => |known| known,
        else => @compileError("sapo.Contract: " ++ name ++ " of the spec is a function, not a " ++ @typeName(@TypeOf(clause_function))),
    };
    if (info.is_generic or info.is_var_args) @compileError("sapo.Contract: " ++ name ++ " of the spec cannot be generic");
    if (info.params.len != len) {
        @compileError(std.fmt.comptimePrint("sapo.Contract: {s} of the spec has {d} parameters, and must have {d}", .{ name, info.params.len, len }));
    }
    if (Result) |Expected| {
        if (info.return_type != Expected) @compileError("sapo.Contract: " ++ name ++ " of the spec gives a " ++ @typeName(Expected));
    }
}

/// Refuses a result of `modifies` that is not a tuple of mutable pointers and slices, or that
/// holds more than `places_max` of them.
fn check_targets(comptime Targets: type) void {
    const info = @typeInfo(Targets);
    if (info != .@"struct" or !info.@"struct".is_tuple) {
        @compileError("sapo.Contract: modifies gives a tuple of pointers and slices, not a " ++ @typeName(Targets));
    }
    if (info.@"struct".fields.len > places_max) {
        @compileError(std.fmt.comptimePrint("sapo.Contract: modifies gives more than {d} places", .{places_max}));
    }
    for (info.@"struct".fields) |field| {
        const pointer = switch (@typeInfo(field.type)) {
            .pointer => |known| known,
            else => @compileError("sapo.Contract: a place of modifies is a mutable pointer or slice, not a " ++ @typeName(field.type)),
        };
        const sized = pointer.size == .one or pointer.size == .slice;
        if (!sized or pointer.is_const) {
            @compileError("sapo.Contract: a place of modifies is a mutable pointer or slice, not a " ++ @typeName(field.type));
        }
    }
}

/// Refuses a function that sapo cannot stub: a generic one, one with more than `parameters_max`
/// parameters, and one with a calling convention other than Zig's own.
fn check_function(comptime Function: type) void {
    const info = switch (@typeInfo(Function)) {
        .@"fn" => |known| known,
        else => @compileError("sapo: a stub replaces a function, not a " ++ @typeName(Function)),
    };
    if (info.is_generic or info.is_var_args) @compileError("sapo: a stub cannot replace a generic function");
    if (info.params.len > parameters_max) @compileError("sapo: a stub replaces a function of at most 8 parameters");
    if (info.calling_convention != .auto) @compileError("sapo: a stub replaces a function with Zig's calling convention");
    if (info.return_type == null) @compileError("sapo: a stub cannot replace a function whose result type is generic");
}

// Tests.

fn midpoint(low: u32, high: u32) u32 {
    return low + (high - low) / 2;
}

const midpoint_contract = Contract(midpoint, struct {
    pub fn requires(low: u32, high: u32) bool {
        return low <= high;
    }
    pub fn ensures(result: u32, low: u32, high: u32) bool {
        return low <= result and result <= high;
    }
});

test "a contract's stub takes the parameters of its function" {
    const replacement: *const fn (u32, u32) u32 = @ptrCast(@alignCast(midpoint_contract.stub.replacement));
    try std.testing.expect(@intFromPtr(replacement) != @intFromPtr(&midpoint));
    try std.testing.expectEqual(@intFromPtr(&midpoint), @intFromPtr(midpoint_contract.stub.original));
    try std.testing.expectEqual(@intFromPtr(&midpoint_contract.check), @intFromPtr(midpoint_contract.stub.contract.?));
    try std.testing.expectEqual(@intFromPtr(&midpoint), @intFromPtr(midpoint_contract.checked.function));
    try std.testing.expectEqual(0, midpoint_contract.checked.places_len);
}

test "a replayed stub gives the result that the replay holds" {
    const Proof = struct {
        var result: u32 = 0;
        fn run() void {
            const replacement: *const fn (u32, u32) u32 = @ptrCast(@alignCast(midpoint_contract.stub.replacement));
            result = replacement(2, 9);
        }
    };
    try std.testing.expectEqual(1, replay_taken(Proof.run, &.{5}));
    try std.testing.expectEqual(5, Proof.result);
}

test "a stub gives each place of modifies any value" {
    const Writes = struct {
        fn clear(values: []u8, first: *u8) void {
            @memset(values, 0);
            first.* = 0;
        }
        const clear_contract = Contract(clear, struct {
            pub fn modifies(values: []u8, first: *u8) struct { []u8, *u8 } {
                return .{ values, first };
            }
            pub fn ensures(result: void, values: []u8, first: *u8) bool {
                _ = result;
                _ = values;
                return first.* != 0;
            }
        });
        fn run() void {
            var storage = [_]u8{ 1, 2 };
            var first: u8 = 3;
            const replacement: *const fn ([]u8, *u8) void = @ptrCast(@alignCast(clear_contract.stub.replacement));
            replacement(&storage, &first);
            sum = @as(u32, storage[0]) + storage[1] + first;
        }
        var sum: u32 = 0;
    };
    try std.testing.expectEqual(3, replay_taken(Writes.run, &.{ 10, 20, 30 }));
    try std.testing.expectEqual(60, Writes.sum);
}

test "a stub keeps each value that modifies does not name" {
    const Writes = struct {
        fn clear_first(values: []u8) void {
            values[0] = 0;
        }
        const clear_contract = Contract(clear_first, struct {
            pub fn requires(values: []u8) bool {
                return values.len > 0;
            }
            pub fn modifies(values: []u8) struct { []u8 } {
                return .{values[0..1]};
            }
        });
        fn run() void {
            var storage = [_]u8{ 1, 2 };
            const replacement: *const fn ([]u8) void = @ptrCast(@alignCast(clear_contract.stub.replacement));
            replacement(&storage);
            sum = @as(u32, storage[0]) + storage[1];
        }
        var sum: u32 = 0;
    };
    try std.testing.expectEqual(1, replay_taken(Writes.run, &.{7}));
    try std.testing.expectEqual(9, Writes.sum);
}

test "check writes the place of each pointer and slice of modifies, and ensures sees old" {
    const Bump = struct {
        fn bump(counter: *u32, bytes: []u8) void {
            counter.* += 1;
            bytes[0] = 1;
        }
        const bump_contract = Contract(bump, struct {
            pub fn modifies(counter: *u32, bytes: []u8) struct { *u32, []u8 } {
                return .{ counter, bytes };
            }
            pub fn old(counter: *u32, bytes: []u8) u32 {
                _ = bytes;
                return counter.*;
            }
            pub fn ensures(result: void, before: u32, counter: *u32, bytes: []u8) bool {
                _ = result;
                _ = bytes;
                return counter.* == before + 1;
            }
        });
    };
    var counter: u32 = 4;
    var bytes = [_]u8{ 0, 0, 0 };
    Bump.bump_contract.check(.{ &counter, &bytes });
    try std.testing.expectEqual(5, counter);
    const places = Bump.bump_contract.places;
    try std.testing.expectEqual(@intFromPtr(&counter), @intFromPtr(places[0].ptr));
    try std.testing.expectEqual(4, places[0].bytes);
    try std.testing.expectEqual(@intFromPtr(&bytes), @intFromPtr(places[1].ptr));
    try std.testing.expectEqual(3, places[1].bytes);
    try std.testing.expectEqual(2, Bump.bump_contract.checked.places_len);
}
