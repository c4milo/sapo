//! The walk of an automatic set (decisions 31 and 33): each public function of a module, and of
//! each type that the module declares and that states a rule, with its path from the module.

const std = @import("std");
const sapo_automatic = @import("sapo_automatic.zig");
const sapo_type = @import("sapo_type.zig");
const AutomaticOptions = sapo_automatic.AutomaticOptions;

/// The deepest type that the walk enters: a type of the module has depth 1, and a type inside it
/// depth 2 (decision 33, ruling 2).
pub const types_depth_max = 4;

/// A public function of a set's module, and why it takes no proof, or null.
pub const Function = struct {
    /// The path of the function from the module, such as `add` or `Counter.add`.
    path: []const u8,
    /// The path with `_` for each `.`, as the name of the proof holds it: `Counter_add`.
    name: []const u8,
    refused: ?[]const u8,
};

/// `path` with `_` for each `.`.
fn symbol(comptime path: []const u8) []const u8 {
    comptime {
        var text: [path.len]u8 = path[0..path.len].*;
        std.mem.replaceScalar(u8, &text, '.', '_');
        const copy = text;
        return &copy;
    }
}

/// Each public function of `Module` that `options` does not exclude, once, and each of each type
/// that the module declares and that states a rule. A name that holds the function of an earlier
/// name, such as a deprecated alias, is left out, and so is each alias of an excluded name.
pub fn functions(comptime Module: type, comptime options: AutomaticOptions) []const Function {
    comptime {
        // The walk of a module of a few dozen functions passes Zig's default quota.
        @setEvalBranchQuota(1_000_000);
        check_exclude(Module, options);
        return walk(Module, "", 0, true, options);
    }
}

/// The functions of `Container`, whose path from the module is `prefix`, at `depth`. `proved`
/// says whether the functions of `Container` take proofs: those of the module do, and those of a
/// type do when it states a rule (decision 33, ruling 1).
fn walk(comptime Container: type, comptime prefix: []const u8, comptime depth: usize, comptime proved: bool, comptime options: AutomaticOptions) []const Function {
    var found: []const Function = &.{};
    var walked: []const []const u8 = &.{};
    for (declarations(Container)) |decl| {
        // The type first: a module's `pub var` has no value at comptime.
        const Declared = @TypeOf(@field(Container, decl.name));
        if (Declared == type) {
            found = found ++ inner(Container, decl.name, prefix, depth, options);
            continue;
        }
        if (!proved or @typeInfo(Declared) != .@"fn" or is_rule_declaration(decl.name)) continue;
        const value = @field(Container, decl.name);
        if (is_alias(Container, walked, value)) continue;
        walked = walked ++ .{decl.name};
        if (excluded(prefix ++ decl.name, options)) continue;
        const path = prefix ++ decl.name;
        found = found ++ .{Function{ .path = path, .name = symbol(path), .refused = sapo_automatic.refusal(@TypeOf(value)) }};
    }
    return found;
}

/// The functions of the type `name` of `Container`, when `Container` declares it, and the walk
/// may go one level deeper.
fn inner(comptime Container: type, comptime name: []const u8, comptime prefix: []const u8, comptime depth: usize, comptime options: AutomaticOptions) []const Function {
    const Inner = @field(Container, name);
    if (depth == types_depth_max or !declares(Container, name, Inner)) return &.{};
    if (excluded(prefix ++ name, options)) return &.{};
    const proved = sapo_type.has_invariant(Inner) or sapo_type.has_any(Inner);
    return walk(Inner, prefix ++ name ++ ".", depth + 1, proved, options);
}

/// The declarations of a struct, an enum or a union, and none of any other type.
fn declarations(comptime T: type) []const std.builtin.Type.Declaration {
    return switch (@typeInfo(T)) {
        inline .@"struct", .@"enum", .@"union" => |info| info.decls,
        else => &.{},
    };
}

