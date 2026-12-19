//! The instances of the generic functions of an automatic set (decision 34): the path of each
//! one, the call that its proof makes, and the checks of `.exclude` and `.types_of`.

const std = @import("std");
const sapo_automatic = @import("sapo_automatic.zig");
const sapo_automatic_walk = @import("sapo_automatic_walk.zig");
const sapo_automatic_instance = @import("sapo_automatic_instance.zig");
const AutomaticOptions = sapo_automatic.AutomaticOptions;
const Function = sapo_automatic_walk.Function;
const Plan = sapo_automatic_instance.Plan;

/// The instances of the generic function `name` of `Container`, whose path is `path`, that
/// `options` does not exclude, each with the reason it takes no proof, or null. A function that
/// takes no instance gives one entry, with the reason.
pub fn instances(comptime Container: type, comptime name: []const u8, comptime path: []const u8, comptime options: AutomaticOptions, comptime shapes: type) []const Function {
    const plans = switch (sapo_automatic_instance.plans(Container, name, types_for(options, path), shapes)) {
        .plans => |plans| plans,
        .refused => |reason| return &.{.{ .path = path, .name = sapo_automatic_walk.symbol(path), .refused = reason }},
    };
    var found: []const Function = &.{};
    for (plans) |plan| {
        const instance_path = path ++ plan.suffix;
        // An excluded instance is not made: a type that its function refuses stops the build.
        if (sapo_automatic_walk.excluded(instance_path, options)) continue;
        const F = sapo_automatic_instance.Instance(@field(Container, name), plan.arguments).F;
        found = found ++ .{Function{ .path = instance_path, .name = sapo_automatic_walk.symbol(instance_path), .refused = sapo_automatic.refusal(F) }};
    }
    return found;
}

/// The types of `.types_of` for the function at `path`, or else `.types`.
fn types_for(comptime options: AutomaticOptions, comptime path: []const u8) []const type {
    for (options.types_of) |entry| {
        if (std.mem.eql(u8, entry[0], path)) return entry[1];
    }
    return options.types;
}

/// The call of the proof of the function at `path` from `Module`: an instance of a generic
/// function when the path names its types, as `last(u8)`, and else the function itself.
pub fn Call(comptime Module: type, comptime options: AutomaticOptions, comptime shapes: type, comptime path: []const u8) type {
    const base = sapo_automatic_walk.base_path(path);
    const Container = sapo_automatic_walk.Holder(Module, base);
    const name = sapo_automatic_walk.last_name(base);
    if (base.len == path.len) return sapo_automatic_instance.Plain(@field(Container, name));
    const plan = plan_of(Container, name, options, shapes, path) orelse
        @compileError("sapo.automatic: the set makes no instance " ++ path);
    return sapo_automatic_instance.Instance(@field(Container, name), plan.arguments);
}

/// The plan of the instance at `path` of the function `name` of `Container`, or null.
fn plan_of(comptime Container: type, comptime name: []const u8, comptime options: AutomaticOptions, comptime shapes: type, comptime path: []const u8) ?Plan {
    const base = sapo_automatic_walk.base_path(path);
    const plans = switch (sapo_automatic_instance.plans(Container, name, types_for(options, base), shapes)) {
        .plans => |plans| plans,
        .refused => return null,
    };
    for (plans) |plan| {
        if (std.mem.eql(u8, plan.suffix, path[base.len..])) return plan;
    }
    return null;
}

/// Refuses an instance of `.exclude` that the set does not make, a path of `.types_of` that names
/// no declaration of `Module`, and an entry of `.types_of` with no type.
pub fn check_options(comptime Module: type, comptime options: AutomaticOptions, comptime shapes: type) void {
    for (options.exclude) |path| {
        const base = sapo_automatic_walk.base_path(path);
        if (base.len == path.len) continue;
        const Container = sapo_automatic_walk.Holder(Module, base);
        if (plan_of(Container, sapo_automatic_walk.last_name(base), options, shapes, path) == null) {
            @compileError("sapo.automatic: .exclude names " ++ path ++ ", which the set makes no instance of");
        }
    }
    for (options.types_of) |entry| {
        const path, const types = entry;
        if (!sapo_automatic_walk.has_path(Module, path)) @compileError("sapo.automatic: .types_of names " ++ path ++ ", which the module does not declare");
        if (types.len == 0) @compileError("sapo.automatic: .types_of gives " ++ path ++ " no type");
    }
}

