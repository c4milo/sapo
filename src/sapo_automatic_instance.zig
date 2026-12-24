//! The instances of a generic function (decision 34). `sapo shapes` reads the shape of each
//! parameter from the source, since `@typeInfo` gives no type to a parameter that depends on a
//! `comptime` parameter. Each `comptime` type parameter and each `anytype` parameter takes each
//! type of `.types`, and an integer `comptime` parameter takes the value 2.

const std = @import("std");

/// The value that an integer `comptime` parameter takes, as Kani gives a `usize` const generic
/// (decision 34, ruling 3).
pub const comptime_int_value = 2;
/// The most instances that one generic function takes. Each `comptime` type parameter and each
/// `anytype` parameter takes each type of `.types`, so the count multiplies.
pub const instances_max = 64;

/// The reason of a generic function whose shapes the step did not read.
pub const no_shapes_reason = "it is generic, and Sapo read no shape of its parameters";

/// How a proof gives one argument of an instance.
pub const Argument = union(enum) {
    /// A `comptime` type parameter takes this type.
    type_value: type,
    /// An integer `comptime` parameter takes this value.
    int_value: comptime_int,
    /// Each other parameter takes a value of this type, which the proof makes.
    runtime: type,
};

/// An instance: the text after the function's name in its path, as `(u8)`, and its arguments.
pub const Plan = struct {
    suffix: []const u8,
    arguments: []const Argument,
};

/// The instances of a generic function, or why it takes none.
pub const Plans = union(enum) {
    plans: []const Plan,
    refused: []const u8,
};

/// The kinds of a parameter that `sapo shapes` writes, as `src/driver/shapes_read.zig` names them.
const Kind = enum { comptime_type, comptime_value, any, runtime, value, const_slice, slice, const_pointer, pointer, optional, other };

const Param = struct {
    kind: Kind,
    of: usize,
};

/// The instances of the function `name` of `Holder`, from the shapes of `table`, with each type
/// of `types`. `table` declares a struct for each `@typeName`, which declares each function as a
/// tuple of parameter lists, as `sapo shapes` writes them.
pub fn plans(comptime Holder: type, comptime name: []const u8, comptime types: []const type, comptime table: type) Plans {
    const F = @TypeOf(@field(Holder, name));
    const params = fitting_params(F, @typeName(Holder), name, table) orelse return .{ .refused = no_shapes_reason };
    if (refusal(F, params)) |reason| return .{ .refused = reason };
    var count: usize = 1;
    for (params) |param| {
        if (param.kind != .comptime_type and param.kind != .any) continue;
        count *= types.len;
        if (count > instances_max) return .{ .refused = std.fmt.comptimePrint("it takes more than {d} instances", .{instances_max}) };
    }
    var found: []const Plan = &.{};
    for (0..count) |number| {
        found = found ++ .{plan_of(F, params, types, number)};
    }
    return .{ .plans = found };
}

/// The first parameter list of the function `name` of the type `holder` in `table` that fits the
/// type `F` of the function, or null.
fn fitting_params(comptime F: type, comptime holder: []const u8, comptime name: []const u8, comptime table: type) ?[]const Param {
    if (!@hasDecl(table, holder)) return null;
    const Functions = @field(table, holder);
    if (!@hasDecl(Functions, name)) return null;
    for (@field(Functions, name)) |alternative| {
        var params: []const Param = &.{};
        for (alternative) |param| params = params ++ .{Param{ .kind = param.kind, .of = param.of }};
        if (fits(F, params)) return params;
    }
    return null;
}

/// Whether each parameter of `params` fits the parameter of `F` at its place: a `comptime`
/// parameter where `F` has one, a type where `@typeInfo` gives one, and none where it gives none.
fn fits(comptime F: type, comptime params: []const Param) bool {
    const info = @typeInfo(F).@"fn";
    if (info.params.len != params.len) return false;
    const flags = comptime_flags(F);
    for (params, info.params, flags) |param, actual, is_comptime| {
        const wanted = switch (param.kind) {
            .comptime_type => is_comptime and actual.type == type,
            .comptime_value => is_comptime and actual.type != null and actual.type != type,
            .runtime => !is_comptime and actual.type != null,
            else => !is_comptime and actual.type == null,
        };
        if (!wanted) return false;
    }
    return true;
}

