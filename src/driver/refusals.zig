//! `sapo refusals`: the step of a proof build that finds each instance of a generic function that
//! Zig refuses, and writes the Zig file that Sapo's library imports as `sapo_refusals`
//! (decision 35). Zig stops a build at the first instance that it refuses, and its error names no
//! instance. So the step compiles each proof file once, to list the instances of its automatic
//! sets, and then each instance on its own, over the module graph that the build gives.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Ast = std.zig.Ast;
const manifest = @import("manifest.zig");
const main_runs = @import("main_runs.zig");
const memory_slots = @import("memory_slots.zig");
const shapes_resolve = @import("shapes_resolve.zig");
const refusals_graph = @import("refusals_graph.zig");
const refusals_compile = @import("refusals_compile.zig");
const Group = refusals_graph.Group;

pub const usage =
    \\usage: sapo refusals --output=<file> --work=<dir> --zig=<program> --zig-lib=<dir>
    \\       --cache=<dir> --global-cache=<dir> --memory-slots=<dir> [--jobs=<n>]
    \\       [--memory-total=<MiB>] [--group=<architecture> --module=<index>=<file>...
    \\       --dep=<index>:<name>:<index>... --sapo=<index>]...
    \\
    \\Compiles each instance of each generic function of each automatic set of each proof file on
    \\its own, and writes each one that Zig refuses, with the first error of Zig. add_proofs runs
    \\it before each proof build.
    \\
;

/// The text of the file that each compile of the step gives Sapo as `sapo_refusals`.
const no_refusals_text = "//! No refusal: `sapo refusals` gives this file to each of its own compiles.\n";

/// The constant that the root of a list exports: the instances of the sets of a proof file.
const instances_symbol = "sapo_instances";

/// The longest C file of a list that the step reads.
const c_len_max = 256 * 1024 * 1024;

const Arguments = struct {
    output: []const u8 = "",
    work: []const u8 = "",
    compile: refusals_graph.Compile = .{ .zig = "", .zig_lib = "", .cache = "", .global_cache = "", .no_refusals = "", .root = "", .c_output = null },
    memory_slots: []const u8 = "",
    jobs: ?u32 = null,
    memory_total_mib: ?u32 = null,
    groups: []const Group = &.{},
};

/// An instance of a generic function that a set of the proof file of `group` makes.
pub const Instance = struct {
    group: usize,
    set: []const u8,
    /// The `@typeName` of the set's module.
    module: []const u8,
    path: []const u8,
};

/// An instance that Zig refuses, and the first error of Zig.
pub const Refusal = struct {
    architecture: []const u8,
    module: []const u8,
    path: []const u8,
    first_error: []const u8,
};

/// Runs `sapo refusals` on `given`, the arguments after `refusals`, and returns the exit status.
pub fn run(arena: Allocator, io: Io, errors: *Io.Writer, given: []const []const u8) !u8 {
    var arguments = parse_arguments(arena, given) catch {
        try errors.writeAll(usage);
        return 2;
    };
    try Io.Dir.cwd().createDirPath(io, arguments.work);
    arguments.compile.no_refusals = try std.fs.path.join(arena, &.{ arguments.work, "no_refusals.zig" });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = arguments.compile.no_refusals, .data = no_refusals_text });
    const total_mib = arguments.memory_total_mib orelse main_runs.half_of_machine() orelse {
        try errors.writeAll("sapo: cannot read the memory of this machine; pass --memory-total\n");
        return 2;
    };
    var slots: memory_slots.Slots = try .open(io, arguments.memory_slots, @min(total_mib, memory_slots.memory_total_mib_max));
    defer slots.close(io);
    const context: refusals_compile.Context = .{
        .arena = arena,
        .io = io,
        .errors = errors,
        .jobs = arguments.jobs orelse @intCast(@min(std.Thread.getCpuCount() catch 1, std.math.maxInt(u32))),
        .slots = &slots,
        .cwd = try std.process.currentPathAlloc(io, arena),
    };
    const instances = try list(context, arguments) orelse return 2;
    const refusals = try refused(context, arguments, instances) orelse return 2;
    var text: Io.Writer.Allocating = .init(arena);
    try write(&text.writer, refusals);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = arguments.output, .data = text.written() });
    return 0;
}

const ParseError = error{ UnknownArgument, MissingArgument } || refusals_graph.ParseError;

