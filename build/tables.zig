//! The steps of sapo's build that write the tables of the automatic sets, which sapo's module
//! imports: the shapes of the generic functions (decision 34) and the instances that Zig refuses
//! (decision 35). Each step is one run of the driver, which each proof build of a build shares.

const std = @import("std");

/// Gives the proof file `proofs` and its imports to the step that reads the shapes of the generic
/// functions, whose file the import `sapo_shapes` of `module` holds (decision 34).
pub fn add_shapes(b: *std.Build, module: *std.Build.Module, proofs: std.Build.LazyPath, imports: []const std.Build.Module.Import) void {
    const run = step_of_import(module, shapes_import);
    run.addPrefixedFileArg("--proofs=", proofs);
    for (imports) |import| {
        if (import.module.root_source_file) |path| run.addPrefixedFileArg(b.fmt("--import={s}=", .{import.name}), path);
    }
}

/// The step that writes the root file of the import `name` of `module`.
fn step_of_import(module: *std.Build.Module, name: []const u8) *std.Build.Step.Run {
    const imported = module.import_table.get(name).?;
    return imported.root_source_file.?.generated.file.step.cast(std.Build.Step.Run).?;
}

/// Gives the step that finds the instances that Zig refuses the module graph of `proofs`, for
/// `architecture` (decision 35). Module 0 is the proof file. The step writes the import
/// `sapo_refusals` of `sapo`, so the graph leaves it out. The graph holds each import that the
/// modules have when `add_proofs` runs.
pub fn add_refusals(b: *std.Build, sapo: *std.Build.Module, proofs: *std.Build.Module, architecture: []const u8) void {
    const run = step_of_import(sapo, refusals_import);
    run.addArg(b.fmt("--group={s}", .{architecture}));
    var modules: std.ArrayList(*std.Build.Module) = .empty;
    modules.append(b.allocator, proofs) catch @panic("OOM");
    var index: usize = 0;
    while (index < modules.items.len) : (index += 1) {
        const module = modules.items[index];
        run.addPrefixedFileArg(b.fmt("--module={d}=", .{index}), module.root_source_file.?);
        for (module.import_table.keys(), module.import_table.values()) |name, imported| {
            if (module == sapo and std.mem.eql(u8, name, refusals_import)) continue;
            // A module with no root file holds no Zig that a proof imports.
            if (imported.root_source_file == null) continue;
            run.addArg(b.fmt("--dep={d}:{s}:{d}", .{ index, name, place_of(b, &modules, imported) }));
        }
    }
    run.addArg(b.fmt("--sapo={d}", .{place_of(b, &modules, sapo)}));
}

/// The index of `module` in `modules`, where it is added when it is missing.
fn place_of(b: *std.Build, modules: *std.ArrayList(*std.Build.Module), module: *std.Build.Module) usize {
    for (modules.items, 0..) |other, index| {
        if (other == module) return index;
    }
    modules.append(b.allocator, module) catch @panic("OOM");
    return modules.items.len - 1;
}

/// The name of the import of sapo's module that holds the shapes of the generic functions.
pub const shapes_import = "sapo_shapes";
/// The name of the import of sapo's module that holds the instances that Zig refuses.
pub const refusals_import = "sapo_refusals";

/// The module of the file that `sapo shapes` writes: the parameters of each generic function of
/// the modules of the automatic sets, read from their source (decision 34). `add_proofs` and
/// `add_replays` give the step each proof file.
pub fn shapes_module(b: *std.Build, driver: *std.Build.Step.Compile) *std.Build.Module {
    const run = b.addRunArtifact(driver);
    run.setName("sapo shapes");
    // The step reads each module that a set names, and the build knows none of them.
    run.has_side_effects = true;
    run.addArg("shapes");
    run.addPrefixedDirectoryArg("--zig-lib=", .{ .cwd_relative = b.graph.zig_lib_directory.path orelse "." });
    const output = run.addPrefixedOutputFileArg("--output=", "sapo_shapes.zig");
    return b.createModule(.{ .root_source_file = output });
}

/// The module of the file that `sapo refusals` writes: each instance of a generic function of an
/// automatic set that Zig refuses, with Zig's first error (decision 35). `add_proofs` gives the
/// step the module graph of each proof file.
pub fn refusals_module(b: *std.Build, driver: *std.Build.Step.Compile, memory_slots: []const u8) *std.Build.Module {
    const run = b.addRunArtifact(driver);
    run.setName("sapo refusals");
    // The step reads each file that a module of a proof file imports, and the build knows none of
    // them.
    run.has_side_effects = true;
    run.addArg("refusals");
    run.addArg(b.fmt("--zig={s}", .{b.graph.zig_exe}));
    run.addPrefixedDirectoryArg("--zig-lib=", .{ .cwd_relative = b.graph.zig_lib_directory.path orelse "." });
    run.addArg(b.fmt("--cache={s}", .{b.cache_root.path orelse "."}));
    run.addArg(b.fmt("--global-cache={s}", .{b.graph.global_cache_root.path orelse "."}));
    run.addArg(b.fmt("--memory-slots={s}", .{memory_slots}));
    _ = run.addPrefixedOutputDirectoryArg("--work=", "sapo_refusals");
    const output = run.addPrefixedOutputFileArg("--output=", "sapo_refusals.zig");
    return b.createModule(.{ .root_source_file = output });
}