/// Whether each parameter of `F` is `comptime`. `@typeInfo` has no such flag, so the function
/// reads the type's name, as `fn (comptime type, anytype) bool`.
fn comptime_flags(comptime F: type) [@typeInfo(F).@"fn".params.len]bool {
    const text = @typeName(F);
    var flags: [@typeInfo(F).@"fn".params.len]bool = @splat(false);
    var index: usize = 0;
    var depth: usize = 0;
    var start = std.mem.indexOfScalar(u8, text, '(').? + 1;
    for (text[start..], start..) |byte, at| {
        switch (byte) {
            '(', '[', '{' => depth += 1,
            ')', ']', '}' => if (depth == 0) break else {
                depth -= 1;
            },
            ',' => if (depth == 0) {
                flags[index] = std.mem.startsWith(u8, std.mem.trimStart(u8, text[start..at], " "), "comptime ");
                index += 1;
                start = at + 1;
            },
            else => {},
        }
    }
    if (index < flags.len) flags[index] = std.mem.startsWith(u8, std.mem.trimStart(u8, text[start..], " "), "comptime ");
    return flags;
}

/// Why the parameters take no instance: a shape that Sapo does not read, or a `comptime`
/// parameter that takes no value. Null when each one takes its argument.
fn refusal(comptime F: type, comptime params: []const Param) ?[]const u8 {
    const info = @typeInfo(F).@"fn";
    for (params, info.params, 1..) |param, actual, number| {
        if (param.kind == .other) return std.fmt.comptimePrint("Sapo reads no shape of argument {d}", .{number});
        if (param.kind != .comptime_value) continue;
        const T = actual.type.?;
        if (@typeInfo(T) != .int or std.math.maxInt(T) < comptime_int_value) {
            return std.fmt.comptimePrint("Sapo gives no value to comptime argument {d}, of type {s}", .{ number, @typeName(T) });
        }
    }
    return null;
}

/// The instance `number`: its digits in base `types.len` choose the type of each variable, the
/// first variable the highest digit, so that the instances come in the order of `types`.
fn plan_of(comptime F: type, comptime params: []const Param, comptime types: []const type, comptime number: usize) Plan {
    const info = @typeInfo(F).@"fn";
    var digits: [params.len]usize = @splat(0);
    var rest = number;
    var index = params.len;
    while (index > 0) {
        index -= 1;
        if (params[index].kind != .comptime_type and params[index].kind != .any) continue;
        digits[index] = rest % types.len;
        rest /= types.len;
    }
    var arguments: [params.len]Argument = undefined;
    var parts: []const u8 = "";
    for (params, info.params, digits, 0..) |param, actual, digit, at| {
        arguments[at] = switch (param.kind) {
            .comptime_type => .{ .type_value = types[digit] },
            .any => .{ .runtime = types[digit] },
            .comptime_value => .{ .int_value = comptime_int_value },
            .runtime => .{ .runtime = actual.type.? },
            else => .{ .runtime = Shaped(param.kind, arguments[param.of].type_value) },
        };
        const part = switch (param.kind) {
            .comptime_type, .any => @typeName(types[digit]),
            .comptime_value => std.fmt.comptimePrint("{d}", .{comptime_int_value}),
            else => continue,
        };
        parts = if (parts.len == 0) part else parts ++ ", " ++ part;
    }
    const final = arguments;
    return .{ .suffix = "(" ++ parts ++ ")", .arguments = &final };
}

/// The type of a parameter of the shape `kind` over `T`.
fn Shaped(comptime kind: Kind, comptime T: type) type {
    return switch (kind) {
        .value => T,
        .const_slice => []const T,
        .slice => []T,
        .const_pointer => *const T,
        .pointer => *T,
        .optional => ?T,
        else => unreachable,
    };
}

/// The call of an instance of `function` with `arguments`. `F` is the type of a function of the
/// runtime arguments alone, and `positions` holds the place of each of them among the parameters
/// of `function`.
pub fn Instance(comptime function: anytype, comptime arguments: []const Argument) type {
    return struct {
        const runtime_types = types: {
            var found: []const type = &.{};
            for (arguments) |argument| if (argument == .runtime) {
                found = found ++ .{argument.runtime};
            };
            break :types found;
        };
        const Return = @TypeOf(@call(.auto, function, joined(arguments, 0, @as(@Tuple(runtime_types), undefined))));
        pub const F = @Fn(runtime_types, &@splat(.{}), Return, .{});
        pub const positions = places: {
            var found: [runtime_types.len]usize = undefined;
            var count: usize = 0;
            for (arguments, 0..) |argument, index| if (argument == .runtime) {
                found[count] = index;
                count += 1;
            };
            const final = found;
            break :places final;
        };

        pub inline fn call(runtime: anytype) Return {
            return @call(.auto, function, joined(arguments, 0, runtime));
        }
    };
}

