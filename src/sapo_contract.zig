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
const sapo_contract_stub = @import("sapo_contract_stub.zig");
const Stub = sapo_contract_stub.Stub;
const check_function = sapo_contract_stub.check_function;
const check_path = sapo_contract_stub.check_path;
const stand_in_of = sapo_contract_stub.stand_in_of;
const sapo_contract_spec = @import("sapo_contract_spec.zig");
const check_spec = sapo_contract_spec.check_spec;
const result_of = sapo_contract_spec.result_of;
const function_type_of = sapo_contract_spec.function_type_of;

/// The message of a failed `requires`: the report names the check `requires`.
pub const requires_message = "the arguments meet the requires of the contract";
/// The message of a failed `ensures`: the report names the check `ensures`.
pub const ensures_message = "the result meets the ensures of the contract";
/// The message of a failed `decreases`: the report names the check `decreases`.
pub const decreases_message = "the call lowers the decreases value of the contract";

/// The most parameters that a function under a contract takes: the most that a stub replaces.
pub const parameters_max = sapo_contract_stub.parameters_max;

/// The most places that the `modifies` of a contract gives.
pub const places_max = sapo_contract_spec.places_max;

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
    /// The function under the contract. With a `path`, it is a function of the same type, and the
    /// driver sends each call of it to the function of the path (decision 65).
    function: *const anyopaque,
    /// The path that names the function under the contract, or empty when Zig names it.
    path: []const u8 = "",
    /// The stand-in of each call that the function makes of itself while `check` runs it: a
    /// function with the parameters of `function` (decision 56). It checks `decreases`, then
    /// stands in for `function` as `stub` does.
    inner: *const anyopaque,
    /// The places that `check` writes before it calls the function: a `[places_len]Place`.
    places: *const anyopaque,
    /// The count of the places: 0 when the spec declares no `modifies`.
    places_len: u32,
};

