//! The checks of proof files of many proofs or declarations: `zig build test` writes each file,
//! runs `sapo shapes` and `sapo refusals` on it as `add_proofs` does, compiles it to C with Sapo's
//! proof root, and asks the driver for its last proofs. Zig's default quota of comptime branches
//! stopped a file of 56 proofs, in the code that reads the proofs of a file.

const std = @import("std");
const tables = @import("tables.zig");

/// The proofs of the first file, in its `pub const proofs`, beside an automatic set of generic
/// functions. Only the last proof has options, so each proof is about one declaration, and its line
/// of the manifest needs more than 1000 branches of the quota of each declaration. The quota counts
/// the declarations of the struct.
pub const plain_proofs_count = 550;

/// The module of the automatic set of the first and the third file. Zig refuses `is_even(i16)`, so
/// a file compiles only when `sapo refusals` reads the instances of its set.
const items_source =
    \\pub fn first(comptime T: type, items: []const T) ?T {
    \\    if (items.len == 0) return null;
    \\    return items[0];
    \\}
    \\
    \\pub fn is_even(value: anytype) bool {
    \\    return value % 2 == 0;
    \\}
    \\
;

/// The automatic set of `items_source` of a file, whose module the file imports as `import`.
/// `sapo refusals` compiles each instance of a module once, so each file takes a module of its own.
fn items_set(comptime import: []const u8) []const u8 {
    return "sapo.automatic(@import(\"" ++ import ++ "\"), .{ .types = &.{ u8, i16 } })";
}

/// The proofs of the second file. Each one stubs `stubs_per_proof` functions.
pub const wide_proofs_count = 2;

/// The functions that each proof of the second file stubs. Its stubs take more comptime branches
/// than its declarations, so each function of `src/sapo_proofs.zig` that compares or exports them
/// needs the quota of the stubs too. Zig refused an options declaration of 1000 stubs.
pub const stubs_per_proof = 500;

/// The tags of the enum whose input each proof of the second file takes. The mark of each tag's name
/// is a declaration of its own, since Zig stopped at 1000 branches when the proof counted the names
/// of 256 tags (decision 46).
pub const enum_tags_count = 256;

/// The public declarations of the third file, beside its struct, which holds an automatic set of
/// `items_source` alone. `Namespace` reads each declaration of the file, so `skipped`, `instances`
/// and `export_instance` need the quota of the declarations too.
pub const public_declarations_count = 600;

/// Makes `test_step` run the three checks with a Sapo module of its own, whose tables `driver`
/// writes with the slots of memory at `memory_slots`.
pub fn add(b: *std.Build, test_step: *std.Build.Step, driver: *std.Build.Step.Compile, memory_slots: []const u8) void {
    const module = b.createModule(.{ .root_source_file = b.path("src/sapo.zig") });
    module.addImport(tables.shapes_import, tables.shapes_module(b, driver));
    module.addImport(tables.refusals_import, tables.refusals_module(b, driver, memory_slots));
    const files = b.addWriteFiles();
    const items = b.createModule(.{ .root_source_file = files.add("many_items.zig", items_source) });
    const plain = files.add("many_proofs_plain.zig", plain_text(b.allocator) catch @panic("OOM"));
    const plain_names = &.{ b.fmt("proof_plain_{d}", .{plain_proofs_count - 1}), "automatic_first_i16", "automatic_is_even_u8" };
    test_step.dependOn(add_file(b, module, driver, plain, &.{.{ .name = "many_items", .module = items }}, plain_names));
    const wide = files.add("many_proofs_wide.zig", wide_text(b.allocator) catch @panic("OOM"));
    test_step.dependOn(add_file(b, module, driver, wide, &.{}, &.{b.fmt("proof_wide_{d}", .{wide_proofs_count - 1})}));
    const public_items = b.createModule(.{ .root_source_file = files.add("many_public_items.zig", items_source) });
    const public = files.add("many_proofs_public.zig", public_text(b.allocator) catch @panic("OOM"));
    test_step.dependOn(add_file(b, module, driver, public, &.{.{ .name = "many_public_items", .module = public_items }}, &.{"automatic_first_i16"}));
}

