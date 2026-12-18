//! Runs the C preprocessor on the C of one proof, and writes the result to the proof's `.i` file.
//! CBMC and goto-cc read that file and run no preprocessor on it (design §7).
//!
//! CBMC, goto-cc and goto-instrument 6.11.0 run `gcc` from PATH: to learn its version, and to
//! read the C of their own library, with `-m64` for `--arch x86_64`. A gcc for arm64 refuses that
//! flag, so an x86-64 proof failed on an arm64 Linux host. The driver writes a program named
//! `gcc` that runs `zig cc` for the proof's architecture, and puts its directory first on their
//! PATH. The driver runs that program for its own step too, so no step runs the host's gcc, and
//! the C is the same on each host (decision 25).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const cbmc = @import("cbmc.zig");
const cbmc_steps = @import("cbmc_steps.zig");
const literals = @import("literals.zig");

/// The name of the program that CBMC 6.11.0 runs as its preprocessor for `--os linux`.
pub const program_name = "gcc";

/// The directory of the work directory that holds the driver's `gcc`.
const directory_name = "zig-cc";

/// The C standard that CBMC 6.11.0 gives the preprocessor on Linux and on macOS.
const c_standard = "-std=gnu11";

/// The macro that CBMC 6.11.0 defines for each file it reads.
const cprover_define = "-D__CPROVER__";

/// The target that `zig cc` reads the C for: the proof's architecture, and Linux with glibc, which
/// CBMC models.
pub fn target(architecture: cbmc.Architecture) []const u8 {
    return switch (architecture) {
        .x86_64 => "x86_64-linux-gnu",
        .aarch64 => "aarch64-linux-gnu",
    };
}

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

/// The text of the driver's `gcc`: a shell script that runs `zig cc` for `architecture` with each
/// argument it gets. A single quote in the path of `zig` ends the quotes, and an escaped quote and
/// a new quote follow it.
pub fn script(arena: Allocator, zig: []const u8, architecture: cbmc.Architecture) Allocator.Error![]const u8 {
    const quoted = try std.mem.replaceOwned(u8, arena, zig, "'", "'\\''");
    return std.fmt.allocPrint(arena,
        \\#!/bin/sh
        \\# The gcc that sapo gives CBMC: zig cc for the architecture of the proofs (decision 25).
        \\exec '{s}' cc -target {s} "$@"
        \\
    , .{ quoted, target(architecture) });
}

/// Writes the driver's `gcc` for `zig` and `architecture` into `work`, and returns its path.
pub fn write_program(arena: Allocator, io: Io, work: []const u8, zig: []const u8, architecture: cbmc.Architecture) ![]const u8 {
    const directory = try std.fs.path.join(arena, &.{ work, directory_name });
    return write_executable(arena, io, directory, program_name, try script(arena, zig, architecture));
}

/// Writes `text` to the program `name` in `directory`, which it makes, and returns its path.
pub fn write_executable(arena: Allocator, io: Io, directory: []const u8, name: []const u8, text: []const u8) ![]const u8 {
    try Io.Dir.cwd().createDirPath(io, directory);
    const path = try std.fs.path.join(arena, &.{ directory, name });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = path, .data = text, .flags = .{ .permissions = .executable_file } });
    return path;
}

/// The environment of each step: `parent`, with the directory of `program` first on PATH. CBMC,
/// goto-cc and goto-instrument then find the driver's `gcc` before the host's.
pub fn environ_of(arena: Allocator, parent: *const Environ.Map, program: []const u8) Allocator.Error!Environ.Map {
    var environ = try parent.clone(arena);
    const directory = std.fs.path.dirname(program) orelse ".";
    const path = if (parent.get("PATH")) |old| try std.mem.concat(arena, u8, &.{ directory, &.{std.fs.path.delimiter}, old }) else directory;
    try environ.put("PATH", path);
    return environ;
}

/// The command that writes the C of `options.c_path` after the preprocessor to standard output,
/// with the macros of each stub. It gives the preprocessor each of CBMC's arguments but `-m64`, in
/// CBMC's order.
pub fn argv(arena: Allocator, options: cbmc.Options) Allocator.Error![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    try arguments.appendSlice(arena, &.{ options.preprocessor, "-E", cprover_define });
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
    // CBMC misreads a digit after an octal escape, so the driver writes it as an escape (design §7).
    const preprocessed = try literals.escape_digits(arena, result.stdout);
    const text = if (appended.len == 0) preprocessed else try std.mem.concat(arena, u8, &.{ preprocessed, "\n", appended });
    try Io.Dir.cwd().writeFile(steps.io, .{ .sub_path = path, .data = text });
    return path;
}

