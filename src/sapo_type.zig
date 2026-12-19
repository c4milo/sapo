//! The declarations that a type makes for sapo (decision 32). `sapo_any` makes the values of the
//! type, and `sapo_invariant` states the rule that each value of the type keeps. `sapo.any` calls
//! the first and assumes the second. An automatic proof checks the rule of each value that a call
//! can change. Each one is `pub`, since Zig gives sapo no private declaration of another file.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_check = @import("sapo_check.zig");
const proof_build = @import("sapo_replay.zig").proof_build;

/// The name of the function that makes the values of a type `T`: `pub fn sapo_any() T`.
pub const any_name = "sapo_any";
/// The name of the function that states the rule of a type `T`: `pub fn sapo_invariant(value: T)
/// bool`, or one that takes `*const T`.
pub const invariant_name = "sapo_invariant";

/// Whether `T` is a struct, an enum or a union that declares `name`.
fn declares(comptime T: type, comptime name: []const u8) bool {
    return switch (@typeInfo(T)) {
        .@"struct", .@"enum", .@"union" => @hasDecl(T, name),
        else => false,
    };
}

/// Whether `T` declares `sapo_any`. A declaration of another type is a compile error.
pub fn has_any(comptime T: type) bool {
    if (!declares(T, any_name)) return false;
    if (@TypeOf(@field(T, any_name)) != fn () T) {
        @compileError("sapo: " ++ @typeName(T) ++ ".sapo_any must be a function that takes nothing and gives a " ++ @typeName(T));
    }
    return true;
}

/// Whether `T` declares `sapo_invariant`. A declaration of another type is a compile error.
pub fn has_invariant(comptime T: type) bool {
    if (!declares(T, invariant_name)) return false;
    const F = @TypeOf(@field(T, invariant_name));
    if (F != fn (T) bool and F != fn (*const T) bool) {
        @compileError("sapo: " ++ @typeName(T) ++ ".sapo_invariant must be a function that takes a " ++ @typeName(T) ++ " or a *const " ++ @typeName(T) ++ " and gives a bool");
    }
    return true;
}

/// Whether `value` keeps the rule of `T`. A type with no rule keeps it.
pub inline fn holds(comptime T: type, value: T) bool {
    if (comptime !has_invariant(T)) return true;
    const rule = @field(T, invariant_name);
    if (@TypeOf(rule) == fn (*const T) bool) return rule(&value);
    return rule(value);
}

/// A value of `T` from its `sapo_any`, which keeps the rule of `T`.
pub inline fn make(comptime T: type) T {
    const value = T.sapo_any();
    assume_invariant(T, value);
    return value;
}

/// Keeps only the values that the rule of `T` takes.
pub inline fn assume_invariant(comptime T: type, value: T) void {
    if (comptime has_invariant(T)) sapo.assume(holds(T, value));
}

/// Checks after a call of `function` that the value at its argument `argument` keeps the rule of
/// its type.
pub inline fn check_argument(comptime function: []const u8, comptime argument: usize, value: anytype) void {
    const T = @TypeOf(value);
    if (comptime !has_invariant(T)) return;
    check(holds(T, value), std.fmt.comptimePrint("{s} breaks the invariant of argument {d}", .{ function, argument }));
}

/// Checks that the result of `function` keeps the rule of its type: the result itself, or the
/// payload of an optional or of an error union.
pub inline fn check_result(comptime function: []const u8, result: anytype) void {
    const T = @TypeOf(result);
    if (comptime @typeInfo(T) == .optional) {
        if (result) |payload| check_result(function, payload);
        return;
    }
    if (comptime @typeInfo(T) == .error_union) {
        const payload = result catch return;
        return check_result(function, payload);
    }
    if (comptime !has_invariant(T)) return;
    check(holds(T, result), function ++ " gives a result that breaks the invariant of its type");
}