const testing = std.testing;
const replay_taken = @import("sapo_replay.zig").replay_taken;
const functions = sapo_automatic_walk.functions;

/// A module of the tests: generic functions of the module and of a type with a rule.
const Bytes = struct {
    pub fn last(comptime T: type, items: []const T) T {
        return items[items.len - 1];
    }
    pub fn even(value: anytype) bool {
        return value % 2 == 0;
    }
    pub fn plain(value: u8) u8 {
        return value;
    }
    pub const Box = struct {
        value: u8,
        pub var seen: u8 = 0;
        pub fn sapo_invariant(_: Box) bool {
            return true;
        }
        pub fn scaled(box: *Box, comptime factor: u8) void {
            box.value *%= factor;
            seen = box.value;
        }
    };
};

/// The shapes that `sapo shapes` writes for `Bytes`.
const bytes_shapes = struct {
    pub const @"sapo_automatic_generic.Bytes" = struct {
        pub const last = .{.{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .const_slice, .of = 0 } }};
        pub const even = .{.{.{ .kind = .any, .of = 0 }}};
    };
    pub const @"sapo_automatic_generic.Bytes.Box" = struct {
        pub const scaled = .{.{ .{ .kind = .runtime, .of = 0 }, .{ .kind = .comptime_value, .of = 0 } }};
    };
};

fn expect_paths(comptime expected: []const []const u8, comptime found: []const Function) !void {
    try testing.expectEqual(expected.len, found.len);
    inline for (0..@min(expected.len, found.len)) |index| {
        try testing.expectEqualStrings(expected[index], found[index].path);
        try testing.expectEqual(null, found[index].refused);
    }
}

test "the walk makes an instance of a generic function for each type, with the types in its path" {
    const found = comptime functions(Bytes, .{ .types = &.{ u8, u16 } }, bytes_shapes);
    try expect_paths(&.{ "last(u8)", "last(u16)", "even(u8)", "even(u16)", "plain", "Box.scaled(2)" }, found);
    try testing.expectEqualStrings("Box_scaled_2", found[5].name);
    try expect_paths(&.{ "last(u8)", "even(u32)", "plain", "Box.scaled(2)" }, comptime functions(Bytes, .{ .types_of = &.{.{ "even", &.{u32} }} }, bytes_shapes));
}

test "the walk leaves out an excluded instance before it makes it, and each of an excluded function" {
    // even(bool) does not compile, and the build stops if the walk makes it.
    const found = comptime functions(Bytes, .{ .types = &.{bool}, .exclude = &.{ "even(bool)", "Box.scaled" } }, bytes_shapes);
    try expect_paths(&.{ "last(bool)", "plain" }, found);
    try expect_paths(&.{ "even(u8)", "plain", "Box.scaled(2)" }, comptime functions(Bytes, .{ .exclude = &.{"last"} }, bytes_shapes));
    const some = comptime functions(Bytes, .{ .types = &.{ u8, u16 }, .exclude = &.{"last(u16)"} }, bytes_shapes);
    try expect_paths(&.{ "last(u8)", "even(u8)", "even(u16)", "plain", "Box.scaled(2)" }, some);
}

test "a set gives the proof of an instance by its path" {
    const Set = sapo_automatic.AutomaticWith(Bytes, .{}, bytes_shapes);
    // Four elements of storage, then the length.
    try testing.expectEqual(5, replay_taken(Set.proof("last(u8)"), &.{ 5, 6, 7, 8, 2 }));
    try testing.expectEqual(1, replay_taken(Set.proof("Box.scaled(2)"), &.{3}));
    try testing.expectEqual(6, Bytes.Box.seen);
}