/// Gives the proof file at `path` to the steps of the tables of `module`, compiles it with the
/// proof root to C, and runs `sapo names` on the C for `last`, the names of proofs that the file
/// makes last. So the step fails when the manifest lacks one.
fn add_file(
    b: *std.Build,
    module: *std.Build.Module,
    driver: *std.Build.Step.Compile,
    path: std.Build.LazyPath,
    imports: []const std.Build.Module.Import,
    last: []const []const u8,
) *std.Build.Step {
    tables.add_shapes(b, module, path, imports);
    const proofs = b.createModule(.{
        .root_source_file = path,
        .imports = std.mem.concat(b.allocator, std.Build.Module.Import, &.{ imports, &.{.{ .name = "sapo", .module = module }} }) catch @panic("OOM"),
    });
    tables.add_refusals(b, module, proofs, "x86_64");
    const c_target = b.resolveTargetQuery(.{ .cpu_arch = .x86_64, .os_tag = .freestanding, .abi = .none, .ofmt = .c });
    const root = b.createModule(.{
        .root_source_file = b.path("src/root.zig"),
        .target = c_target,
        .optimize = .Debug,
        .imports = &.{
            .{ .name = "sapo", .module = module },
            .{ .name = "proofs", .module = proofs },
        },
    });
    const object = b.addObject(.{ .name = "many_proofs", .root_module = root });
    const names = b.addRunArtifact(driver);
    names.setName("sapo names of many proofs");
    names.addArg("names");
    for (last) |name| names.addArg(b.fmt("--name={s}", .{name}));
    names.addPrefixedFileArg("--c=", object.getEmittedBin());
    names.expectExitCode(0);
    return &names.step;
}

/// The source of the first file: `plain_proofs_count` proofs, and the options of the last.
fn plain_text(allocator: std.mem.Allocator) ![]const u8 {
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(allocator, "const sapo = @import(\"sapo\");\npub const proofs = struct {\n    pub const items = " ++ comptime items_set("many_items") ++ ";\n");
    for (0..plain_proofs_count) |index| {
        try source.print(allocator,
            \\    pub fn proof_plain_{d}() void {{
            \\        sapo.assert(sapo.any(u8) <= 255, "a u8 is at most 255");
            \\    }}
            \\
        , .{index});
    }
    try source.print(allocator, "    pub const proof_plain_{d}_options: sapo.Options = .{{ .unwind = 2 }};\n}};\n", .{plain_proofs_count - 1});
    return source.items;
}

/// The source of the second file: an enum of `enum_tags_count` tags, `stubs_per_proof` functions,
/// each with a stand-in, and `wide_proofs_count` proofs that each stub every function.
fn wide_text(allocator: std.mem.Allocator) ![]const u8 {
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(allocator, "const sapo = @import(\"sapo\");\nconst Tag = enum(u8) {");
    for (0..enum_tags_count) |index| try source.print(allocator, " tag_{d},", .{index});
    try source.appendSlice(allocator, " };\n");
    for (0..stubs_per_proof) |index| {
        try source.print(allocator,
            \\fn function_{d}(x: u8) u8 {{
            \\    return x;
            \\}}
            \\fn stand_in_{d}(x: u8) u8 {{
            \\    return x;
            \\}}
            \\
        , .{index} ** 2);
    }
    for (0..wide_proofs_count) |proof| {
        try source.print(allocator,
            \\pub fn proof_wide_{d}() void {{
            \\    sapo.assert(function_0(sapo.any(u8)) <= 255, "a u8 is at most 255");
            \\    sapo.assert(@intFromEnum(sapo.any(Tag)) <= 255, "a tag is at most 255");
            \\}}
            \\pub const proof_wide_{d}_options: sapo.Options = .{{ .stubs = &.{{
            \\
        , .{proof} ** 2);
        for (0..stubs_per_proof) |index| try source.print(allocator, "    sapo.stub(function_{d}, stand_in_{d}),\n", .{ index, index });
        try source.appendSlice(allocator, "} };\n");
    }
    return source.items;
}

/// The source of the third file: `public_declarations_count` public constants, and a struct that
/// holds the automatic set of the first file.
fn public_text(allocator: std.mem.Allocator) ![]const u8 {
    var source: std.ArrayList(u8) = .empty;
    try source.appendSlice(allocator, "const sapo = @import(\"sapo\");\n");
    for (0..public_declarations_count) |index| try source.print(allocator, "pub const value_{d} = {d};\n", .{ index, index });
    try source.appendSlice(allocator, "pub const proofs = struct {\n    pub const items = " ++ comptime items_set("many_public_items") ++ ";\n};\n");
    return source.items;
}