/// The check `[type_invariant]`. The driver places it at the line of the function that the automatic
/// proof proves.
inline fn check(condition: bool, comptime message: []const u8) void {
    if (!proof_build) {
        if (!condition) @panic("sapo: " ++ message);
        return;
    }
    const call = @extern(*const fn (bool) callconv(.c) void, .{ .name = sapo_check.symbol(sapo_check.invariant_prefix, message) });
    call(condition);
}

// Tests.

const testing = std.testing;
const replay_taken = @import("sapo_replay.zig").replay_taken;

/// A range whose low end is at most its high end.
const Range = struct {
    low: u8,
    high: u8,

    pub fn sapo_invariant(range: Range) bool {
        return range.low <= range.high;
    }
};

/// A count below 10, whose rule takes a pointer, and whose values come from its `sapo_any`.
const Count = struct {
    value: u8,

    pub fn sapo_any() Count {
        return .{ .value = sapo.any(u8) / 2 };
    }

    pub fn sapo_invariant(count: *const Count) bool {
        return count.value < 10;
    }
};

test "holds reads a rule that takes a value or a pointer, and a type with no rule keeps it" {
    try testing.expect(holds(Range, .{ .low = 1, .high = 1 }));
    try testing.expect(!holds(Range, .{ .low = 2, .high = 1 }));
    try testing.expect(holds(Count, .{ .value = 9 }));
    try testing.expect(!holds(Count, .{ .value = 10 }));
    try testing.expect(holds(u8, 200));
    try testing.expect(comptime has_any(Count) and !has_any(Range) and !has_any(u8));
}

test "sapo.any gives a value that keeps the rule of its type" {
    const Proof = struct {
        var range: Range = undefined;
        var count: Count = undefined;
        fn run() void {
            range = sapo.any(Range);
            count = sapo.any(Count);
        }
    };
    try testing.expectEqual(3, replay_taken(Proof.run, &.{ 3, 5, 18 }));
    try testing.expectEqual(Range{ .low = 3, .high = 5 }, Proof.range);
    try testing.expectEqual(Count{ .value = 9 }, Proof.count);
}

/// Types of each kind whose rule counts its calls, so that a test sees each call of a rule.
const Counted = struct {
    var calls: u32 = 0;

    fn rule() bool {
        calls += 1;
        return true;
    }

    const Flag = enum(u2) {
        off,
        on,
        pub fn sapo_invariant(_: Flag) bool {
            return rule();
        }
    };

    const Choice = union(enum) {
        byte: u8,
        flag: bool,
        pub fn sapo_invariant(_: Choice) bool {
            return rule();
        }
    };

    const Nibbles = packed struct {
        low: u4,
        high: u4,
        pub fn sapo_invariant(_: Nibbles) bool {
            return rule();
        }
    };
};

test "sapo.any assumes the rule of an enum, a union and a packed struct" {
    const Proof = struct {
        fn run() void {
            _ = sapo.any(Counted.Flag);
            _ = sapo.any(Counted.Choice);
            _ = sapo.any(Counted.Nibbles);
        }
    };
    Counted.calls = 0;
    try testing.expectEqual(4, replay_taken(Proof.run, &.{ 1, 0, 7, 0x21 }));
    try testing.expectEqual(3, Counted.calls);
}

test "check_result reads the payload of an optional and of an error union" {
    Counted.calls = 0;
    check_result("f", @as(?Counted.Flag, null));
    check_result("f", @as(error{Full}!Counted.Flag, error.Full));
    try testing.expectEqual(0, Counted.calls);
    check_result("f", @as(?Counted.Flag, .on));
    check_result("f", @as(error{Full}!?Counted.Flag, .off));
    check_result("f", Counted.Flag.on);
    try testing.expectEqual(3, Counted.calls);
    check_argument("f", 1, Counted.Flag.on);
    check_argument("f", 1, @as(u8, 7));
    try testing.expectEqual(4, Counted.calls);
}
