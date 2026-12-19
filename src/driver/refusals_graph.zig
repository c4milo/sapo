//! The module graph of each proof file, as the build gives it to `sapo refusals` (decision 35),
//! and the arguments of `zig build-obj` that compile a root over it. It is a piece of
//! `refusals.zig`.
//!
//! Each group of the arguments starts with `--group=<architecture>`. Module 0 of a group is the
//! proof file, and `--sapo=<index>` names sapo's module. The build leaves out the import
//! `sapo_refusals` of sapo's module, since the step writes it, and each compile gives sapo a file
//! with no refusal in its place.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The import of sapo's module that holds the refusals, which no compile of the step reads.
pub const refusals_import = "sapo_refusals";

/// The most modules of one group.
pub const modules_max = 4096;

/// An import of a module: its name and the index of the module that it names.
pub const Import = struct {
    from: u32,
    name: []const u8,
    to: u32,
};

/// The modules of one proof file, for one architecture.
pub const Group = struct {
    architecture: []const u8,
    /// The root file of each module, by its index.
    roots: std.ArrayList([]const u8) = .empty,
    imports: std.ArrayList(Import) = .empty,
    sapo: ?u32 = null,

    /// The proof file: the root file of module 0.
    pub fn proof_file(group: Group) []const u8 {
        return group.roots.items[0];
    }
};

pub const ParseError = error{MalformedGraph} || Allocator.Error;

/// Reads one argument of the graph into `groups`, and returns false when it is not one.
pub fn parse_argument(arena: Allocator, groups: *std.ArrayList(Group), argument: []const u8) ParseError!bool {
    if (value_of(argument, "--group=")) |architecture| {
        if (architecture.len == 0) return error.MalformedGraph;
        try groups.append(arena, .{ .architecture = architecture });
        return true;
    }
    const prefixes = [_][]const u8{ "--module=", "--dep=", "--sapo=" };
    for (prefixes) |prefix| {
        if (value_of(argument, prefix) == null) continue;
        if (groups.items.len == 0) return error.MalformedGraph;
        try parse_member(arena, &groups.items[groups.items.len - 1], argument);
        return true;
    }
    return false;
}

fn parse_member(arena: Allocator, group: *Group, argument: []const u8) ParseError!void {
    if (value_of(argument, "--module=")) |value| {
        const equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.MalformedGraph;
        // The build gives each module in the order of its index.
        if (try index_of(value[0..equals]) != group.roots.items.len) return error.MalformedGraph;
        if (group.roots.items.len == modules_max) return error.MalformedGraph;
        return group.roots.append(arena, value[equals + 1 ..]);
    }
    if (value_of(argument, "--dep=")) |value| {
        var parts = std.mem.splitScalar(u8, value, ':');
        const from = try index_of(parts.next().?);
        const name = parts.next() orelse return error.MalformedGraph;
        const to = try index_of(parts.next() orelse return error.MalformedGraph);
        if (name.len == 0 or parts.next() != null) return error.MalformedGraph;
        return group.imports.append(arena, .{ .from = from, .name = name, .to = to });
    }
    group.sapo = try index_of(value_of(argument, "--sapo=").?);
}

/// Refuses a group with no module, with no sapo, or with an import of a module that it does not
/// give.
pub fn check(group: Group) ParseError!void {
    const count = group.roots.items.len;
    if (count == 0) return error.MalformedGraph;
    if ((group.sapo orelse return error.MalformedGraph) >= count) return error.MalformedGraph;
    for (group.imports.items) |import| {
        if (import.from >= count or import.to >= count) return error.MalformedGraph;
    }
}

fn index_of(text: []const u8) ParseError!u32 {
    return std.fmt.parseInt(u32, text, 10) catch error.MalformedGraph;
}

fn value_of(argument: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, argument, prefix)) return null;
    return argument[prefix.len..];
}

/// Where a compile of the step writes, and what it reads besides the graph.
pub const Compile = struct {
    zig: []const u8,
    zig_lib: []const u8,
    cache: []const u8,
    global_cache: []const u8,
    /// The file that each compile gives sapo as `sapo_refusals`.
    no_refusals: []const u8,
    /// The root of the compile, which imports `sapo` and `proofs`.
    root: []const u8,
    /// The C file to write, or null for a compile that writes nothing.
    c_output: ?[]const u8,
};

