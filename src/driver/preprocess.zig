//! Runs the C preprocessor on the C of one proof, and writes the result to the proof's `.i` file.
//! CBMC and goto-cc read that file and run no preprocessor of their own (design §7).
//!
//! CBMC 6.11.0 runs `gcc -E` itself for `--os linux`, with `-m64` for `--arch x86_64`. A gcc for
//! arm64 refuses that flag, so an x86-64 proof failed on an arm64 Linux host. The driver gives the
//! preprocessor each of CBMC's arguments but `-m64`, in CBMC's order. On an x86-64 host, `-m64` is
//! gcc's default, so the C is the same as CBMC's.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_steps = @import("cbmc_steps.zig");

/// The C preprocessor, a name on PATH: the program that CBMC 6.11.0 runs for `--os linux`.
pub const program = "gcc";

/// The C standard that CBMC 6.11.0 gives the preprocessor on Linux and on macOS.
const c_standard = "-std=gnu11";

/// The macro that CBMC 6.11.0 defines for each file it reads.
const cprover_define = "-D__CPROVER__";

/// The flags that CBMC 6.11.0 gives the preprocessor for `char`: `-funsigned-char` for an
/// architecture whose `char` is unsigned.
fn char_flags(architecture: cbmc.Architecture) []const []const u8 {
    return switch (architecture) {
        .x86_64 => &.{},
        .aarch64 => &.{"-funsigned-char"},
    };
}

/// The macros that CBMC 6.11.0 defines for `--arch`, in its order, after the macros of `-D`.
fn architecture_defines(architecture: cbmc.Architecture) []const []const u8 {
    return switch (architecture) {
        .x86_64 => &.{ "-D__LP64__", "-D__x86_64", "-D__x86_64__", "-D_LP64", "-D__amd64__", "-D__amd64" },
        .aarch64 => &.{"-D__aarch64__"},
    };
}

/// The command that writes the C of `options.c_path` after the preprocessor to standard output,
/// with the macros of each stub.
pub fn argv(arena: Allocator, options: cbmc.Options) Allocator.Error![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    try arguments.appendSlice(arena, &.{ program, "-E", cprover_define });
    try arguments.appendSlice(arena, char_flags(options.architecture));
    try arguments.append(arena, c_standard);
    for (options.defines) |define| try arguments.append(arena, try std.mem.concat(arena, u8, &.{ "-D", define }));
    try arguments.appendSlice(arena, architecture_defines(options.architecture));
    try arguments.append(arena, try std.mem.concat(arena, u8, &.{ "-I", options.zig_lib }));
    try arguments.append(arena, options.c_path);
    return arguments.items;
}

/// Runs the preprocessor as the first step of a proof, and writes its C to the proof's `.i` file,
/// with `appended` after it on a line of its own. Returns the path of the file, or null when the
/// step failed.
pub fn write(steps: *cbmc_steps.Steps, appended: []const u8) cbmc.RunError!?[]const u8 {
    const arena = steps.arena;
    const options = steps.options;
    const result = try steps.run(try argv(arena, options), true) orelse return null;
    const path = try std.fmt.allocPrint(arena, "{s}.{s}.i", .{ options.c_path, options.entry });
    const text = if (appended.len == 0) result.stdout else try std.mem.concat(arena, u8, &.{ result.stdout, "\n", appended });
    try Io.Dir.cwd().writeFile(steps.io, .{ .sub_path = path, .data = text });
    return path;
}

// Tests.

const testing = std.testing;

test "argv gives gcc CBMC's arguments for x86-64 but -m64" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try argv(arena, .{ .c_path = "w/p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .defines = &.{"SAPO_STUB_a=b"}, .features = undefined });
    try testing.expectEqualStrings("gcc -E -D__CPROVER__ -std=gnu11 -DSAPO_STUB_a=b -D__LP64__ -D__x86_64 -D__x86_64__ -D_LP64 " ++
        "-D__amd64__ -D__amd64 -I/lib w/p.c", try std.mem.join(arena, " ", arguments));
}

test "argv gives gcc CBMC's arguments for arm64, whose char is unsigned" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try argv(arena, .{
        .c_path = "w/p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .architecture = .aarch64,
        .defines = &.{ "SAPO_STUB_a=b", "SAPO_STUB_c=d" },
        .features = undefined,
    });
    try testing.expectEqualStrings("gcc -E -D__CPROVER__ -funsigned-char -std=gnu11 -DSAPO_STUB_a=b -DSAPO_STUB_c=d -D__aarch64__ " ++
        "-I/lib w/p.c", try std.mem.join(arena, " ", arguments));
}

test "write puts the preprocessed C and the appended text in the proof's .i file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    const root = try directory.dir.realPathFileAlloc(testing.io, ".", arena);
    const c_path = try std.fs.path.join(arena, &.{ root, "p.c" });
    try directory.dir.writeFile(testing.io, .{ .sub_path = "p.c", .data = "int x = VALUE;\n" });
    var steps: cbmc_steps.Steps = .start(arena, testing.io, .{
        .c_path = c_path,
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .defines = &.{"VALUE=7"},
        .timeout_seconds = 60,
        .memory_mib = 512,
        .features = undefined,
    });
    const path = (try write(&steps, "int y;")) orelse return error.TestUnexpectedResult;
    try testing.expectStringEndsWith(path, "p.c.sapo_proof_a.i");
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 16));
    try testing.expect(std.mem.indexOf(u8, text, "int x = 7;\n") != null);
    try testing.expectStringEndsWith(text, "\nint y;");
}
