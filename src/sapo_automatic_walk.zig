//! The walk of an automatic set (decisions 31, 33 and 62): each public function of a module, of each
//! enum that the module declares, and of each other type of it that states a rule, with its path
//! from the module.

const std = @import("std");
const sapo_automatic = @import("sapo_automatic.zig");
const sapo_type = @import("sapo_type.zig");
const sapo_automatic_generic = @import("sapo_automatic_generic.zig");
const sapo_private = @import("sapo_private.zig");
const AutomaticOptions = sapo_automatic.AutomaticOptions;
const Tables = sapo_automatic.Tables;

/// The deepest type that the walk enters: a type of the module has depth 1, and a type inside it
/// depth 2 (decision 33, ruling 2).
pub const types_depth_max = 4;

/// A public function of a set's module, and why it takes no proof, or null. A type whose functions
/// take no proof is one entry, with its reason (decision 62, question 4).
pub const Function = struct {
    /// The path of the function from the module, such as `add`, `Counter.add` or, for an instance
    /// of a generic function, `last(u8)`. For a type, the path of the type.
    path: []const u8,
    /// The path with `_` for each run of other characters than letters, digits and `_`, as the
    /// name of the proof holds it: `Counter_add` and `last_u8`.
    name: []const u8,
    refused: ?[]const u8,
};

/// `path` with `_` for each run of other characters than letters, digits and `_`, and with no
/// `_` at the end: `Counter.add` gives `Counter_add`, and `shl(u8, u8)` gives `shl_u8_u8`.
pub fn symbol(comptime path: []const u8) []const u8 {
    comptime {
        var text: []const u8 = "";
        var separated = false;
        for (path) |byte| {
            if (std.ascii.isAlphanumeric(byte) or byte == '_') {
                if (separated and text.len > 0) text = text ++ "_";
                text = text ++ .{byte};
                separated = false;
            } else separated = true;
        }
        return text;
    }
}

/// Each public function of `Module` that `options` does not exclude, once, and each of each enum
/// that the module declares, and of each other type that states a rule. A name that holds the function of an earlier
/// name, such as a deprecated alias, is left out, and so is each alias of an excluded name. A
/// generic function gives an instance for each choice of its types, from the parameters that
/// `tables.shapes` holds for it (decision 34). An instance that `tables.refusals` holds takes no
/// proof (decision 35).
pub fn functions(comptime Module: type, comptime options: AutomaticOptions, comptime tables: Tables) []const Function {
    return walk_module(.{ .module = Module, .options = options, .tables = tables, .made = true });
}

/// The functions of `functions`, with no instance made: each instance has a path and no reason.
/// `sapo refusals` compiles each instance on its own from this list, since Zig stops at an
/// instance that it refuses (decision 35).
pub fn listed(comptime Module: type, comptime options: AutomaticOptions, comptime tables: Tables) []const Function {
    return walk_module(.{ .module = Module, .options = options, .tables = tables, .made = false });
}

fn walk_module(comptime set: Walked) []const Function {
    comptime {
        // The walk of a module of a few dozen functions passes Zig's default quota.
        @setEvalBranchQuota(1_000_000);
        check_exclude(set.module, set.options);
        sapo_automatic_generic.check_options(set.module, set.options, set.tables.shapes);
        return walk(set.module, "", 0, true, set);
    }
}

/// What the walk of a set reads.
pub const Walked = struct {
    /// The module of the set, whose `@typeName` keys its entries of `tables.refusals`.
    module: type,
    options: AutomaticOptions,
    tables: Tables,
    /// Whether the walk makes each instance, to read why it takes no proof.
    made: bool,
};

/// The functions of `Container`, whose path from the module is `prefix`, at `depth`. `proved`
/// says whether the functions of `Container` take proofs: those of the module do, and those of a
/// type do when `takes_proofs` holds for it. When they take none, one entry names the type.
fn walk(comptime Container: type, comptime prefix: []const u8, comptime depth: usize, comptime proved: bool, comptime set: Walked) []const Function {
    var found: []const Function = &.{};
    var walked: []const []const u8 = &.{};
    var left_out: usize = 0;
    for (declarations(Container)) |decl| {
        // A name that `sapo open` adds to a copy takes no proof (decision 51).
        if (sapo_private.is_added(decl.name)) continue;
        // The type first: a module's `pub var` has no value at comptime.
        const Declared = @TypeOf(@field(Container, decl.name));
        if (Declared == type) {
            found = found ++ inner(Container, decl.name, prefix, depth, set);
            continue;
        }
        if (@typeInfo(Declared) != .@"fn" or is_rule_declaration(decl.name)) continue;
        if (is_alias(Container, walked, @field(Container, decl.name))) continue;
        walked = walked ++ .{decl.name};
        if (excluded(prefix ++ decl.name, set.options)) continue;
        if (proved) found = found ++ entries(Container, decl.name, prefix ++ decl.name, set) else left_out += 1;
    }
    return type_entry(prefix, left_out) ++ found;
}

