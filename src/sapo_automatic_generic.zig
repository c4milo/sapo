//! The instances of the generic functions of an automatic set (decision 34): the path of each
//! one, the call that its proof makes, and the checks of `.exclude` and `.types_of`.

const std = @import("std");
const builtin = @import("builtin");
const sapo_automatic = @import("sapo_automatic.zig");
const sapo_automatic_walk = @import("sapo_automatic_walk.zig");
const sapo_automatic_instance = @import("sapo_automatic_instance.zig");
const AutomaticOptions = sapo_automatic.AutomaticOptions;
const Function = sapo_automatic_walk.Function;
const Walked = sapo_automatic_walk.Walked;
const Plan = sapo_automatic_instance.Plan;

/// The text before Zig's first error in the reason of an instance that Zig refuses (decision 35).
pub const zig_refuses_prefix = "Zig refuses it: ";

/// The instances of the generic function `name` of `Container`, whose path is `path`, that the
/// options of `set` do not exclude, each with the reason it takes no proof, or null. A function
/// that takes no instance gives one entry, with the reason.
pub fn instances(comptime Container: type, comptime name: []const u8, comptime path: []const u8, comptime set: Walked) []const Function {
    const plans = switch (sapo_automatic_instance.plans(Container, name, types_for(set.options, path), set.tables.shapes)) {
        .plans => |plans| plans,
        .refused => |reason| return &.{.{ .path = path, .name = sapo_automatic_walk.symbol(path), .refused = reason }},
    };
    var found: []const Function = &.{};
    for (plans) |plan| {
        const instance_path = path ++ plan.suffix;
        // An excluded instance is not made: a type that its function refuses stops the build.
        if (sapo_automatic_walk.excluded(instance_path, set.options)) continue;
        found = found ++ .{Function{ .path = instance_path, .name = sapo_automatic_walk.symbol(instance_path), .refused = refusal(@field(Container, name), plan, instance_path, set) }};
    }
    return found;
}

/// Why the instance of `plan` at `instance_path` takes no proof, or null. Zig stops the build at an
/// instance that it refuses, so the walk makes none that `set.tables.refusals` holds. A walk that
/// makes no instance gives null.
fn refusal(comptime function: anytype, comptime plan: Plan, comptime instance_path: []const u8, comptime set: Walked) ?[]const u8 {
    if (!set.made) return null;
    if (zig_refusal(set.tables.refusals, set.module, instance_path)) |first_error| return zig_refuses_prefix ++ first_error;
    return sapo_automatic.refusal(sapo_automatic_instance.Instance(function, plan.arguments).F);
}

/// The first error of Zig on the instance at `instance_path` of `Module`, for the architecture of
/// the build, as `sapo refusals` writes it into `refusals`, or null.
pub fn zig_refusal(comptime refusals: type, comptime Module: type, comptime instance_path: []const u8) ?[]const u8 {
    const architecture = @tagName(builtin.cpu.arch);
    if (!@hasDecl(refusals, architecture)) return null;
    const Modules = @field(refusals, architecture);
    if (!@hasDecl(Modules, @typeName(Module))) return null;
    const Paths = @field(Modules, @typeName(Module));
    if (!@hasDecl(Paths, instance_path)) return null;
    return @field(Paths, instance_path);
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
    const found = comptime functions(Bytes, .{ .types = &.{ u8, u16 } }, .{ .shapes = bytes_shapes });
    try expect_paths(&.{ "last(u8)", "last(u16)", "even(u8)", "even(u16)", "plain", "Box.scaled(2)" }, found);
    try testing.expectEqualStrings("Box_scaled_2", found[5].name);
    try expect_paths(&.{ "last(u8)", "even(u32)", "plain", "Box.scaled(2)" }, comptime functions(Bytes, .{ .types_of = &.{.{ "even", &.{u32} }} }, .{ .shapes = bytes_shapes }));
}