/// The call of a function that is not generic: `F` is its type.
pub fn Plain(comptime function: anytype) type {
    return struct {
        pub const F = @TypeOf(function);
        pub const positions = places: {
            var found: [@typeInfo(F).@"fn".params.len]usize = undefined;
            for (&found, 0..) |*place, index| place.* = index;
            const final = found;
            break :places final;
        };

        pub inline fn call(runtime: anytype) @typeInfo(F).@"fn".return_type.? {
            return @call(.auto, function, runtime);
        }
    };
}

/// The arguments of a call from `arguments[index..]`: each `comptime` argument as a `comptime`
/// field of the tuple, and each runtime argument from `runtime`, in order.
inline fn joined(comptime arguments: []const Argument, comptime index: usize, runtime: anytype) Joined(arguments, index, @TypeOf(runtime)) {
    if (index == arguments.len) return .{};
    return piece(arguments, index, runtime) ++ joined(arguments, index + 1, runtime);
}

fn Joined(comptime arguments: []const Argument, comptime index: usize, comptime Runtime: type) type {
    return @TypeOf(joined: {
        const runtime: Runtime = undefined;
        if (index == arguments.len) break :joined .{};
        break :joined piece(arguments, index, runtime) ++ joined(arguments, index + 1, runtime);
    });
}

inline fn piece(comptime arguments: []const Argument, comptime index: usize, runtime: anytype) Piece(arguments, index) {
    return switch (arguments[index]) {
        .type_value => |T| .{T},
        .int_value => |value| .{value},
        .runtime => .{runtime[comptime runtime_index(arguments, index)]},
    };
}

fn Piece(comptime arguments: []const Argument, comptime index: usize) type {
    return switch (arguments[index]) {
        .type_value => |T| @TypeOf(.{T}),
        .int_value => |value| @TypeOf(.{value}),
        .runtime => |T| struct { T },
    };
}

/// The place in the tuple of runtime arguments of argument `index`.
fn runtime_index(comptime arguments: []const Argument, comptime index: usize) usize {
    var count: usize = 0;
    for (arguments[0..index]) |argument| count += @intFromBool(argument == .runtime);
    return count;
}

const testing = std.testing;

/// A module of the tests: a generic function of each shape that `sapo shapes` reads, and of
/// each that Sapo refuses.
const Generics = struct {
    pub fn last(comptime T: type, items: []const T) ?T {
        return if (items.len == 0) null else items[items.len - 1];
    }
    pub fn even(value: anytype) bool {
        return value % 2 == 0;
    }
    pub fn zeros(comptime len: u8, fill: u8) [len]u8 {
        return @splat(fill);
    }
    pub fn pair(comptime A: type, comptime B: type, a: A, b: *const B) u64 {
        return @as(u64, a) + b.*;
    }
    pub fn flagged(comptime flag: bool, value: u8) u8 {
        return if (flag) value else 0;
    }
    pub fn narrow(comptime width: u1) u8 {
        return width;
    }
    pub fn nested(comptime T: type, items: []const []const T) usize {
        return items.len;
    }
    pub fn unread(comptime T: type) usize {
        return @sizeOf(T);
    }
    pub fn sized(comptime T: type) usize {
        return @sizeOf(T);
    }
};

/// The shapes that `sapo shapes` writes for `Generics`, with a list that does not fit before the
/// list of `even` and of `sized`.
const generic_shapes = struct {
    pub const @"sapo_automatic_instance.Generics" = struct {
        pub const last = .{.{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .const_slice, .of = 0 } }};
        pub const even = .{ .{.{ .kind = .runtime, .of = 0 }}, .{.{ .kind = .any, .of = 0 }} };
        pub const zeros = .{.{ .{ .kind = .comptime_value, .of = 0 }, .{ .kind = .runtime, .of = 0 } }};
        pub const pair = .{.{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .value, .of = 0 }, .{ .kind = .const_pointer, .of = 1 } }};
        pub const flagged = .{.{ .{ .kind = .comptime_value, .of = 0 }, .{ .kind = .runtime, .of = 0 } }};
        pub const narrow = .{.{.{ .kind = .comptime_value, .of = 0 }}};
        pub const nested = .{.{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .other, .of = 0 } }};
        pub const sized = .{ .{.{ .kind = .comptime_value, .of = 0 }}, .{.{ .kind = .comptime_type, .of = 0 }} };
    };
};

