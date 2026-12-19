//! The module of each automatic set of a proof file, found from its source (decision 34): the
//! file and the container that `sapo.automatic(<module>, ...)` names. It is a piece of
//! `shapes.zig`.

const std = @import("std");
const Io = std.Io;
const Ast = std.zig.Ast;
const Allocator = std.mem.Allocator;
const shapes_read = @import("shapes_read.zig");

/// The most declarations that the step follows from one name to its module, such as
/// `std.mem` through `std`, `@import("std")` and `pub const mem = @import("mem.zig")`.
pub const follow_depth_max = 32;
/// The longest Zig file that the step reads.
pub const source_len_max = 64 * 1024 * 1024;

/// A module that a set names: the file that declares it, the root file of that file's Zig
/// module, the members of the container, and its `@typeName`.
pub const Target = struct {
    path: []const u8,
    root: []const u8,
    members: []const Ast.Node.Index,
    holder: []const u8,
};

/// The parsed source of each file that the step reads.
pub const Sources = struct {
    arena: Allocator,
    io: Io,
    /// Zig's lib directory, which holds `std/std.zig`.
    zig_lib: []const u8,
    /// The root file of each module that a proof file imports by name.
    imports: std.StringHashMapUnmanaged([]const u8) = .empty,
    trees: std.StringHashMapUnmanaged(?*const Ast) = .empty,

    /// The parsed source of the file at `path`, or null when it cannot be read or parsed.
    pub fn tree(sources: *Sources, path: []const u8) Allocator.Error!?*const Ast {
        if (sources.trees.get(path)) |held| return held;
        const parsed = try sources.parse(path);
        try sources.trees.put(sources.arena, path, parsed);
        return parsed;
    }

    fn parse(sources: *Sources, path: []const u8) Allocator.Error!?*const Ast {
        const source = Io.Dir.cwd().readFileAllocOptions(sources.io, path, sources.arena, .limited(source_len_max), .of(u8), 0) catch return null;
        const parsed = try sources.arena.create(Ast);
        parsed.* = try Ast.parse(sources.arena, source, .zig);
        if (parsed.errors.len > 0) return null;
        return parsed;
    }

    /// Holds `source` as the file at `path`, for a test.
    pub fn hold(sources: *Sources, path: []const u8, source: [:0]const u8) !void {
        const parsed = try sources.arena.create(Ast);
        parsed.* = try Ast.parse(sources.arena, source, .zig);
        try sources.trees.put(sources.arena, path, parsed);
    }
};

/// Appends to `found` the module of each call `<x>.automatic(<module>, ...)` of the proof file at
/// `path`, which is the root file of its Zig module. A module that the step cannot find is left
/// out.
pub fn targets(sources: *Sources, path: []const u8, found: *std.ArrayList(Target)) Allocator.Error!void {
    const tree = try sources.tree(path) orelse return;
    const file: File = .{ .path = path, .root = path };
    for (0..tree.nodes.len) |index| {
        var buffer: [1]Ast.Node.Index = undefined;
        const call = tree.fullCall(&buffer, @enumFromInt(index)) orelse continue;
        if (!is_automatic(tree, call)) continue;
        const target = try follow(sources, file, tree, call.ast.params[0], 0) orelse continue;
        try found.append(sources.arena, target);
    }
}

/// A file and the root file of its Zig module.
const File = struct {
    path: []const u8,
    root: []const u8,
};

pub fn is_automatic(tree: *const Ast, call: Ast.full.Call) bool {
    if (call.ast.params.len == 0 or tree.nodeTag(call.ast.fn_expr) != .field_access) return false;
    const name_token = tree.nodeData(call.ast.fn_expr).node_and_token[1];
    return std.mem.eql(u8, tree.tokenSlice(name_token), "automatic");
}