test "the walk leaves out an excluded instance before it makes it, and each of an excluded function" {
    // even(bool) does not compile, and the build stops if the walk makes it.
    const found = comptime functions(Bytes, .{ .types = &.{bool}, .exclude = &.{ "even(bool)", "Box.scaled" } }, .{ .shapes = bytes_shapes });
    try expect_paths(&.{ "last(bool)", "plain" }, found);
    try expect_paths(&.{ "even(u8)", "plain", "Box.scaled(2)" }, comptime functions(Bytes, .{ .exclude = &.{"last"} }, .{ .shapes = bytes_shapes }));
    const some = comptime functions(Bytes, .{ .types = &.{ u8, u16 }, .exclude = &.{"last(u16)"} }, .{ .shapes = bytes_shapes });
    try expect_paths(&.{ "last(u8)", "even(u8)", "even(u16)", "plain", "Box.scaled(2)" }, some);
}

/// The table that `sapo refusals` writes when Zig refuses `even(bool)` and `last(u8)` on the two
/// architectures that Sapo builds for, which run the tests, and `even(u8)` on another one.
const bytes_refusals = struct {
    const modules = struct {
        pub const @"sapo_automatic_generic.Bytes" = struct {
            pub const @"even(bool)" = "src/sapo_automatic_generic.zig:117:16: error: invalid operands";
            pub const @"last(u8)" = "the first error";
        };
    };
    pub const x86_64 = modules;
    pub const aarch64 = modules;
    pub const riscv64 = struct {
        pub const @"sapo_automatic_generic.Bytes" = struct {
            pub const @"even(u8)" = "not this architecture";
        };
    };
};

test "the walk gives Zig's error for each instance that the refusals hold for its architecture" {
    const found = comptime functions(Bytes, .{ .exclude = &.{"Box.scaled"} }, .{ .shapes = bytes_shapes, .refusals = bytes_refusals });
    try testing.expectEqual(3, found.len);
    try testing.expectEqualStrings("last(u8)", found[0].path);
    try testing.expectEqualStrings(zig_refuses_prefix ++ "the first error", found[0].refused.?);
    try testing.expectEqualStrings("even(u8)", found[1].path);
    try testing.expectEqual(null, found[1].refused);
}

test "the walk does not make an instance that the refusals hold" {
    // even(bool) does not compile, and the build stops if the walk makes it.
    const found = comptime functions(Bytes, .{ .types = &.{bool}, .exclude = &.{"Box.scaled"} }, .{ .shapes = bytes_shapes, .refusals = bytes_refusals });
    try testing.expectEqualStrings("even(bool)", found[1].path);
    try testing.expectEqualStrings(zig_refuses_prefix ++ "src/sapo_automatic_generic.zig:117:16: error: invalid operands", found[1].refused.?);
}

test "the list of a walk makes no instance, not even one that does not compile" {
    const found = comptime sapo_automatic_walk.listed(Bytes, .{ .types = &.{bool} }, .{ .shapes = bytes_shapes });
    try expect_paths(&.{ "last(bool)", "even(bool)", "plain", "Box.scaled(2)" }, found);
}

/// A module of the tests whose instance takes an argument that Sapo does not make.
const Callbacks = struct {
    pub fn called(comptime T: type, callback: *const fn () void) T {
        callback();
        return 0;
    }
};

const callbacks_shapes = struct {
    pub const @"sapo_automatic_generic.Callbacks" = struct {
        pub const called = .{.{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .runtime, .of = 0 } }};
    };
};

test "the list of a walk gives an instance no reason, and the walk gives the reason of Sapo" {
    const listed = comptime sapo_automatic_walk.listed(Callbacks, .{}, .{ .shapes = callbacks_shapes });
    try testing.expectEqualStrings("called(u8)", listed[0].path);
    try testing.expectEqual(null, listed[0].refused);
    const found = comptime functions(Callbacks, .{}, .{ .shapes = callbacks_shapes });
    try testing.expectEqualStrings("Sapo makes no argument of type *const fn () void", found[0].refused.?);
}

test "a set gives the proof of an instance by its path" {
    const Set = sapo_automatic.AutomaticWith(Bytes, .{}, .{ .shapes = bytes_shapes });
    // Four elements of storage, then the length.
    try testing.expectEqual(5, replay_taken(Set.proof("last(u8)"), &.{ 5, 6, 7, 8, 2 }));
    try testing.expectEqual(1, replay_taken(Set.proof("Box.scaled(2)"), &.{3}));
    try testing.expectEqual(6, Bytes.Box.seen);
}
