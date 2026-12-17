//! Stubs and contracts (decision 15), as Kani's `#[kani::stub]`, `#[kani::requires]`,
//! `#[kani::ensures]`, `#[kani::proof_for_contract]` and `#[kani::stub_verified]` give them.
//!
//! A stub makes a proof call one function in place of another. A contract states what a function
//! needs from its arguments, `requires`, and what it gives back, `ensures`. A proof checks the
//! contract once, and other proofs stub the function with the contract: CBMC then reasons about
//! the contract in place of the function's body.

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

/// The contract of `function`. `Spec` declares `pub fn requires`, which takes the arguments of
/// `function` and gives a `bool`, or `pub fn ensures`, which takes the result and then the
/// arguments, or both. A missing one holds for each value.
///
/// - `check(arguments)` proves the contract for each argument that meets `requires`. The proof
///   that calls it names the contract in its options: `.contract = &<contract>.check`.
/// - `stub` stands in for `function` in another proof. It asserts `requires`, gives each value
///   that a mutable pointer or slice argument reaches any value, and then gives any result that
///   meets `ensures`.
pub fn Contract(comptime function: anytype, comptime Spec: type) type {
    const Function = @TypeOf(function);
    comptime check_function(Function);
    comptime check_spec(Spec);
    const Result = @typeInfo(Function).@"fn".return_type.?;
    const Arguments = std.meta.ArgsTuple(Function);
    return struct {
        /// Proves the contract for `arguments`: when they meet `requires`, the result of
        /// `function` meets `ensures`.
        pub fn check(arguments: Arguments) void {
            sapo.assume(requires(arguments));
            const result = @call(.auto, function, arguments);
            clause(sapo_check.ensures_prefix, ensures(result, arguments), ensures_message);
        }

        /// The stub that stands in for `function` with this contract.
        pub const stub: Stub = .{
            .original = @ptrCast(&function),
            .replacement = @ptrCast(&stand_in_of(Function, abstraction)),
            .contract = @ptrCast(&check),
        };

        fn abstraction(arguments: Arguments) Result {
            clause(sapo_check.requires_prefix, requires(arguments), requires_message);
            havoc(arguments);
            const result = sapo.any(Result);
            sapo.assume(ensures(result, arguments));
            return result;
        }

        fn requires(arguments: Arguments) bool {
            if (!@hasDecl(Spec, "requires")) return true;
            return @call(.auto, Spec.requires, arguments);
        }

        fn ensures(result: Result, arguments: Arguments) bool {
            if (!@hasDecl(Spec, "ensures")) return true;
            return @call(.auto, Spec.ensures, .{result} ++ arguments);
        }
    };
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

/// Gives any value to each value that a mutable pointer or slice in `arguments` reaches: the
/// function under the contract may write there.
inline fn havoc(arguments: anytype) void {
    inline for (arguments) |argument| {
        const info = @typeInfo(@TypeOf(argument));
        if (info != .pointer or info.pointer.is_const) continue;
        switch (info.pointer.size) {
            .one => argument.* = sapo.any(info.pointer.child),
            .slice => for (argument) |*element| {
                element.* = sapo.any(info.pointer.child);
            },
            .many, .c => @compileError("sapo.Contract: a many-pointer argument has no length, so " ++
                "the stub cannot give its values any value"),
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

/// Refuses a spec with no clause, and a public declaration with another name. sapo cannot see a
/// declaration that is not `pub`, so a `requires` without `pub` would hold for each value.
fn check_spec(comptime Spec: type) void {
    const decls = @typeInfo(Spec).@"struct".decls;
    if (decls.len == 0) @compileError("sapo.Contract: the spec declares no pub fn requires or pub fn ensures");
    for (decls) |decl| {
        if (!std.mem.eql(u8, decl.name, "requires") and !std.mem.eql(u8, decl.name, "ensures")) {
            @compileError("sapo.Contract: the spec declares " ++ decl.name ++ "; a spec declares only requires and ensures");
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

test "a stub of a function that writes through a pointer gives the pointee any value" {
    const Writes = struct {
        fn clear(values: []u8, first: *u8) void {
            @memset(values, 0);
            first.* = 0;
        }
        const clear_contract = Contract(clear, struct {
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