fn expect_suffixes(comptime name: []const u8, comptime types: []const type, comptime expected: []const []const u8) !void {
    const found = comptime plans(Generics, name, types, generic_shapes).plans;
    try testing.expectEqual(expected.len, found.len);
    inline for (expected, 0..) |suffix, index| try testing.expectEqualStrings(suffix, found[index].suffix);
}

test "plans gives each choice of the types, in their order, and an integer the value 2" {
    try expect_suffixes("last", &.{ u8, u16 }, &.{ "(u8)", "(u16)" });
    try expect_suffixes("even", &.{u8}, &.{"(u8)"});
    // A comptime value of type `type` is a comptime type: the first list does not fit.
    try expect_suffixes("sized", &.{u16}, &.{"(u16)"});
    try expect_suffixes("zeros", &.{ u8, u16 }, &.{"(2)"});
    try expect_suffixes("pair", &.{ u8, u16 }, &.{ "(u8, u8)", "(u8, u16)", "(u16, u8)", "(u16, u16)" });
    const arguments = comptime plans(Generics, "pair", &.{ u8, u16 }, generic_shapes).plans[1].arguments;
    try testing.expect(arguments[0].type_value == u8 and arguments[1].type_value == u16);
    try testing.expect(arguments[2].runtime == u8 and arguments[3].runtime == *const u16);
}

fn expect_refused(comptime name: []const u8, comptime types: []const type, comptime reason: []const u8) !void {
    try testing.expectEqualStrings(reason, comptime plans(Generics, name, types, generic_shapes).refused);
}

test "plans refuses a function with no shape, an unread shape, a comptime value of no integer, and too many instances" {
    try expect_refused("unread", &.{u8}, no_shapes_reason);
    try expect_refused("nested", &.{u8}, "Sapo reads no shape of argument 2");
    try expect_refused("flagged", &.{u8}, "Sapo gives no value to comptime argument 1, of type bool");
    try expect_refused("narrow", &.{u8}, "Sapo gives no value to comptime argument 1, of type u1");
    comptime std.debug.assert(instances_max == 64);
    const types = [_]type{ u8, u16, u32, u64, i8, i16, i32, i64, usize };
    try expect_refused("pair", &types, "it takes more than 64 instances");
    try testing.expectEqual(64, (comptime plans(Generics, "pair", types[0..8], generic_shapes).plans).len);
}

test "an instance calls its function with the comptime arguments and the ones the proof makes" {
    const last = Instance(Generics.last, comptime plans(Generics, "last", &.{u8}, generic_shapes).plans[0].arguments);
    try testing.expect(last.F == fn ([]const u8) ?u8);
    try testing.expectEqualSlices(usize, &.{1}, &last.positions);
    try testing.expectEqual(@as(?u8, 2), last.call(.{&[_]u8{ 1, 2 }}));
    const zeros = Instance(Generics.zeros, comptime plans(Generics, "zeros", &.{u8}, generic_shapes).plans[0].arguments);
    try testing.expectEqual([2]u8{ 7, 7 }, zeros.call(.{7}));
    const pair = Instance(Generics.pair, comptime plans(Generics, "pair", &.{ u8, u16 }, generic_shapes).plans[1].arguments);
    try testing.expectEqualSlices(usize, &.{ 2, 3 }, &pair.positions);
    try testing.expectEqual(@as(u64, 301), pair.call(.{ 1, &@as(u16, 300) }));
}

fn add(a: u8, b: u8) u8 {
    return a +% b;
}

test "a plain call takes each argument at its own place" {
    const plain = Plain(add);
    try testing.expect(plain.F == fn (u8, u8) u8);
    try testing.expectEqualSlices(usize, &.{ 0, 1 }, &plain.positions);
    try testing.expectEqual(3, plain.call(.{ 1, 2 }));
}

test "comptime_flags reads each comptime parameter from the name of the type" {
    try testing.expectEqual([2]bool{ true, false }, comptime comptime_flags(@TypeOf(Generics.last)));
    try testing.expectEqual([4]bool{ true, true, false, false }, comptime comptime_flags(@TypeOf(Generics.pair)));
    try testing.expectEqual([2]bool{ false, true }, comptime comptime_flags(fn (*const fn (u8, u8) void, comptime u8) void));
}