/// The arguments of `zig build-obj` that compile `compile.root` over the modules of `group`, as
/// the proof build compiles its root: in Debug, to C, for the baseline CPU of the architecture.
pub fn build_arguments(arena: Allocator, group: Group, compile: Compile) Allocator.Error![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(arena, &.{ compile.zig, "build-obj", "--color", "off", "-ofmt=c", "-ODebug", "-target" });
    try argv.append(arena, try std.fmt.allocPrint(arena, "{s}-freestanding-none", .{group.architecture}));
    try argv.appendSlice(arena, &.{ "-mcpu", "baseline" });
    if (compile.c_output) |path| {
        try argv.append(arena, try std.fmt.allocPrint(arena, "-femit-bin={s}", .{path}));
    } else try argv.append(arena, "-fno-emit-bin");
    // Each `--dep` names an import of the module of the next `-M`.
    try argv.appendSlice(arena, &.{ "--dep", try std.fmt.allocPrint(arena, "sapo=m{d}", .{group.sapo.?}), "--dep", "proofs=m0" });
    try argv.append(arena, try std.fmt.allocPrint(arena, "-Mroot={s}", .{compile.root}));
    for (group.roots.items, 0..) |root, index| {
        for (group.imports.items) |import| {
            if (import.from != index) continue;
            try argv.appendSlice(arena, &.{ "--dep", try std.fmt.allocPrint(arena, "{s}=m{d}", .{ import.name, import.to }) });
        }
        if (index == group.sapo.?) try argv.appendSlice(arena, &.{ "--dep", refusals_import ++ "=no_refusals" });
        try argv.append(arena, try std.fmt.allocPrint(arena, "-Mm{d}={s}", .{ index, root }));
    }
    try argv.append(arena, try std.fmt.allocPrint(arena, "-Mno_refusals={s}", .{compile.no_refusals}));
    try argv.appendSlice(arena, &.{
        "--cache-dir",        compile.cache,
        "--global-cache-dir", compile.global_cache,
        "--zig-lib-dir",      compile.zig_lib,
    });
    return argv.items;
}

const testing = std.testing;

fn parse_all(arena: Allocator, arguments: []const []const u8) ParseError![]Group {
    var groups: std.ArrayList(Group) = .empty;
    for (arguments) |argument| {
        if (!try parse_argument(arena, &groups, argument)) return error.MalformedGraph;
    }
    for (groups.items) |group| try check(group);
    return groups.items;
}

test "parse_argument reads the groups, and check refuses a group that names a module it does not give" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const groups = try parse_all(arena, &.{ "--group=x86_64", "--module=0=/p/proofs.zig", "--module=1=/s/sapo.zig", "--dep=0:sapo:1", "--sapo=1", "--group=aarch64", "--module=0=/q.zig", "--sapo=0" });
    try testing.expectEqual(2, groups.len);
    try testing.expectEqualStrings("/p/proofs.zig", groups[0].proof_file());
    try testing.expectEqualStrings("sapo", groups[0].imports.items[0].name);
    try testing.expectEqualStrings("aarch64", groups[1].architecture);
    try testing.expectError(error.MalformedGraph, parse_all(arena, &.{ "--group=x86_64", "--module=0=/p.zig", "--dep=0:sapo:1", "--sapo=0" }));
    try testing.expectError(error.MalformedGraph, parse_all(arena, &.{ "--group=x86_64", "--module=0=/p.zig" }));
    try testing.expectError(error.MalformedGraph, parse_all(arena, &.{ "--group=x86_64", "--module=1=/p.zig", "--sapo=0" }));
    try testing.expectError(error.MalformedGraph, parse_all(arena, &.{"--module=0=/p.zig"}));
    try testing.expectError(error.MalformedGraph, parse_all(arena, &.{ "--group=x86_64", "--module=0=/p.zig", "--dep=0::0", "--sapo=0" }));
}

test "build_arguments gives each module its imports before its -M, and sapo the file of no refusal" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const groups = try parse_all(arena, &.{ "--group=aarch64", "--module=0=/p/proofs.zig", "--module=1=/s/sapo.zig", "--module=2=/c/codec.zig", "--dep=0:codec:2", "--dep=0:sapo:1", "--dep=1:sapo_shapes:2", "--sapo=1" });
    const argv = try build_arguments(arena, groups[0], .{ .zig = "zig", .zig_lib = "/lib", .cache = "/c1", .global_cache = "/c2", .no_refusals = "/w/none.zig", .root = "/w/root.zig", .c_output = null });
    const joined = try std.mem.join(arena, " ", argv);
    try testing.expectEqualStrings("zig build-obj --color off -ofmt=c -ODebug -target aarch64-freestanding-none -mcpu baseline -fno-emit-bin " ++
        "--dep sapo=m1 --dep proofs=m0 -Mroot=/w/root.zig --dep codec=m2 --dep sapo=m1 -Mm0=/p/proofs.zig " ++
        "--dep sapo_shapes=m2 --dep sapo_refusals=no_refusals -Mm1=/s/sapo.zig -Mm2=/c/codec.zig -Mno_refusals=/w/none.zig " ++
        "--cache-dir /c1 --global-cache-dir /c2 --zig-lib-dir /lib", joined);
    const with_c = try build_arguments(arena, groups[0], .{ .zig = "zig", .zig_lib = "/lib", .cache = "/c1", .global_cache = "/c2", .no_refusals = "/w/none.zig", .root = "/w/root.zig", .c_output = "/w/list.c" });
    try testing.expectEqualStrings("-femit-bin=/w/list.c", with_c[10]);
}
