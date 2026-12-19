//! `sapo shapes`: the step of a proof build that reads the parameters of the generic functions of
//! each automatic set's module from its source, and writes them as the Zig file that sapo's
//! library imports as `sapo_shapes` (decision 34). Zig 0.16's `@typeInfo` gives no type to a
//! parameter that depends on a `comptime` parameter, so sapo reads the shape of its type here.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const shapes_read = @import("shapes_read.zig");
const shapes_resolve = @import("shapes_resolve.zig");
const Function = shapes_read.Function;

pub const usage =
    \\usage: sapo shapes --output=<file> --zig-lib=<dir> [--proofs=<file>]... [--import=<name>=<file>]...
    \\
    \\Writes the parameters of the generic functions of each module that an automatic set of a
    \\proof file proves, read from the source. add_proofs runs it before each proof build.
    \\
;

const Arguments = struct {
    output: []const u8 = "",
    zig_lib: []const u8 = "",
    proofs: []const []const u8 = &.{},
};

/// Runs `sapo shapes` on `given`, the arguments after `shapes`, and returns the exit status.
pub fn run(arena: Allocator, io: Io, errors: *Io.Writer, given: []const []const u8) !u8 {
    var sources: shapes_resolve.Sources = .{ .arena = arena, .io = io, .zig_lib = "" };
    const arguments = parse_arguments(arena, &sources, given) catch {
        try errors.writeAll(usage);
        return 2;
    };
    sources.zig_lib = arguments.zig_lib;
    const functions = try collect(&sources, arguments.proofs);
    var text: Io.Writer.Allocating = .init(arena);
    try write(&text.writer, functions);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = arguments.output, .data = text.written() });
    return 0;
}

const ParseError = error{ UnknownArgument, MissingOutput, MissingZigLib } || Allocator.Error;

fn parse_arguments(arena: Allocator, sources: *shapes_resolve.Sources, given: []const []const u8) ParseError!Arguments {
    var arguments: Arguments = .{};
    var proofs: std.ArrayList([]const u8) = .empty;
    for (given) |argument| {
        if (value_of(argument, "--output=")) |value| {
            arguments.output = value;
        } else if (value_of(argument, "--zig-lib=")) |value| {
            arguments.zig_lib = value;
        } else if (value_of(argument, "--proofs=")) |value| {
            try proofs.append(arena, value);
        } else if (value_of(argument, "--import=")) |value| {
            const equals = std.mem.indexOfScalar(u8, value, '=') orelse return error.UnknownArgument;
            try sources.imports.put(arena, value[0..equals], value[equals + 1 ..]);
        } else return error.UnknownArgument;
    }
    if (arguments.output.len == 0) return error.MissingOutput;
    if (arguments.zig_lib.len == 0) return error.MissingZigLib;
    arguments.proofs = proofs.items;
    return arguments;
}

fn value_of(argument: []const u8, comptime prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, argument, prefix)) return null;
    return argument[prefix.len..];
}

/// The generic functions of the module of each set of each proof file, once each.
pub fn collect(sources: *shapes_resolve.Sources, proofs: []const []const u8) Allocator.Error![]const Function {
    var targets: std.ArrayList(shapes_resolve.Target) = .empty;
    for (proofs) |path| try shapes_resolve.targets(sources, path, &targets);
    var found: std.ArrayList(Function) = .empty;
    for (targets.items) |target| {
        const tree = try sources.tree(target.path) orelse continue;
        var containers: std.ArrayList(shapes_read.Container) = .empty;
        try shapes_read.containers(sources.arena, tree, target.members, target.holder, 0, &containers);
        var read: std.ArrayList(Function) = .empty;
        for (containers.items) |container| {
            try shapes_read.read_functions(sources.arena, tree, container, &read);
            try read_aliases(sources, tree, target, container, &read);
        }
        for (read.items) |function| {
            if (!contains(found.items, function)) try found.append(sources.arena, function);
        }
    }
    return found.items;
}