fn parse_arguments(arena: Allocator, given: []const []const u8) ParseError!Arguments {
    var arguments: Arguments = .{};
    var groups: std.ArrayList(Group) = .empty;
    for (given) |argument| {
        if (try refusals_graph.parse_argument(arena, &groups, argument)) continue;
        if (!try parse_option(&arguments, argument)) return error.UnknownArgument;
    }
    for (groups.items) |group| try refusals_graph.check(group);
    const compile = arguments.compile;
    for ([_][]const u8{ arguments.output, arguments.work, compile.zig, compile.zig_lib, compile.cache, compile.global_cache, arguments.memory_slots }) |value| {
        if (value.len == 0) return error.MissingArgument;
    }
    arguments.groups = groups.items;
    return arguments;
}

/// Reads one option into `arguments`, and returns false when it is not one.
fn parse_option(arguments: *Arguments, argument: []const u8) ParseError!bool {
    const fields = .{
        .{ "--output=", &arguments.output },             .{ "--work=", &arguments.work },
        .{ "--zig=", &arguments.compile.zig },           .{ "--zig-lib=", &arguments.compile.zig_lib },
        .{ "--cache=", &arguments.compile.cache },       .{ "--global-cache=", &arguments.compile.global_cache },
        .{ "--memory-slots=", &arguments.memory_slots },
    };
    inline for (fields) |field| {
        if (std.mem.startsWith(u8, argument, field[0])) {
            field[1].* = argument[field[0].len..];
            return true;
        }
    }
    if (std.mem.startsWith(u8, argument, "--jobs=")) {
        arguments.jobs = try positive(argument["--jobs=".len..]);
        return true;
    }
    if (std.mem.startsWith(u8, argument, "--memory-total=")) {
        arguments.memory_total_mib = try positive(argument["--memory-total=".len..]);
        return true;
    }
    return false;
}

fn positive(text: []const u8) ParseError!u32 {
    const value = std.fmt.parseInt(u32, text, 10) catch return error.UnknownArgument;
    if (value == 0) return error.UnknownArgument;
    return value;
}

/// The instances of the sets of each group, once for each architecture, module and path. A group
/// whose proof file calls no `automatic` takes no compile. A group whose list does not compile
/// gives none: the proof build then stops at Zig's error, as it did before decision 35.
fn list(context: refusals_compile.Context, arguments: Arguments) !?[]const Instance {
    const arena = context.arena;
    var listed: std.ArrayList(usize) = .empty;
    var c_paths: std.ArrayList([]const u8) = .empty;
    var argvs: std.ArrayList([]const []const u8) = .empty;
    for (arguments.groups, 0..) |group, index| {
        if (!try calls_automatic(arena, context.io, group.proof_file())) continue;
        const directory = try group_directory(arena, arguments.work, index);
        var compile = arguments.compile;
        compile.root = try write_root(arena, context.io, directory, "list.zig", list_root);
        compile.c_output = try std.fs.path.join(arena, &.{ directory, "list.c" });
        try listed.append(arena, index);
        try c_paths.append(arena, compile.c_output.?);
        try argvs.append(arena, try refusals_graph.build_arguments(arena, group, compile));
    }
    const compiled = try refusals_compile.compile_all(context, argvs.items) orelse return null;
    var found: std.ArrayList(Instance) = .empty;
    for (listed.items, compiled, c_paths.items) |index, result, c_path| {
        if (!result.succeeded) continue;
        const c_text = try Io.Dir.cwd().readFileAlloc(context.io, c_path, arena, .limited(c_len_max));
        const text = manifest.exported_bytes(arena, c_text, instances_symbol) catch |failure| switch (failure) {
            error.ManifestMissing => continue,
            else => return failure,
        };
        try parse_instances(arena, arguments.groups, index, text, &found);
    }
    return found.items;
}

/// Appends to `found` each instance of `text`, the list of group `index`, that no earlier group
/// of the architecture gives.
pub fn parse_instances(arena: Allocator, groups: []const Group, index: usize, text: []const u8, found: *std.ArrayList(Instance)) !void {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var fields = std.mem.splitScalar(u8, line, '\t');
        const set = fields.next().?;
        const module = fields.next() orelse return error.ManifestMalformed;
        const path = fields.next() orelse return error.ManifestMalformed;
        const instance: Instance = .{ .group = index, .set = set, .module = module, .path = path };
        if (!has_instance(groups, found.items, instance)) try found.append(arena, instance);
    }
}