/// The module that the expression `node` of `file` names, or null.
fn follow(sources: *Sources, file: File, tree: *const Ast, node: Ast.Node.Index, depth: usize) Allocator.Error!?Target {
    if (depth == follow_depth_max) return null;
    switch (tree.nodeTag(node)) {
        .identifier => {
            const init = declared(tree, tree.tokenSlice(tree.nodeMainToken(node))) orelse return null;
            return follow(sources, file, tree, init, depth + 1);
        },
        .field_access => return follow_field(sources, file, tree, node, depth),
        .builtin_call_two, .builtin_call_two_comma => return import_of(sources, file, tree, node),
        else => return null,
    }
}

/// The module that `<lhs>.<name>` names: the container `name` of the module of `lhs`, or the
/// module that its declaration names.
fn follow_field(sources: *Sources, file: File, tree: *const Ast, node: Ast.Node.Index, depth: usize) Allocator.Error!?Target {
    const lhs, const name_token = tree.nodeData(node).node_and_token;
    const outer = try follow(sources, file, tree, lhs, depth + 1) orelse return null;
    const outer_tree = try sources.tree(outer.path) orelse return null;
    const name = tree.tokenSlice(name_token);
    const init = member_init(outer_tree, outer.members, name) orelse return null;
    if (shapes_read.container_members(sources.arena, outer_tree, init)) |members| {
        const holder = try std.fmt.allocPrint(sources.arena, "{s}.{s}", .{ outer.holder, name });
        return .{ .path = outer.path, .root = outer.root, .members = members, .holder = holder };
    }
    return follow(sources, .{ .path = outer.path, .root = outer.root }, outer_tree, init, depth + 1);
}

/// The value of the declaration `name` among `members`, or null.
fn member_init(tree: *const Ast, members: []const Ast.Node.Index, name: []const u8) ?Ast.Node.Index {
    for (members) |member| {
        const declaration = tree.fullVarDecl(member) orelse continue;
        if (!std.mem.eql(u8, tree.tokenSlice(declaration.ast.mut_token + 1), name)) continue;
        return declaration.ast.init_node.unwrap();
    }
    return null;
}

/// The value of the first declaration of `name` in the file, at any depth, or null. A proof file
/// names its modules at its top level, or in its `proofs`.
fn declared(tree: *const Ast, name: []const u8) ?Ast.Node.Index {
    for (0..tree.nodes.len) |index| {
        const declaration = tree.fullVarDecl(@enumFromInt(index)) orelse continue;
        if (!std.mem.eql(u8, tree.tokenSlice(declaration.ast.mut_token + 1), name)) continue;
        return declaration.ast.init_node.unwrap();
    }
    return null;
}

/// The file that `@import("<name>")` names, as a module: a file beside `file`, std, or a module
/// that the proof file imports by name. Null for another builtin.
fn import_of(sources: *Sources, file: File, tree: *const Ast, node: Ast.Node.Index) Allocator.Error!?Target {
    if (!std.mem.eql(u8, tree.tokenSlice(tree.nodeMainToken(node)), "@import")) return null;
    var buffer: [2]Ast.Node.Index = undefined;
    const params = tree.builtinCallParams(&buffer, node) orelse return null;
    if (params.len != 1 or tree.nodeTag(params[0]) != .string_literal) return null;
    const literal = tree.tokenSlice(tree.nodeMainToken(params[0]));
    const name = literal[1 .. literal.len - 1];
    const imported = try imported_file(sources, file, name) orelse return null;
    const imported_tree = try sources.tree(imported.path) orelse return null;
    const holder = try type_name(sources.arena, imported) orelse return null;
    return .{ .path = imported.path, .root = imported.root, .members = imported_tree.rootDecls(), .holder = holder };
}

fn imported_file(sources: *Sources, file: File, name: []const u8) Allocator.Error!?File {
    if (std.mem.endsWith(u8, name, ".zig")) {
        const directory = std.fs.path.dirname(file.path) orelse ".";
        return .{ .path = try std.fs.path.resolve(sources.arena, &.{ directory, name }), .root = file.root };
    }
    if (std.mem.eql(u8, name, "std")) {
        const path = try std.fs.path.resolve(sources.arena, &.{ sources.zig_lib, "std", "std.zig" });
        return .{ .path = path, .root = path };
    }
    const path = sources.imports.get(name) orelse return null;
    return .{ .path = path, .root = path };
}