/// The contract of `function`: a function, or the path of one that no Zig expression names, as
/// `sapo.stub_private` takes it. A path names a private function of another file, or a generic
/// function. Its `Spec` declares `ensures`, which gives the types of the function (decision 65).
/// `Spec` declares one or more of these clauses, each a `pub fn`:
///
/// - `requires` takes the arguments of `function` and gives a `bool`. A missing one holds.
/// - `modifies` takes the arguments and gives a tuple of the mutable pointers and slices that
///   `function` may write. A missing one lets `function` write only its own locals.
/// - `old` takes the arguments before the call and gives a value of any type.
/// - `ensures` takes the result, then the value of `old` when the spec declares it, then the
///   arguments, and gives a `bool`. A missing one holds.
/// - `decreases` takes the arguments and gives an unsigned integer or a tuple of them. Each call
///   that the function makes of itself must give a lower value than the call that `check`
///   makes. A tuple is lower when its first field that differs is lower (decision 56).
///
/// `check(arguments)` proves the contract for each argument that meets `requires`. The proof that
/// calls it names the contract in its options: `.contract = <contract>.checked`. `stub` stands in
/// for `function` in another proof. It asserts `requires`, gives each place of `modifies` any
/// value, and then gives any result that meets `ensures`. While `check` runs `function`, each
/// call of `function` takes the stub, after it checks `decreases` (decision 56).
pub fn Contract(comptime function: anytype, comptime Spec: type) type {
    const path: []const u8 = comptime path_of(function);
    const Function = FunctionType(function, Spec);
    comptime check_function(Function, .contract);
    comptime check_spec(Function, Spec);
    const Result = @typeInfo(Function).@"fn".return_type.?;
    const Arguments = std.meta.ArgsTuple(Function);
    const Targets = if (@hasDecl(Spec, "modifies")) result_of(Spec.modifies) else @TypeOf(.{});
    const targets_len = @typeInfo(Targets).@"struct".fields.len;
    const Old = if (@hasDecl(Spec, "old")) result_of(Spec.old) else void;
    return struct {
        /// The function that `check` calls.
        const called: Function = called_of(Function, function, unnamed);

        /// The places that `modifies` gave for the last call of `check`. CBMC checks each write
        /// of `function` against them.
        pub var places: [targets_len]Place = undefined;
        /// The value of `old` that `before_call` kept for `after_call`.
        var kept: Old = undefined;
        /// The value of `decreases` for the call that `check` makes, which each inner call lowers.
        var measure: Measure(Spec) = undefined;

        /// Proves the contract for `arguments`: when they meet `requires`, `function` writes only
        /// the places of `modifies`, and its result meets `ensures`.
        pub fn check(arguments: Arguments) void {
            sapo.assume(requires(arguments));
            const before = start(arguments);
            const result = @call(.auto, called, arguments);
            finish(result, before, arguments);
        }

        /// The contract that a proof checks: `.contract = <contract>.checked`.
        pub const checked: ContractCheck = .{
            .check = @ptrCast(&check),
            .requires = @ptrCast(&requires),
            .before_call = @ptrCast(&before_call),
            .after_call = @ptrCast(&after_call),
            .function = @ptrCast(&called),
            .path = path,
            .inner = @ptrCast(&stand_in_of(Function, inner)),
            .places = @ptrCast(&places),
            .places_len = targets_len,
        };

        /// The stub that stands in for `function` with this contract.
        pub const stub: Stub = .{
            .original = original_of(function),
            .replacement = @ptrCast(&stand_in_of(Function, abstraction)),
            .contract = @ptrCast(&check),
            .path = path,
        };

        /// Holds the place of the function of `path`. In a proof, the driver sends each call of it to
        /// that function.
        fn unnamed(arguments: Arguments) Result {
            _ = arguments;
            @panic("sapo.Contract: only a proof can call the function of the path " ++ path);
        }

        fn before_call(arguments: Arguments) void {
            kept = start(arguments);
        }

        fn after_call(result: Result, arguments: Arguments) void {
            finish(result, kept, arguments);
        }

        /// The value of `old`, after it keeps the places of `modifies` and the value of
        /// `decreases` for CBMC. It is inline, as `finish` is, so that a trace of `check` holds no
        /// call of Sapo's own.
        inline fn start(arguments: Arguments) Old {
            const before = old(arguments);
            places = places_of(targets_len, modifies(arguments));
            measure = measure_of(Spec, arguments);
            return before;
        }

        inline fn finish(result: Result, before: Old, arguments: Arguments) void {
            clause(sapo_check.ensures_prefix, ensures(result, before, arguments), ensures_message);
        }

        /// Stands in for a call that `function` makes of itself while `check` runs it.
        fn inner(arguments: Arguments) Result {
            check_decreases(Spec, arguments, measure);
            return abstraction(arguments);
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

/// Whether `function` of `Contract` is a path, and not a function.
fn is_path(comptime function: anytype) bool {
    return @typeInfo(@TypeOf(function)) == .pointer;
}

/// The type of the function under the contract: that of `function`, or for a path the one that
/// the `ensures` of `Spec` gives.
fn FunctionType(comptime function: anytype, comptime Spec: type) type {
    return if (is_path(function)) function_type_of(Spec) else @TypeOf(function);
}

/// The function that `check` calls: `function`, or for a path one that runs `unnamed`.
fn called_of(comptime Function: type, comptime function: anytype, comptime unnamed: anytype) Function {
    return if (is_path(function)) stand_in_of(Function, unnamed) else function;
}

/// The address of `function`, or null for a path.
fn original_of(comptime function: anytype) ?*const anyopaque {
    return if (is_path(function)) null else @ptrCast(&function);
}

/// The path that `function` is, after its check, or an empty text for a function.
fn path_of(comptime function: anytype) []const u8 {
    if (!is_path(function)) return "";
    const path: []const u8 = function;
    check_path("Contract", "function", path);
    return path;
}

/// The type of the value of the `decreases` of `Spec`: void when it declares none.
fn Measure(comptime Spec: type) type {
    return if (@hasDecl(Spec, "decreases")) result_of(Spec.decreases) else void;
}

/// The value of the `decreases` of `Spec` for `arguments`.
inline fn measure_of(comptime Spec: type, arguments: anytype) Measure(Spec) {
    if (!@hasDecl(Spec, "decreases")) return {};
    return @call(.auto, Spec.decreases, arguments);
}

/// Checks that an inner call with `arguments` gives a lower value of the `decreases` of `Spec`
/// than `bound`, the value of the call that `check` makes.
inline fn check_decreases(comptime Spec: type, arguments: anytype, bound: Measure(Spec)) void {
    if (!@hasDecl(Spec, "decreases")) return;
    clause(sapo_check.decreases_prefix, is_lower(measure_of(Spec, arguments), bound), decreases_message);
}

/// Whether `value` is lower than `bound`: an unsigned integer, or a tuple of them whose first field
/// that differs is lower.
fn is_lower(value: anytype, bound: @TypeOf(value)) bool {
    if (@typeInfo(@TypeOf(value)) == .int) return value < bound;
    inline for (value, bound) |field, bound_field| {
        if (field != bound_field) return field < bound_field;
    }
    return false;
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

test "is_lower orders an unsigned integer, and a tuple by its first field that differs" {
    try std.testing.expect(is_lower(@as(u8, 2), 3));
    try std.testing.expect(!is_lower(@as(u8, 3), 3));
    const Pair = struct { u8, u8 };
    try std.testing.expect(is_lower(Pair{ 1, 9 }, Pair{ 2, 0 }));
    try std.testing.expect(is_lower(Pair{ 2, 0 }, Pair{ 2, 1 }));
    try std.testing.expect(!is_lower(Pair{ 2, 1 }, Pair{ 2, 1 }));
    try std.testing.expect(!is_lower(Pair{ 3, 0 }, Pair{ 2, 9 }));
}

test "the stand-in of inner calls takes the parameters of its function, apart from the stub" {
    const inner: *const fn (u32, u32) u32 = @ptrCast(@alignCast(midpoint_contract.checked.inner));
    try std.testing.expect(@intFromPtr(inner) != @intFromPtr(midpoint_contract.stub.replacement));
    try std.testing.expect(@intFromPtr(inner) != @intFromPtr(&midpoint));
}

test "a contract's stub takes the parameters of its function" {
    const replacement: *const fn (u32, u32) u32 = @ptrCast(@alignCast(midpoint_contract.stub.replacement));
    try std.testing.expect(@intFromPtr(replacement) != @intFromPtr(&midpoint));
    try std.testing.expectEqual(@intFromPtr(&midpoint), @intFromPtr(midpoint_contract.stub.original.?));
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