fn has_instance(groups: []const Group, found: []const Instance, instance: Instance) bool {
    for (found) |other| {
        if (!std.mem.eql(u8, groups[other.group].architecture, groups[instance.group].architecture)) continue;
        if (std.mem.eql(u8, other.module, instance.module) and std.mem.eql(u8, other.path, instance.path)) return true;
    }
    return false;
}

/// Compiles each instance on its own, and gives each one that Zig refuses.
fn refused(context: refusals_compile.Context, arguments: Arguments, instances: []const Instance) !?[]const Refusal {
    const arena = context.arena;
    const argvs = try arena.alloc([]const []const u8, instances.len);
    for (instances, argvs, 0..) |instance, *argv, number| {
        const directory = try group_directory(arena, arguments.work, instance.group);
        const name = try std.fmt.allocPrint(arena, "instance_{d}.zig", .{number});
        var compile = arguments.compile;
        compile.root = try write_root(arena, context.io, directory, name, try instance_root(arena, instance));
        argv.* = try refusals_graph.build_arguments(arena, arguments.groups[instance.group], compile);
    }
    const compiled = try refusals_compile.compile_all(context, argvs) orelse return null;
    var found: std.ArrayList(Refusal) = .empty;
    for (instances, compiled) |instance, result| {
        // A compile that the step stopped, or that wrote no error, refuses nothing.
        const first_error = result.first_error orelse continue;
        const architecture = arguments.groups[instance.group].architecture;
        try found.append(arena, .{ .architecture = architecture, .module = instance.module, .path = instance.path, .first_error = first_error });
    }
    return found.items;
}

/// The root of the list of a proof file: it exports the instances of its sets, and makes none.
const list_root =
    \\//! Written by `sapo refusals`: the list of the instances of the sets of a proof file.
    \\const sapo = @import("sapo");
    \\pub const panic = sapo.panic;
    \\pub const sapo_proof_root = true;
    \\const text = sapo.instances(@import("proofs"));
    \\export const sapo_instances: [text.len]u8 = text[0..text.len].*;
    \\
;

/// The root of the compile of one instance, which exports its proof alone, as the proof root
/// exports each proof.
fn instance_root(arena: Allocator, instance: Instance) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena,
        \\//! Written by `sapo refusals`: the proof of one instance.
        \\const sapo = @import("sapo");
        \\pub const panic = sapo.panic;
        \\pub const sapo_proof_root = true;
        \\comptime {{
        \\    sapo.export_instance(@import("proofs"), "{f}", "{f}");
        \\}}
        \\
    , .{ std.zig.fmtString(instance.set), std.zig.fmtString(instance.path) });
}

fn group_directory(arena: Allocator, work: []const u8, index: usize) Allocator.Error![]const u8 {
    return std.fs.path.join(arena, &.{ work, try std.fmt.allocPrint(arena, "group_{d}", .{index}) });
}

/// Writes `text` to the file `name` of `directory`, and gives its path.
fn write_root(arena: Allocator, io: Io, directory: []const u8, name: []const u8, text: []const u8) ![]const u8 {
    try Io.Dir.cwd().createDirPath(io, directory);
    const path = try std.fs.path.join(arena, &.{ directory, name });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text });
    return path;
}

/// Whether the file at `path` calls `<x>.automatic(...)`, as an automatic set does. A file that
/// the step cannot read or parse calls none.
pub fn calls_automatic(arena: Allocator, io: Io, path: []const u8) Allocator.Error!bool {
    const source = Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(shapes_resolve.source_len_max), .of(u8), 0) catch return false;
    var tree = try Ast.parse(arena, source, .zig);
    for (0..tree.nodes.len) |index| {
        var buffer: [1]Ast.Node.Index = undefined;
        const call = tree.fullCall(&buffer, @enumFromInt(index)) orelse continue;
        if (shapes_resolve.is_automatic(&tree, call)) return true;
    }
    return false;
}

/// Writes the refusals as the Zig file that the library reads: a struct for each architecture,
/// which holds a struct for each module, which holds the first error of each refused instance.
pub fn write(writer: *Io.Writer, refusals: []const Refusal) Io.Writer.Error!void {
    try writer.writeAll("//! The instances that Zig refuses, which `sapo refusals` wrote (decision 35).\n");
    for (refusals, 0..) |refusal, index| {
        if (seen_before(refusals[0..index], refusal.architecture, null)) continue;
        try writer.print("\npub const @\"{f}\" = struct {{\n", .{std.zig.fmtString(refusal.architecture)});
        for (refusals[index..], index..) |inner, at| {
            if (!std.mem.eql(u8, inner.architecture, refusal.architecture)) continue;
            if (seen_before(refusals[index..at], refusal.architecture, inner.module)) continue;
            try write_module(writer, refusals[at..], refusal.architecture, inner.module);
        }
        try writer.writeAll("};\n");
    }
}

