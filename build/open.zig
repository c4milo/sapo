//! The modules whose private declarations a proof file reads with `sapo.private` (decision 51).
//! Each one is a copy of `imports.copies`, which takes the root file of a copy of its folder that
//! `sapo open` writes. Each `.zig` file of that copy ends with an accessor of its own declarations,
//! and the root file also ends with an index of the files.

const std = @import("std");
const Module = std.Build.Module;

/// Gives each copy of `copies` that `names` names the root file of an opened copy of its folder,
/// which `driver` writes. A name that `refusal` refuses stops the build.
pub fn open(
    b: *std.Build,
    driver: *std.Build.Step.Compile,
    copies: []const Module.Import,
    names: []const []const u8,
) void {
    for (names, 0..) |name, index| {
        if (refusal(b.allocator, copies, names, index)) |text| std.debug.panic("{s}", .{text});
        const module = module_of(copies, name).?;
        module.root_source_file = opened_root(b, driver, name, module.root_source_file.?);
    }
}

/// Why the build cannot open the module that `names[index]` names, or null when it can: the name
/// comes twice, `.imports` does not hold it, the module has no root file, or the root file is at
/// the top of its build's folder, whose copy would hold the whole project.
fn refusal(allocator: std.mem.Allocator, copies: []const Module.Import, names: []const []const u8, index: usize) ?[]const u8 {
    const name = names[index];
    for (names[0..index]) |earlier| {
        if (std.mem.eql(u8, earlier, name)) return text_of(allocator, "sapo: .private_imports names {s} twice", name);
    }
    const module = module_of(copies, name) orelse
        return text_of(allocator, "sapo: .private_imports names {s}, which is not a name of .imports", name);
    const root = module.root_source_file orelse
        return text_of(allocator, "sapo: .private_imports names {s}, a module with no root file", name);
    if (at_top(root)) {
        return text_of(allocator, "sapo: .private_imports names {s}, whose root file is at the top of its build's folder; put the module's files in a folder of their own", name);
    }
    return null;
}

fn text_of(allocator: std.mem.Allocator, comptime format: []const u8, name: []const u8) []const u8 {
    return std.fmt.allocPrint(allocator, format, .{name}) catch @panic("OOM");
}

fn module_of(copies: []const Module.Import, name: []const u8) ?*Module {
    for (copies) |import| {
        if (std.mem.eql(u8, import.name, name)) return import.module;
    }
    return null;
}

/// The root file of the opened copy of the folder of `root`. The build first copies the folder:
/// that copy's path changes with its contents, so `sapo open` runs again when a file changes.
fn opened_root(b: *std.Build, driver: *std.Build.Step.Compile, name: []const u8, root: std.Build.LazyPath) std.Build.LazyPath {
    const files = b.addWriteFiles();
    const folder = files.addCopyDirectory(root.dirname(), "", .{});
    const basename = root.basename(b, &files.step);
    const run = b.addRunArtifact(driver);
    run.setName(b.fmt("sapo open {s}", .{name}));
    run.addArg("open");
    run.addPrefixedDirectoryArg("--folder=", folder);
    run.addArg(b.fmt("--root={s}", .{basename}));
    const output = run.addPrefixedOutputDirectoryArg("--output=", "opened");
    return output.path(b, basename);
}

/// Whether `root` is a file at the top of its build's folder.
fn at_top(root: std.Build.LazyPath) bool {
    return switch (root) {
        .src_path => |source| std.fs.path.dirname(source.sub_path) == null,
        .dependency => |dependency| std.fs.path.dirname(dependency.sub_path) == null,
        .cwd_relative, .generated => false,
    };
}

/// A module whose root file is `path` of a build's folder, with no import.
fn test_module(owner: *std.Build, path: ?[]const u8) Module {
    var module: Module = undefined;
    module.root_source_file = if (path) |sub_path| .{ .src_path = .{ .owner = owner, .sub_path = sub_path } } else null;
    return module;
}

test "refusal takes a module in a folder of its own, once" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: std.Build = undefined;
    var text = test_module(&b, "src/text/text.zig");
    const copies = [_]Module.Import{.{ .name = "text", .module = &text }};
    try std.testing.expectEqual(null, refusal(arena.allocator(), &copies, &.{"text"}, 0));
    try std.testing.expectEqualStrings(
        "sapo: .private_imports names text twice",
        refusal(arena.allocator(), &copies, &.{ "text", "text" }, 1).?,
    );
}

test "refusal names a missing import, a module with no root file and a root at the top" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var b: std.Build = undefined;
    var rootless = test_module(&b, null);
    var top = test_module(&b, "text.zig");
    const copies = [_]Module.Import{ .{ .name = "rootless", .module = &rootless }, .{ .name = "top", .module = &top } };
    try std.testing.expectEqualStrings(
        "sapo: .private_imports names words, which is not a name of .imports",
        refusal(arena.allocator(), &copies, &.{"words"}, 0).?,
    );
    try std.testing.expectEqualStrings(
        "sapo: .private_imports names rootless, a module with no root file",
        refusal(arena.allocator(), &copies, &.{"rootless"}, 0).?,
    );
    try std.testing.expectEqualStrings(
        "sapo: .private_imports names top, whose root file is at the top of its build's folder; put the module's files in a folder of their own",
        refusal(arena.allocator(), &copies, &.{"top"}, 0).?,
    );
}
