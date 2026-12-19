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

/// The run that writes the root file of the import `name` of `module`. The root file is the copy
/// that `stable_path` makes of the run's output.
fn step_of_import(module: *std.Build.Module, name: []const u8) *std.Build.Step.Run {
    const imported = module.import_table.get(name).?;
    const step = imported.root_source_file.?.generated.file.step;
    std.debug.assert(step.id == .custom);
    const copy: *TableCopy = @fieldParentPtr("step", step);
    return copy.source.generated.file.step.cast(std.Build.Step.Run).?;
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
    return b.createModule(.{ .root_source_file = stable_path(b, output, "sapo_shapes.zig") });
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
    return b.createModule(.{ .root_source_file = stable_path(b, output, "sapo_refusals.zig") });
}

/// A copy of `output` at a path that its bytes alone decide. The run's output moves when the
/// driver's binary or a proof file changes. Zig then compiles each proof file again, and two
/// compiles can give the functions of the C other names, so each result in the cache would miss
/// (decision 36).
fn stable_path(b: *std.Build, output: std.Build.LazyPath, name: []const u8) std.Build.LazyPath {
    const copy = b.allocator.create(TableCopy) catch @panic("OOM");
    copy.* = .{
        .step = .init(.{ .id = .custom, .name = b.fmt("copy {s}", .{name}), .owner = b, .makeFn = TableCopy.make }),
        .source = output,
        .name = name,
        .output = .{ .step = &copy.step },
    };
    output.addStepDependencies(&copy.step);
    return .{ .generated = .{ .file = &copy.output } };
}

/// The most bytes of a table that a copy reads.
const table_len_max = 64 * 1024 * 1024;

/// A step that copies a table to `o/<digest>/<name>` in the project's Zig cache. The digest is the
/// SHA-256 of the table's bytes in hexadecimal, which is longer than the names that Zig gives.
const TableCopy = struct {
    step: std.Build.Step,
    source: std.Build.LazyPath,
    name: []const u8,
    output: std.Build.GeneratedFile,

    fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) !void {
        _ = options;
        const copy: *TableCopy = @fieldParentPtr("step", step);
        const b = step.owner;
        const io = b.graph.io;
        try step.addWatchInput(copy.source);
        const source = copy.source.getPath3(b, step);
        const bytes = try source.root_dir.handle.readFileAlloc(io, source.sub_path, b.allocator, .limited(table_len_max));
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        const sub_path = b.pathJoin(&.{ "o", &std.fmt.bytesToHex(digest, .lower), copy.name });
        copy.output.path = try b.cache_root.join(b.allocator, &.{sub_path});
        // The bytes decide the path, so a file at the path holds these bytes.
        step.result_cached = true;
        b.cache_root.handle.access(io, sub_path, .{}) catch {
            step.result_cached = false;
            // Another build can write the same file at the same time, and the first one stays.
            var atomic = try b.cache_root.handle.createFileAtomic(io, sub_path, .{ .make_path = true, .replace = false });
            defer atomic.deinit(io);
            try atomic.file.writeStreamingAll(io, bytes);
            atomic.link(io) catch |err| if (err != error.PathAlreadyExists) return err;
        };
    }
};

/// A step of sapo's own tests: two tables with the same bytes at two paths get one copy, and a
/// table with other bytes gets another (decision 36).
pub fn add_copy_check(b: *std.Build) *std.Build.Step {
    const text = "pub const table = 1;\n";
    const check = b.allocator.create(CopyCheck) catch @panic("OOM");
    check.* = .{
        .step = .init(.{ .id = .custom, .name = "check the copies of a table", .owner = b, .makeFn = CopyCheck.make }),
        .copies = .{
            stable_path(b, b.addWriteFiles().add("first/sapo_table.zig", text), "sapo_table.zig"),
            stable_path(b, b.addWriteFiles().add("second/sapo_table.zig", text), "sapo_table.zig"),
            stable_path(b, b.addWriteFiles().add("first/sapo_table.zig", text ++ "\n"), "sapo_table.zig"),
        },
    };
    for (check.copies) |copy| copy.addStepDependencies(&check.step);
    return &check.step;
}

/// The step of `add_copy_check`. The first two copies hold the same bytes, and the third other
/// bytes.
const CopyCheck = struct {
    step: std.Build.Step,
    copies: [3]std.Build.LazyPath,

    fn make(step: *std.Build.Step, options: std.Build.Step.MakeOptions) !void {
        _ = options;
        const check: *CopyCheck = @fieldParentPtr("step", step);
        const b = step.owner;
        const first = check.copies[0].getPath2(b, step);
        const second = check.copies[1].getPath2(b, step);
        const other = check.copies[2].getPath2(b, step);
        if (!std.mem.eql(u8, first, second)) return step.fail("two tables with the same bytes have two copies: {s} and {s}", .{ first, second });
        if (std.mem.eql(u8, first, other)) return step.fail("two tables with other bytes have one copy: {s}", .{first});
    }
};