/// Appends the parameters of each function that a public declaration of `container`, a container
/// of the file of `target`, names, under the name of the declaration, such as `pub const indexOf =
/// find;` (decision 41).
fn read_aliases(sources: *shapes_resolve.Sources, tree: *const std.zig.Ast, target: shapes_resolve.Target, container: shapes_read.Container, found: *std.ArrayList(Function)) Allocator.Error!void {
    for (container.members) |member| {
        const declaration = tree.fullVarDecl(member) orelse continue;
        if (declaration.visib_token == null) continue;
        const init = declaration.ast.init_node.unwrap() orelse continue;
        const named = try shapes_resolve.named_function(sources, target, container.members, init) orelse continue;
        var buffer: [1]std.zig.Ast.Node.Index = undefined;
        const proto = named.tree.fullFnProto(&buffer, named.node).?;
        const name = tree.tokenSlice(declaration.ast.mut_token + 1);
        try shapes_read.read_named(sources.arena, named.tree, proto, container.holder, name, found);
    }
}

fn contains(functions: []const Function, function: Function) bool {
    for (functions) |other| {
        if (std.mem.eql(u8, other.holder, function.holder) and std.mem.eql(u8, other.name, function.name) and
            same_params(other.params, function.params)) return true;
    }
    return false;
}

fn same_params(left: []const shapes_read.Param, right: []const shapes_read.Param) bool {
    if (left.len != right.len) return false;
    for (left, right) |a, b| {
        if (a.kind != b.kind or a.of != b.of) return false;
    }
    return true;
}

/// Writes `functions` as a Zig file: a struct for each `@typeName`, which declares each of its
/// functions as a tuple of the parameter lists that the step read for that name.
pub fn write(writer: *Io.Writer, functions: []const Function) Io.Writer.Error!void {
    try writer.writeAll(
        \\//! The parameters of the generic functions of the modules of the automatic sets, which
        \\//! `sapo shapes` read from the source (decision 34). The build writes this file.
        \\
    );
    for (functions, 0..) |function, index| {
        if (first_index(functions, function.holder) != index) continue;
        try writer.print("\npub const @\"{f}\" = struct {{\n", .{std.zig.fmtString(function.holder)});
        for (functions[index..], index..) |member, member_index| {
            if (!std.mem.eql(u8, member.holder, function.holder)) continue;
            if (first_name_index(functions, member) != member_index) continue;
            try write_function(writer, functions[member_index..], member);
        }
        try writer.writeAll("};\n");
    }
}

/// Writes each parameter list of `functions` whose holder and name are those of `function`.
fn write_function(writer: *Io.Writer, functions: []const Function, function: Function) Io.Writer.Error!void {
    try writer.print("    pub const @\"{f}\" = .{{\n", .{std.zig.fmtString(function.name)});
    for (functions) |other| {
        if (!std.mem.eql(u8, other.holder, function.holder) or !std.mem.eql(u8, other.name, function.name)) continue;
        try writer.writeAll("        .{");
        for (other.params, 0..) |param, index| {
            if (index > 0) try writer.writeAll(",");
            try writer.print(" .{{ .kind = .{t}, .of = {d} }}", .{ param.kind, param.of });
        }
        try writer.writeAll(" },\n");
    }
    try writer.writeAll("    };\n");
}

fn first_index(functions: []const Function, holder: []const u8) usize {
    for (functions, 0..) |function, index| {
        if (std.mem.eql(u8, function.holder, holder)) return index;
    }
    unreachable;
}

fn first_name_index(functions: []const Function, function: Function) usize {
    for (functions, 0..) |other, index| {
        if (std.mem.eql(u8, other.holder, function.holder) and std.mem.eql(u8, other.name, function.name)) return index;
    }
    unreachable;
}

const testing = std.testing;