/// Whether `Container` declares `Inner` as `name`, and not as an alias of another type, such as
/// `pub const Self = @This();` or a type of another module (decision 33).
fn declares(comptime Container: type, comptime name: []const u8, comptime Inner: type) bool {
    return switch (@typeInfo(Inner)) {
        .@"struct", .@"enum", .@"union" => std.mem.eql(u8, @typeName(Inner), @typeName(Container) ++ "." ++ name),
        else => false,
    };
}

/// Whether `name` is a declaration of decision 32, which takes no proof: `sapo.any` calls it in
/// each proof of its type (decision 33, ruling 4).
fn is_rule_declaration(comptime name: []const u8) bool {
    return std.mem.eql(u8, name, sapo_type.any_name) or std.mem.eql(u8, name, sapo_type.invariant_name);
}

fn is_alias(comptime Container: type, comptime earlier: []const []const u8, comptime value: anytype) bool {
    for (earlier) |name| {
        const other = @field(Container, name);
        if (@TypeOf(other) == @TypeOf(value) and &other == &value) return true;
    }
    return false;
}

fn excluded(comptime path: []const u8, comptime options: AutomaticOptions) bool {
    for (options.exclude) |other| {
        if (std.mem.eql(u8, other, path)) return true;
    }
    return false;
}

/// Refuses a name of `.exclude` that names no declaration of `Module`.
fn check_exclude(comptime Module: type, comptime options: AutomaticOptions) void {
    for (options.exclude) |path| {
        if (!has_path(Module, path)) @compileError("sapo.automatic: .exclude names " ++ path ++ ", which the module does not declare");
    }
}

/// Whether each name of `path`, split at its dots, is a declaration of the one before it.
fn has_path(comptime Module: type, comptime path: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, path, '.') orelse return @hasDecl(Module, path);
    const head = path[0..dot];
    if (declarations(Module).len == 0 or !@hasDecl(Module, head)) return false;
    if (@TypeOf(@field(Module, head)) != type) return false;
    return has_path(@field(Module, head), path[dot + 1 ..]);
}

/// The type that holds the function at `path` from `Module`: `Module` for `add`, and
/// `Module.Counter` for `Counter.add`.
pub fn Holder(comptime Module: type, comptime path: []const u8) type {
    const dot = std.mem.indexOfScalar(u8, path, '.') orelse return Module;
    return Holder(@field(Module, path[0..dot]), path[dot + 1 ..]);
}

/// The last name of `path`, which `Holder(Module, path)` declares.
pub fn last_name(comptime path: []const u8) []const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, path, '.') orelse return path;
    return path[dot + 1 ..];
}

const testing = std.testing;
const replay_taken = @import("sapo_replay.zig").replay_taken;

/// A module of the tests: types with a rule and with none, at several depths, and aliases.
const Typed = struct {
    pub fn top(a: u8) u8 {
        return a;
    }

    pub const Counter = struct {
        count: u8,
        limit: u8,
        pub const Self = @This();

        pub fn sapo_invariant(counter: Counter) bool {
            return counter.count <= counter.limit;
        }

        pub fn add(counter: *Counter, amount: u8) void {
            counter.count +|= amount;
        }

        pub const Step = struct {
            size: u8,

            pub fn sapo_invariant(step: Step) bool {
                return step.size > 0;
            }

            pub fn grow(step: *Step) void {
                step.size +|= 1;
            }
        };
    };

    /// No rule, so its functions take no proof, but the walk enters its types.
    pub const Plain = struct {
        x: u8,

        pub fn sum(plain: Plain) u8 {
            return plain.x;
        }

        pub const Inside = enum(u8) {
            low,
            high,

            pub fn sapo_any() Inside {
                return .low;
            }

            pub fn flip(inside: Inside) Inside {
                return if (inside == .low) .high else .low;
            }
        };
    };

    /// A type of another module, and a second name of a type of this one.
    pub const Allocator = std.mem.Allocator;
    pub const Again = Counter;
};

