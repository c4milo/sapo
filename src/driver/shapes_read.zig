//! The parameters of the generic functions of a container, read from its source (decision 34).
//! It is a piece of `shapes.zig`.

const std = @import("std");
const Ast = std.zig.Ast;
const Allocator = std.mem.Allocator;

/// The deepest type below a set's module whose functions the step reads: a type of the module has
/// depth 1. It is the depth of the walk of `sapo.automatic` (decision 33).
pub const types_depth_max = 4;

/// How a parameter of a generic function takes its argument.
pub const Kind = enum {
    /// `comptime T: type`: the parameter takes each type of the set's `.types`.
    comptime_type,
    /// A `comptime` parameter of another type: an integer takes the value 2.
    comptime_value,
    /// `anytype`: the parameter takes each type of the set's `.types`.
    any,
    /// A type that names no `comptime` parameter: sapo reads it from `@typeInfo`.
    runtime,
    /// `T`, where `T` is the parameter `of`.
    value,
    /// `[]const T`.
    const_slice,
    /// `[]T`.
    slice,
    /// `*const T`.
    const_pointer,
    /// `*T`.
    pointer,
    /// `?T`.
    optional,
    /// A type of another shape that names a `comptime` parameter.
    other,
};

/// A parameter: its kind, and for a shape the index of the `comptime` parameter that it names.
pub const Param = struct {
    kind: Kind,
    of: usize = 0,
};

/// A generic function of a type, with its parameters.
pub const Function = struct {
    /// The `@typeName` of the type that declares the function.
    holder: []const u8,
    name: []const u8,
    params: []const Param,
};

/// Each shape of a parameter that names a `comptime` type, as the tags of its tokens. The last
/// token names the type.
const shapes = [_]struct { Kind, []const std.zig.Token.Tag }{
    .{ .value, &.{.identifier} },
    .{ .const_slice, &.{ .l_bracket, .r_bracket, .keyword_const, .identifier } },
    .{ .slice, &.{ .l_bracket, .r_bracket, .identifier } },
    .{ .const_pointer, &.{ .asterisk, .keyword_const, .identifier } },
    .{ .pointer, &.{ .asterisk, .identifier } },
    .{ .optional, &.{ .question_mark, .identifier } },
};

/// A container whose functions the step reads: its members and its `@typeName`.
pub const Container = struct {
    members: []const Ast.Node.Index,
    holder: []const u8,
};

/// Appends to `found` the container whose members are `members` and whose `@typeName` is
/// `holder`, then each public type inside it, to `types_depth_max`. `depth` is the depth of the
/// container.
pub fn containers(
    arena: Allocator,
    tree: *const Ast,
    members: []const Ast.Node.Index,
    holder: []const u8,
    depth: usize,
    found: *std.ArrayList(Container),
) Allocator.Error!void {
    try found.append(arena, .{ .members = members, .holder = holder });
    if (depth == types_depth_max) return;
    for (members) |member| {
        const name, const inner = public_container(arena, tree, member) orelse continue;
        const inner_holder = try std.fmt.allocPrint(arena, "{s}.{s}", .{ holder, name });
        try containers(arena, tree, inner, inner_holder, depth + 1, found);
    }
}

/// Appends to `found` each public generic function that `container` declares with `fn`.
pub fn read_functions(arena: Allocator, tree: *const Ast, container: Container, found: *std.ArrayList(Function)) Allocator.Error!void {
    for (container.members) |member| {
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, member) orelse continue;
        try read_function(arena, tree, proto, container.holder, found);
    }
}

/// The name and the members of `pub const <name> = struct {...}`, or of an enum or a union, or
/// null for another declaration.
pub fn public_container(arena: Allocator, tree: *const Ast, node: Ast.Node.Index) ?struct { []const u8, []const Ast.Node.Index } {
    const declaration = tree.fullVarDecl(node) orelse return null;
    if (declaration.visib_token == null) return null;
    const members = container_members(arena, tree, declaration.ast.init_node.unwrap() orelse return null) orelse return null;
    return .{ tree.tokenSlice(declaration.ast.mut_token + 1), members };
}