test "collect reads the functions of each set's module once, and write groups them by type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var sources: shapes_resolve.Sources = .{ .arena = arena_state.allocator(), .io = testing.io, .zig_lib = "/zig/lib" };
    try sources.hold("/p/proofs.zig",
        \\const sapo = @import("sapo");
        \\const bytes = @import("bytes.zig");
        \\pub const a = sapo.automatic(bytes, .{});
        \\pub const b = sapo.automatic(bytes, .{ .types = &.{u16} });
    );
    try sources.hold("/p/bytes.zig",
        \\pub fn last(comptime T: type, items: []const T) T { return items[items.len - 1]; }
        \\pub fn even(value: anytype) bool { return value % 2 == 0; }
        \\pub const Box = struct { pub fn put(self: *Box, comptime n: usize) void {} };
    );
    const functions = try collect(&sources, &.{ "/p/proofs.zig", "/p/proofs.zig" });
    try testing.expectEqual(3, functions.len);
    var text: Io.Writer.Allocating = .init(arena_state.allocator());
    try write(&text.writer, functions);
    try testing.expectEqualStrings(
        \\//! The parameters of the generic functions of the modules of the automatic sets, which
        \\//! `sapo shapes` read from the source (decision 34). The build writes this file.
        \\
        \\pub const @"bytes" = struct {
        \\    pub const @"last" = .{
        \\        .{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .const_slice, .of = 0 } },
        \\    };
        \\    pub const @"even" = .{
        \\        .{ .{ .kind = .any, .of = 0 } },
        \\    };
        \\};
        \\
        \\pub const @"bytes.Box" = struct {
        \\    pub const @"put" = .{
        \\        .{ .{ .kind = .runtime, .of = 0 }, .{ .kind = .comptime_value, .of = 0 } },
        \\    };
        \\};
        \\
    , text.written());
}

test "collect reads each alias of a function, under its own name and the holder of its container" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var sources: shapes_resolve.Sources = .{ .arena = arena_state.allocator(), .io = testing.io, .zig_lib = "/zig/lib" };
    try sources.hold("/p/proofs.zig",
        \\const sapo = @import("sapo");
        \\pub const a = sapo.automatic(@import("bytes.zig"), .{});
    );
    try sources.hold("/p/bytes.zig",
        \\const parts = @import("parts.zig");
        \\pub const first = pick;
        \\fn pick(comptime T: type, items: []const T) T { return items[0]; }
        \\const hidden = pick;
        \\pub const Box = struct { pub const put = parts.put; };
    );
    try sources.hold("/p/parts.zig", "pub fn put(value: anytype) void {}");
    const functions = try collect(&sources, &.{"/p/proofs.zig"});
    try testing.expectEqual(2, functions.len);
    try testing.expectEqualStrings("bytes", functions[0].holder);
    try testing.expectEqualStrings("first", functions[0].name);
    try testing.expectEqual(.const_slice, functions[0].params[1].kind);
    try testing.expectEqualStrings("bytes.Box", functions[1].holder);
    try testing.expectEqualStrings("put", functions[1].name);
    try testing.expectEqual(.any, functions[1].params[0].kind);
}

test "parse_arguments reads each proof file and each import, and refuses a missing output" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var sources: shapes_resolve.Sources = .{ .arena = arena_state.allocator(), .io = testing.io, .zig_lib = "" };
    const arguments = try parse_arguments(arena_state.allocator(), &sources, &.{ "--output=out.zig", "--zig-lib=/lib", "--proofs=a.zig", "--import=codec=/c/codec.zig", "--proofs=b.zig" });
    try testing.expectEqual(2, arguments.proofs.len);
    try testing.expectEqualStrings("/c/codec.zig", sources.imports.get("codec").?);
    try testing.expectError(error.MissingOutput, parse_arguments(arena_state.allocator(), &sources, &.{"--zig-lib=/lib"}));
    try testing.expectError(error.UnknownArgument, parse_arguments(arena_state.allocator(), &sources, &.{"--other"}));
}

test {
    _ = shapes_read;
    _ = shapes_resolve;
}
