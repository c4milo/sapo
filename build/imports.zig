//! The modules of a proof file's imports, as the proofs and the replay tests build them (decision
//! 48). A project makes its modules with its build's target and mode. A module that names a target
//! or a mode keeps them inside the proof's compile: its `builtin` gives that target and that mode,
//! and CBMC models the proof's. So each module of the graph takes a copy with neither, which takes
//! the target and the mode of the module that imports it.

const std = @import("std");
const Module = std.Build.Module;

/// The copy of each module of `imports` and of each module it imports, under the names of
/// `imports`. A module that two modules import has one copy. The copies hold the imports that
/// each module has when the build calls this. `sapo` stays as it is: the proof file imports it
/// too, and its tables are the outputs of steps that read the module graph.
pub fn copies(b: *std.Build, imports: []const Module.Import, sapo: *Module) []const Module.Import {
    var copied: std.AutoHashMapUnmanaged(*Module, *Module) = .empty;
    copied.put(b.allocator, sapo, sapo) catch @panic("OOM");
    const result = b.allocator.alloc(Module.Import, imports.len) catch @panic("OOM");
    for (imports, result) |import, *copy| {
        copy.* = .{ .name = import.name, .module = copy_of(b, import.module, &copied) };
    }
    return result;
}

fn copy_of(b: *std.Build, module: *Module, copied: *std.AutoHashMapUnmanaged(*Module, *Module)) *Module {
    if (copied.get(module)) |copy| return copy;
    const copy = b.allocator.create(Module) catch @panic("OOM");
    copy.* = module.*;
    copy.resolved_target = null;
    copy.optimize = null;
    copy.import_table = .empty;
    copied.put(b.allocator, module, copy) catch @panic("OOM");
    var entries = module.import_table.iterator();
    while (entries.next()) |entry| {
        copy.addImport(entry.key_ptr.*, copy_of(b, entry.value_ptr.*, copied));
    }
    return copy;
}

/// A build whose allocator alone is set, which is all that a copy reads of it.
fn test_build(arena: *std.heap.ArenaAllocator) std.Build {
    var b: std.Build = undefined;
    b.allocator = arena.allocator();
    return b;
}

/// A module with a target and a mode, as a project's build makes one, and no import.
fn test_module(b: *std.Build) Module {
    var module: Module = undefined;
    module.owner = b;
    module.root_source_file = null;
    module.import_table = .empty;
    module.resolved_target = .{ .query = .{}, .result = @import("builtin").target };
    module.optimize = .ReleaseFast;
    module.cached_graph = .{ .modules = &.{}, .names = &.{} };
    return module;
}

test "copies drop the target and the mode, and leave the modules of the build as they are" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b = test_build(&arena);
    var codec = test_module(&b);
    var sapo = test_module(&b);
    const result = copies(&b, &.{.{ .name = "codec", .module = &codec }}, &sapo);
    try std.testing.expectEqualStrings("codec", result[0].name);
    try std.testing.expect(result[0].module != &codec);
    try std.testing.expect(result[0].module.resolved_target == null);
    try std.testing.expectEqual(null, result[0].module.optimize);
    try std.testing.expectEqual(.ReleaseFast, codec.optimize.?);
    try std.testing.expect(codec.resolved_target != null);
}

test "copies give a module that two modules import one copy, and keep sapo" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b = test_build(&arena);
    var words = test_module(&b);
    var machine = test_module(&b);
    var sapo = test_module(&b);
    machine.addImport("words", &words);
    machine.addImport("sapo", &sapo);
    const result = copies(&b, &.{
        .{ .name = "words", .module = &words },
        .{ .name = "machine", .module = &machine },
    }, &sapo);
    try std.testing.expectEqual(result[0].module, result[1].module.import_table.get("words").?);
    try std.testing.expectEqual(&sapo, result[1].module.import_table.get("sapo").?);
    try std.testing.expectEqual(&words, machine.import_table.get("words").?);
}

test "copies end on modules that import each other" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b = test_build(&arena);
    var first = test_module(&b);
    var second = test_module(&b);
    var sapo = test_module(&b);
    first.addImport("second", &second);
    second.addImport("first", &first);
    const result = copies(&b, &.{.{ .name = "first", .module = &first }}, &sapo);
    const second_copy = result[0].module.import_table.get("second").?;
    try std.testing.expectEqual(result[0].module, second_copy.import_table.get("first").?);
}