fn write_module(writer: *Io.Writer, refusals: []const Refusal, architecture: []const u8, module: []const u8) Io.Writer.Error!void {
    try writer.print("    pub const @\"{f}\" = struct {{\n", .{std.zig.fmtString(module)});
    for (refusals) |refusal| {
        if (!std.mem.eql(u8, refusal.architecture, architecture) or !std.mem.eql(u8, refusal.module, module)) continue;
        try writer.print("        pub const @\"{f}\" = \"{f}\";\n", .{ std.zig.fmtString(refusal.path), std.zig.fmtString(refusal.first_error) });
    }
    try writer.writeAll("    };\n");
}

/// Whether `earlier` holds a refusal of `architecture`, and of `module` when it is not null.
fn seen_before(earlier: []const Refusal, architecture: []const u8, module: ?[]const u8) bool {
    for (earlier) |refusal| {
        if (!std.mem.eql(u8, refusal.architecture, architecture)) continue;
        if (module == null or std.mem.eql(u8, refusal.module, module.?)) return true;
    }
    return false;
}

const testing = std.testing;

test "parse_instances gives each instance once for each architecture" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const groups = [_]Group{ .{ .architecture = "x86_64" }, .{ .architecture = "x86_64" }, .{ .architecture = "aarch64" } };
    var found: std.ArrayList(Instance) = .empty;
    const text = "items\tgeneric_items\tlast(u8)\nitems\tgeneric_items\tis_even(i16)\n";
    for (0..groups.len) |index| try parse_instances(arena, &groups, index, text, &found);
    try testing.expectEqual(4, found.items.len);
    try testing.expectEqualStrings("is_even(i16)", found.items[1].path);
    try testing.expectEqual(2, found.items[3].group);
    try testing.expectError(error.ManifestMalformed, parse_instances(arena, &groups, 0, "items\tgeneric_items\n", &found));
}

test "write groups the refusals by architecture and module, and escapes each name and error" {
    var text: Io.Writer.Allocating = .init(testing.allocator);
    defer text.deinit();
    try write(&text.writer, &.{
        .{ .architecture = "x86_64", .module = "items", .path = "is_even(i16)", .first_error = "items.zig:20:18: error: invalid" },
        .{ .architecture = "aarch64", .module = "items", .path = "is_even(i16)", .first_error = "a" },
        .{ .architecture = "x86_64", .module = "math", .path = "sin(u8)", .first_error = "found 'u8' \"x\"" },
        .{ .architecture = "x86_64", .module = "items", .path = "half(bool)", .first_error = "b" },
    });
    try testing.expectEqualStrings(
        \\//! The instances that Zig refuses, which `sapo refusals` wrote (decision 35).
        \\
        \\pub const @"x86_64" = struct {
        \\    pub const @"items" = struct {
        \\        pub const @"is_even(i16)" = "items.zig:20:18: error: invalid";
        \\        pub const @"half(bool)" = "b";
        \\    };
        \\    pub const @"math" = struct {
        \\        pub const @"sin(u8)" = "found 'u8' \"x\"";
        \\    };
        \\};
        \\
        \\pub const @"aarch64" = struct {
        \\    pub const @"items" = struct {
        \\        pub const @"is_even(i16)" = "a";
        \\    };
        \\};
        \\
    , text.written());
}

test "calls_automatic finds a call of automatic in a proof file, and none in another file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.writeFile(testing.io, .{ .sub_path = "set.zig", .data = "const sapo = @import(\"sapo\");\npub const items = sapo.automatic(@import(\"items.zig\"), .{});\n" });
    try temporary.dir.writeFile(testing.io, .{ .sub_path = "plain.zig", .data = "const std = @import(\"std\");\npub fn proof_one() void {\n    std.debug.assert(true);\n}\n" });
    const root = try temporary.dir.realPathFileAlloc(testing.io, ".", arena);
    try testing.expect(try calls_automatic(arena, testing.io, try std.fs.path.join(arena, &.{ root, "set.zig" })));
    try testing.expect(!try calls_automatic(arena, testing.io, try std.fs.path.join(arena, &.{ root, "plain.zig" })));
    try testing.expect(!try calls_automatic(arena, testing.io, try std.fs.path.join(arena, &.{ root, "missing.zig" })));
}