/// For the tests of the steps: writes a preprocessor into `directory` that writes the C file it
/// gets, its last argument, as it is. Returns its path.
pub fn write_test_program(arena: Allocator, io: Io, directory: []const u8) ![]const u8 {
    return write_executable(arena, io, directory, "pass-through", "#!/bin/sh\nfor last; do :; done\nexec cat \"$last\"\n");
}

// Tests.

const testing = std.testing;

test "argv gives the driver's gcc CBMC's arguments for x86-64 but -m64" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try argv(arena, .{ .preprocessor = "w/zig-cc/gcc", .c_path = "w/p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .defines = &.{"SAPO_STUB_a=b"}, .features = undefined });
    try testing.expectEqualStrings("w/zig-cc/gcc -E -D__CPROVER__ -std=gnu11 -DSAPO_STUB_a=b -D__LP64__ -D__x86_64 -D__x86_64__ -D_LP64 " ++
        "-D__amd64__ -D__amd64 -I/lib w/p.c", try std.mem.join(arena, " ", arguments));
}

test "argv gives the driver's gcc CBMC's arguments for arm64, whose char is unsigned" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try argv(arena, .{
        .preprocessor = "w/zig-cc/gcc",
        .c_path = "w/p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .architecture = .aarch64,
        .defines = &.{ "SAPO_STUB_a=b", "SAPO_STUB_c=d" },
        .features = undefined,
    });
    try testing.expectEqualStrings("w/zig-cc/gcc -E -D__CPROVER__ -funsigned-char -std=gnu11 -DSAPO_STUB_a=b -DSAPO_STUB_c=d -D__aarch64__ " ++
        "-I/lib w/p.c", try std.mem.join(arena, " ", arguments));
}

test "write_program writes a gcc that runs zig cc for the architecture, with each argument" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    const root = try directory.dir.realPathFileAlloc(testing.io, ".", arena);
    // A zig whose path holds a space and a single quote, which prints each argument it gets on a
    // line of its own.
    const zig = try write_executable(arena, testing.io, root, "my 'zig", "#!/bin/sh\nprintf '%s\\n' \"$@\"\n");
    const program = try write_program(arena, testing.io, root, zig, .aarch64);
    try testing.expectEqualStrings(try std.fs.path.join(arena, &.{ root, "zig-cc", "gcc" }), program);
    const result = try std.process.run(arena, testing.io, .{ .argv = &.{ program, "-E", "a b.c" } });
    try testing.expectEqualStrings("cc\n-target\naarch64-linux-gnu\n-E\na b.c\n", result.stdout);
    try testing.expectStringEndsWith(try script(arena, "/z", .x86_64), "exec '/z' cc -target x86_64-linux-gnu \"$@\"\n");
}

test "environ_of puts the directory of the driver's gcc first on PATH, and keeps the rest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var parent: Environ.Map = .init(arena);
    try parent.put("HOME", "/home/a");
    const alone = try environ_of(arena, &parent, "/w/zig-cc/gcc");
    try testing.expectEqualStrings("/w/zig-cc", alone.get("PATH").?);
    try parent.put("PATH", "/usr/bin:/bin");
    const first = try environ_of(arena, &parent, "/w/zig-cc/gcc");
    try testing.expectEqualStrings("/w/zig-cc:/usr/bin:/bin", first.get("PATH").?);
    try testing.expectEqualStrings("/home/a", first.get("HOME").?);
    try testing.expectEqualStrings("/usr/bin:/bin", parent.get("PATH").?);
}

test "write puts the preprocessed C and the appended text in the proof's .i file" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var directory = testing.tmpDir(.{});
    defer directory.cleanup();
    const root = try directory.dir.realPathFileAlloc(testing.io, ".", arena);
    const c_path = try std.fs.path.join(arena, &.{ root, "p.c" });
    try directory.dir.writeFile(testing.io, .{ .sub_path = "p.c", .data = "int x = 7;\n" });
    var steps: cbmc_steps.Steps = .start(arena, testing.io, .{
        .preprocessor = try write_test_program(arena, testing.io, root),
        .c_path = c_path,
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .timeout_seconds = 60,
        .memory_mib = 512,
        .features = undefined,
    });
    const path = (try write(&steps, "int y;")) orelse return error.TestUnexpectedResult;
    try testing.expectEqualStrings(try std.fs.path.join(arena, &.{ root, "p.c.sapo_proof_a.i" }), path);
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 16));
    try testing.expectEqualStrings("int x = 7;\n\nint y;", text);
}