/// The members of the container declaration `node`, copied out of the parser's buffer, or null
/// when `node` declares no container.
pub fn container_members(arena: Allocator, tree: *const Ast, node: Ast.Node.Index) ?[]const Ast.Node.Index {
    var buffer: [2]Ast.Node.Index = undefined;
    const container = tree.fullContainerDecl(&buffer, node) orelse return null;
    return arena.dupe(Ast.Node.Index, container.ast.members) catch null;
}

/// Appends the parameters of `proto` when it is a public function with a `comptime` or an
/// `anytype` parameter.
fn read_function(arena: Allocator, tree: *const Ast, proto: Ast.full.FnProto, holder: []const u8, found: *std.ArrayList(Function)) Allocator.Error!void {
    if (proto.visib_token == null) return;
    const name_token = proto.name_token orelse return;
    try read_named(arena, tree, proto, holder, tree.tokenSlice(name_token), found);
}

/// Appends the parameters of `proto` under the name `name` when it has a `comptime` or an
/// `anytype` parameter. A public declaration that names the function gives the name, so the
/// function itself need not be `pub` (decision 41).
pub fn read_named(arena: Allocator, tree: *const Ast, proto: Ast.full.FnProto, holder: []const u8, name: []const u8, found: *std.ArrayList(Function)) Allocator.Error!void {
    var names: std.ArrayList([]const u8) = .empty;
    var params: std.ArrayList(Param) = .empty;
    var generic = false;
    var iterator = proto.iterate(tree);
    while (iterator.next()) |param| {
        const is_comptime = if (param.comptime_noalias) |token| tree.tokenTag(token) == .keyword_comptime else false;
        const read = classify(tree, param, is_comptime, names.items, params.items);
        generic = generic or is_comptime or read.kind == .any;
        try params.append(arena, read);
        // A type can name an `anytype` parameter too, as `@TypeOf(a)` does.
        try names.append(arena, if (is_comptime or read.kind == .any) name_of(tree, param) else "");
    }
    if (!generic) return;
    try found.append(arena, .{ .holder = holder, .name = name, .params = params.items });
}

fn name_of(tree: *const Ast, param: Ast.full.FnProto.Param) []const u8 {
    const token = param.name_token orelse return "";
    return tree.tokenSlice(token);
}

/// The kind of `param`. `names` holds the name of each earlier parameter that is `comptime` or
/// `anytype`, and "" for each other one. `earlier` holds the kind of each earlier parameter.
fn classify(tree: *const Ast, param: Ast.full.FnProto.Param, is_comptime: bool, names: []const []const u8, earlier: []const Param) Param {
    const type_expr = param.type_expr orelse return .{ .kind = if (is_comptime) .comptime_value else .any };
    const first = tree.firstToken(type_expr);
    const last = tree.lastToken(type_expr);
    if (is_comptime) {
        const is_type = first == last and std.mem.eql(u8, tree.tokenSlice(first), "type");
        return .{ .kind = if (is_type) .comptime_type else .comptime_value };
    }
    if (shape_of(tree, first, last, names, earlier)) |shape| return shape;
    for (first..last + 1) |token| {
        if (tree.tokenTag(@intCast(token)) == .identifier and index_of(names, tree.tokenSlice(@intCast(token))) != null) return .{ .kind = .other };
    }
    return .{ .kind = .runtime };
}

/// The shape of the type from token `first` to token `last`, when it is one of `shapes` and its
/// last token names an earlier `comptime` type parameter.
fn shape_of(tree: *const Ast, first: Ast.TokenIndex, last: Ast.TokenIndex, names: []const []const u8, earlier: []const Param) ?Param {
    const of = index_of(names, tree.tokenSlice(last)) orelse return null;
    if (earlier[of].kind != .comptime_type) return null;
    for (shapes) |shape| {
        const kind, const tags = shape;
        if (tags.len != last - first + 1) continue;
        if (tags_match(tree, first, tags)) return .{ .kind = kind, .of = of };
    }
    return null;
}

fn tags_match(tree: *const Ast, first: Ast.TokenIndex, tags: []const std.zig.Token.Tag) bool {
    for (tags, 0..) |tag, offset| {
        if (tree.tokenTag(first + @as(Ast.TokenIndex, @intCast(offset))) != tag) return false;
    }
    return true;
}