/// The entry of the type whose functions have the paths that start with `prefix`, when `left_out`
/// of them take no proof, and none when each one does (decision 62, question 4).
fn type_entry(comptime prefix: []const u8, comptime left_out: usize) []const Function {
    if (left_out == 0) return &.{};
    const path = prefix[0 .. prefix.len - 1];
    return &.{.{ .path = path, .name = symbol(path), .refused = no_rule_reason(left_out) }};
}

/// The entry of the function `name` of `Container`, or one for each instance when it is generic.
fn entries(comptime Container: type, comptime name: []const u8, comptime path: []const u8, comptime set: Walked) []const Function {
    const refused = sapo_automatic.refusal(@TypeOf(@field(Container, name)));
    if (refused != null and std.mem.eql(u8, refused.?, sapo_automatic.generic_reason)) {
        return sapo_automatic_generic.instances(Container, name, path, set);
    }
    return &.{.{ .path = path, .name = symbol(path), .refused = refused }};
}

/// Why the `count` functions of a type with no rule take no proof (decision 33).
fn no_rule_reason(comptime count: usize) []const u8 {
    const functions_text = if (count == 1) "its function takes" else std.fmt.comptimePrint("its {d} functions take", .{count});
    return "the type declares no " ++ sapo_type.invariant_name ++ " and no " ++ sapo_type.any_name ++ ", so " ++ functions_text ++ " no proof";
}

/// Whether the functions of the type `T` take proofs. Those of an enum do, since each value that
/// `sapo.any` gives it is legal (decision 62, question 3). Those of a struct or a union do when the
/// type states a rule, since each field gets any value with none (decision 33, ruling 1).
fn takes_proofs(comptime T: type) bool {
    return @typeInfo(T) == .@"enum" or sapo_type.has_invariant(T) or sapo_type.has_any(T);
}