fn expect_paths(comptime expected: []const []const u8, comptime found: []const Function) !void {
    try testing.expectEqual(expected.len, found.len);
    inline for (0..@min(expected.len, found.len)) |index| {
        try testing.expectEqualStrings(expected[index], found[index].path);
    }
}

test "functions walks each type that the module declares, and proves the types with a rule" {
    const found = comptime functions(Typed, .{});
    try expect_paths(&.{ "top", "Counter.add", "Counter.Step.grow", "Plain.Inside.flip" }, found);
    try testing.expectEqualStrings("Counter_Step_grow", found[2].name);
    try testing.expectEqual(null, found[1].refused);
}

test "functions excludes a function by its path, and a type with each function inside it" {
    try expect_paths(&.{ "top", "Counter.Step.grow", "Plain.Inside.flip" }, comptime functions(Typed, .{ .exclude = &.{"Counter.add"} }));
    try expect_paths(&.{ "top", "Plain.Inside.flip" }, comptime functions(Typed, .{ .exclude = &.{"Counter"} }));
    try testing.expect(comptime has_path(Typed, "Plain.Inside.flip"));
    try testing.expect(comptime !has_path(Typed, "Plain.Inside.flop"));
    try testing.expect(comptime !has_path(Typed, "top.x"));
}

/// Types inside types, one deeper than the walk enters, each with a rule and a function. The walk
/// enters no instance of a generic type, so each level is written out.
const Deep = struct {
    pub const One = struct {
        flag: bool,
        pub fn sapo_invariant(_: One) bool {
            return true;
        }
        pub fn get(_: One) void {}

        pub const Two = struct {
            flag: bool,
            pub fn sapo_invariant(_: Two) bool {
                return true;
            }
            pub fn get(_: Two) void {}

            pub const Three = struct {
                flag: bool,
                pub fn sapo_invariant(_: Three) bool {
                    return true;
                }
                pub fn get(_: Three) void {}

                pub const Four = struct {
                    flag: bool,
                    pub fn sapo_invariant(_: Four) bool {
                        return true;
                    }
                    pub fn get(_: Four) void {}

                    pub const Five = struct {
                        flag: bool,
                        pub fn sapo_invariant(_: Five) bool {
                            return true;
                        }
                        pub fn get(_: Five) void {}
                    };
                };
            };
        };
    };
    /// An instance of a generic type is no type that the module declares.
    pub const Instance = Generic(u8);
};

fn Generic(comptime T: type) type {
    return struct {
        value: T,
        pub fn sapo_invariant(_: @This()) bool {
            return true;
        }
        pub fn get(_: @This()) void {}
    };
}

test "functions enters types to a depth of types_depth_max, and no instance of a generic type" {
    comptime std.debug.assert(types_depth_max == 4);
    try expect_paths(&.{ "One.get", "One.Two.get", "One.Two.Three.get", "One.Two.Three.Four.get" }, comptime functions(Deep, .{}));
    // A set over the instance proves its functions, as a set over a type proves each of its own.
    try expect_paths(&.{"get"}, comptime functions(Generic(u8), .{}));
    try expect_paths(&.{ "sum", "Inside.flip" }, comptime functions(Typed.Plain, .{}));
}

test "Holder and last_name find the function at a path" {
    try testing.expect(Holder(Typed, "top") == Typed);
    try testing.expect(Holder(Typed, "Counter.Step.grow") == Typed.Counter.Step);
    try testing.expectEqualStrings("grow", last_name("Counter.Step.grow"));
    try testing.expectEqualStrings("top", last_name("top"));
}

test "a set gives the proof of a method by its path" {
    const Set = sapo_automatic.Automatic(Typed, .{});
    // grow takes one Step, whose size keeps the rule.
    try testing.expectEqual(1, replay_taken(Set.proof("Counter.Step.grow"), &.{3}));
}