/// The `@typeName` that Zig 0.16 gives the file: the stem of its module's root file, or the path
/// of the file from the root's directory, without `.zig` and with `.` for each `/`.
pub fn type_name(arena: Allocator, file: File) Allocator.Error!?[]const u8 {
    const root = try std.fs.path.resolve(arena, &.{file.root});
    const path = try std.fs.path.resolve(arena, &.{file.path});
    if (std.mem.eql(u8, root, path)) return std.fs.path.stem(root);
    const directory = std.fs.path.dirname(root) orelse return null;
    if (!std.mem.startsWith(u8, path, directory) or path.len <= directory.len + 1) return null;
    if (!std.mem.endsWith(u8, path, ".zig")) return null;
    const relative = try arena.dupe(u8, path[directory.len + 1 .. path.len - ".zig".len]);
    std.mem.replaceScalar(u8, relative, std.fs.path.sep, '.');
    return relative;
}

const testing = std.testing;

fn test_sources(arena: Allocator) Sources {
    return .{ .arena = arena, .io = testing.io, .zig_lib = "/zig/lib" };
}

fn expect_holders(expected: []const []const u8, found: []const Target) !void {
    try testing.expectEqual(expected.len, found.len);
    for (expected, found) |want, got| try testing.expectEqualStrings(want, got.holder);
}

test "targets follows each set to its module: a file, std, an import, an alias and a type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var sources = test_sources(arena_state.allocator());
    try sources.imports.put(sources.arena, "codec", "/codec/src/codec.zig");
    try sources.hold("/p/proofs.zig",
        \\const sapo = @import("sapo");
        \\const std = @import("std");
        \\const bytes = @import("sub/bytes.zig");
        \\const alias = bytes;
        \\pub const a = sapo.automatic(bytes, .{});
        \\pub const b = sapo.automatic(std.mem, .{});
        \\pub const c = sapo.automatic(@import("codec"), .{});
        \\pub const d = sapo.automatic(alias.Counter, .{});
        \\pub const e = sapo.automatic(std.mem.Allocator, .{});
        \\pub const f = sapo.automatic(missing, .{});
    );
    try sources.hold("/p/sub/bytes.zig", "pub const Counter = struct { pub fn add(x: anytype) void {} };");
    try sources.hold("/zig/lib/std/std.zig", "pub const mem = @import(\"mem.zig\");");
    try sources.hold("/zig/lib/std/mem.zig", "pub const Allocator = @import(\"mem/Allocator.zig\");");
    try sources.hold("/zig/lib/std/mem/Allocator.zig", "pub fn free(x: anytype) void {}");
    try sources.hold("/codec/src/codec.zig", "pub fn decode(x: anytype) void {}");
    var found: std.ArrayList(Target) = .empty;
    try targets(&sources, "/p/proofs.zig", &found);
    try expect_holders(&.{ "sub.bytes", "mem", "codec", "sub.bytes.Counter", "mem.Allocator" }, found.items);
    try testing.expectEqualStrings("/zig/lib/std/std.zig", found.items[1].root);
    try testing.expectEqual(1, found.items[3].members.len);
}

test "type_name gives the stem of a root file and the path of another file from its directory" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("rootfile", (try type_name(arena, .{ .path = "/m/rootfile.zig", .root = "/m/rootfile.zig" })).?);
    try testing.expectEqualStrings("deep.leaf", (try type_name(arena, .{ .path = "/m/deep/leaf.zig", .root = "/m/rootfile.zig" })).?);
    try testing.expectEqual(null, try type_name(arena, .{ .path = "/other/leaf.zig", .root = "/m/rootfile.zig" }));
}