/// The functions of the type `name` of `Container`, when `Container` declares it, and the walk
/// may go one level deeper.
fn inner(comptime Container: type, comptime name: []const u8, comptime prefix: []const u8, comptime depth: usize, comptime set: Walked) []const Function {
    const Inner = @field(Container, name);
    if (depth == types_depth_max or !declares(Container, name, Inner)) return &.{};
    if (excluded(prefix ++ name, set.options)) return &.{};
    return walk(Inner, prefix ++ name ++ ".", depth + 1, takes_proofs(Inner), set);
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

pub fn excluded(comptime path: []const u8, comptime options: AutomaticOptions) bool {
    for (options.exclude) |other| {
        if (std.mem.eql(u8, other, path)) return true;
    }
    return false;
}

/// Refuses a name of `.exclude` that names no declaration of `Module`. An instance names the
/// declaration of its function before its types, as `last(u8)`.
fn check_exclude(comptime Module: type, comptime options: AutomaticOptions) void {
    for (options.exclude) |path| {
        if (!has_path(Module, base_path(path))) @compileError("sapo.automatic: .exclude names " ++ path ++ ", which the module does not declare");
    }
}

/// The path of the function of an instance: `last` for `last(u8)`, and `path` for any other path.
pub fn base_path(comptime path: []const u8) []const u8 {
    return path[0 .. std.mem.indexOfScalar(u8, path, '(') orelse path.len];
}

/// Whether each name of `path`, split at its dots, is a declaration of the one before it.
pub fn has_path(comptime Module: type, comptime path: []const u8) bool {
    const dot = std.mem.indexOfScalar(u8, path, '.') orelse return @hasDecl(Module, path);
    const head = path[0..dot];
    if (declarations(Module).len == 0 or !@hasDecl(Module, head)) return false;
    if (@TypeOf(@field(Module, head)) != type) return false;
    return has_path(@field(Module, head), path[dot + 1 ..]);
}

/// The type that holds the function at `path` from `Module`: `Module` for `add`, and
/// `Module.Counter` for `Counter.add`. `path` holds no types of an instance.
pub fn Holder(comptime Module: type, comptime path: []const u8) type {
    const dot = std.mem.indexOfScalar(u8, path, '.') orelse return Module;
    return Holder(@field(Module, path[0..dot]), path[dot + 1 ..]);
}

/// The last name of `path`, which `Holder(Module, path)` declares. `path` holds no types of an
/// instance.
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

        /// An enum with no rule, whose functions take proofs.
        pub const Side = enum {
            left,
            right,

            pub fn other(side: Side) Side {
                return if (side == .left) .right else .left;
            }
        };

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

test "functions walks each type that the module declares, and proves the enums and the types with a rule" {
    const found = comptime functions(Typed, .{}, .{});
    try expect_paths(&.{ "top", "Counter.add", "Counter.Step.grow", "Plain", "Plain.Side.other", "Plain.Inside.flip" }, found);
    try testing.expectEqualStrings("Counter_Step_grow", found[2].name);
    try testing.expectEqual(null, found[1].refused);
    try testing.expectEqualStrings("the type declares no sapo_invariant and no sapo_any, so its function takes no proof", found[3].refused.?);
    try testing.expectEqual(null, found[4].refused);
}

test "no_rule_reason counts the functions of the type" {
    try testing.expectEqualStrings("the type declares no sapo_invariant and no sapo_any, so its 9 functions take no proof", comptime no_rule_reason(9));
    // An excluded function is no function that the type leaves out.
    try expect_paths(&.{ "Plain.Side.other", "Plain.Inside.flip" }, comptime functions(Typed, .{ .exclude = &.{ "top", "Counter", "Plain.sum" } }, .{}));
}

test "functions excludes a function by its path, and a type with each function inside it" {
    try expect_paths(&.{ "top", "Counter.Step.grow", "Plain", "Plain.Side.other", "Plain.Inside.flip" }, comptime functions(Typed, .{ .exclude = &.{"Counter.add"} }, .{}));
    try expect_paths(&.{ "top", "Plain", "Plain.Side.other", "Plain.Inside.flip" }, comptime functions(Typed, .{ .exclude = &.{"Counter"} }, .{}));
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
    try expect_paths(&.{ "One.get", "One.Two.get", "One.Two.Three.get", "One.Two.Three.Four.get" }, comptime functions(Deep, .{}, .{}));
    // A set over the instance proves its functions, as a set over a type proves each of its own.
    try expect_paths(&.{"get"}, comptime functions(Generic(u8), .{}, .{}));
    try expect_paths(&.{ "sum", "Side.other", "Inside.flip" }, comptime functions(Typed.Plain, .{}, .{}));
}

/// A module that the build opened (decision 51): its own function, and the names that the copy
/// adds, as `sapo open` writes them.
const Opened = struct {
    pub fn doubled(value: u8) u8 {
        return value *% 2;
    }
    pub fn sapo_private_declaration(comptime sapo_private_path: []const u8, comptime sapo_private_start: usize) type {
        _ = sapo_private_path[sapo_private_start..];
        return struct {};
    }
    pub const sapo_private_files = struct {
        pub const opened = Opened;
    };
    pub fn sapo_private(comptime sapo_private_path: []const u8) type {
        return sapo_private_declaration(sapo_private_path, 0);
    }
};

test "functions passes over the names that the copy of an opened module adds" {
    try expect_paths(&.{"doubled"}, comptime functions(Opened, .{}, .{}));
}

test "symbol writes one _ for each run of other characters, and none at the end" {
    try testing.expectEqualStrings("Counter_Step_grow", comptime symbol("Counter.Step.grow"));
    try testing.expectEqualStrings("shl_u8_u8", comptime symbol("shl(u8, u8)"));
    try testing.expectEqualStrings("last_const_u8", comptime symbol("last([]const u8)"));
    try testing.expectEqualStrings("zeros_2", comptime symbol("zeros(2)"));
    try testing.expectEqualStrings("last", comptime base_path("last(u8)"));
    try testing.expectEqualStrings("Box.put", comptime base_path("Box.put"));
}

test "Holder and last_name find the function at a path" {
    try testing.expect(Holder(Typed, "top") == Typed);
    try testing.expect(Holder(Typed, "Counter.Step.grow") == Typed.Counter.Step);
    try testing.expectEqualStrings("grow", last_name("Counter.Step.grow"));
    try testing.expectEqualStrings("top", last_name("top"));
}

test "a set gives the proof of a method by its path" {
    const Set = sapo_automatic.AutomaticWith(Typed, .{}, .{});
    // grow takes one Step, whose size keeps the rule.
    try testing.expectEqual(1, replay_taken(Set.proof("Counter.Step.grow"), &.{3}));
}