fn index_of(names: []const []const u8, name: []const u8) ?usize {
    for (names, 0..) |other, index| {
        if (other.len > 0 and std.mem.eql(u8, other, name)) return index;
    }
    return null;
}

const testing = std.testing;

/// The functions that `read_functions` finds in each container of `source`, whose `@typeName` is
/// `holder`.
fn read_source(arena: Allocator, source: [:0]const u8, holder: []const u8) ![]const Function {
    const tree = try arena.create(Ast);
    tree.* = try Ast.parse(arena, source, .zig);
    var found_containers: std.ArrayList(Container) = .empty;
    try containers(arena, tree, tree.rootDecls(), holder, 0, &found_containers);
    var found: std.ArrayList(Function) = .empty;
    for (found_containers.items) |container| try read_functions(arena, tree, container, &found);
    return found.items;
}

fn expect_params(expected: []const Param, function: Function) !void {
    try testing.expectEqual(expected.len, function.params.len);
    for (expected, function.params) |want, got| {
        try testing.expectEqual(want.kind, got.kind);
        try testing.expectEqual(want.of, got.of);
    }
}

test "read_functions reads each shape of a dependent parameter, and skips a function that is not generic" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const found = try read_source(arena_state.allocator(),
        \\pub fn plain(a: u8) u8 { return a; }
        \\fn hidden(comptime T: type) void { _ = T; }
        \\pub fn shapes(comptime T: type, a: T, b: []const T, c: []T, d: *const T, e: *T, f: ?T, g: []const u8) void {}
        \\pub fn others(comptime n: usize, comptime T: type, a: [n]u8, b: []const []const T, any: anytype, c: [:0]const T) void {}
    , "bytes");
    try testing.expectEqual(2, found.len);
    try testing.expectEqualStrings("bytes", found[0].holder);
    try testing.expectEqualStrings("shapes", found[0].name);
    try expect_params(&.{
        .{ .kind = .comptime_type }, .{ .kind = .value },         .{ .kind = .const_slice },
        .{ .kind = .slice },         .{ .kind = .const_pointer }, .{ .kind = .pointer },
        .{ .kind = .optional },      .{ .kind = .runtime },
    }, found[0]);
    try expect_params(&.{
        .{ .kind = .comptime_value }, .{ .kind = .comptime_type }, .{ .kind = .other },
        .{ .kind = .other },          .{ .kind = .any },           .{ .kind = .other },
    }, found[1]);
}

test "read_functions names the type of a parameter that a later comptime type parameter shapes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const found = try read_source(arena_state.allocator(),
        \\pub fn two(comptime A: type, comptime B: type, a: B, b: []const A) void {}
        \\pub fn value_shape(comptime n: usize, a: n) void {}
        \\pub fn same(a: anytype, b: @TypeOf(a)) void {}
    , "m");
    try expect_params(&.{ .{ .kind = .comptime_type }, .{ .kind = .comptime_type }, .{ .kind = .value, .of = 1 }, .{ .kind = .const_slice, .of = 0 } }, found[0]);
    // A parameter that names a comptime value takes no shape.
    try expect_params(&.{ .{ .kind = .comptime_value }, .{ .kind = .other } }, found[1]);
    // A type that names an anytype parameter takes no shape either.
    try expect_params(&.{ .{ .kind = .any }, .{ .kind = .other } }, found[2]);
}

test "containers gives each public type, to the depth of the walk" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const found = try read_source(arena_state.allocator(),
        \\pub const A = struct {
        \\    pub fn one(x: anytype) void {}
        \\    const Hidden = struct { pub fn no(x: anytype) void {} };
        \\    pub const B = enum { b, pub const C = union { c: u8, pub const D = struct {
        \\        pub fn four(x: anytype) void {}
        \\        pub const E = struct { pub fn five(x: anytype) void {} };
        \\    }; }; };
        \\};
    , "m");
    try testing.expectEqual(2, found.len);
    try testing.expectEqualStrings("m.A", found[0].holder);
    try testing.expectEqualStrings("one", found[0].name);
    try testing.expectEqualStrings("m.A.B.C.D", found[1].holder);
    try testing.expectEqualStrings("four", found[1].name);
}
