//! `sapo zig-lib` (decision 63): writes the Zig library that the compile to LLVM IR reads. It is a
//! directory of links to Zig's own library, with one file of its own, `std/builtin.zig`.
//!
//! The IR gives the checks of the C, so the two compiles must hold the same code. Code can ask for
//! its backend, as `if (builtin.zig_backend == .stage2_llvm)`, and then the C would hold a branch
//! whose checks the IR lacks. Zig writes `builtin` itself, and takes the backend's name from
//! `std.builtin.CompilerBackend.stage2_llvm`. In the directory that name gives `.stage2_c`, so each
//! question gets the answer that the compile to C gets.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const testing = std.testing;

const exit_success = 0;
const exit_unusable = 2;

/// The most bytes of `std/builtin.zig` that the step reads.
const builtin_len_max = 1024 * 1024;

/// The line that starts the enum of the backends in Zig 0.16.0's `std/builtin.zig`.
const backend_line = "pub const CompilerBackend = enum(u64) {\n";

/// The backends by name. The type of each value is the enum itself, under another name, so a
/// comparison of `builtin.zig_backend` with `.stage2_llvm` still reads the enum.
const backend_names = blk: {
    var text: []const u8 = "pub const CompilerBackend = struct {\n";
    for (@typeInfo(std.builtin.CompilerBackend).@"enum".fields) |field| {
        const given = if (std.mem.eql(u8, field.name, "stage2_llvm")) "stage2_c" else field.name;
        text = text ++ "    pub const " ++ field.name ++ ": SapoCompilerBackend = ." ++ given ++ ";\n";
    }
    break :blk text ++ "};\n\npub const SapoCompilerBackend = enum(u64) {\n";
};

pub const usage =
    \\usage: sapo zig-lib --zig-lib=<directory> --output=<directory>
    \\
    \\Writes to --output the library that the compile of the proofs to LLVM IR reads: links to the
    \\Zig library --zig-lib, and a std/builtin.zig that gives the name of the C backend for the LLVM
    \\backend's (decision 63). add_proofs runs it.
    \\
    \\exit status: 0 when the directory is written, 2 when the step cannot read or write a file.
    \\
;

pub fn run(arena: Allocator, io: Io, errors: *Io.Writer, given: []const []const u8) !u8 {
    var library: ?[]const u8 = null;
    var output: ?[]const u8 = null;
    for (given) |argument| {
        if (std.mem.cutPrefix(u8, argument, "--zig-lib=")) |value| {
            library = value;
        } else if (std.mem.cutPrefix(u8, argument, "--output=")) |value| {
            output = value;
        } else library = "";
    }
    if (library == null or output == null or library.?.len == 0 or output.?.len == 0) {
        try errors.writeAll(usage);
        return exit_unusable;
    }
    write(arena, io, library.?, output.?) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoBackend => {
            try errors.print("sapo: {s}/std/builtin.zig is not the file of Zig 0.16.0: it has no line \"{s}\"\n", .{ library.?, std.mem.trimEnd(u8, backend_line, "\n") });
            return exit_unusable;
        },
        else => {
            try errors.print("sapo: cannot write a copy of the Zig library {s} to {s}: {s}\n", .{ library.?, output.?, @errorName(failure) });
            return exit_unusable;
        },
    };
    return exit_success;
}

fn write(arena: Allocator, io: Io, library: []const u8, output: []const u8) !void {
    const source = try Io.Dir.cwd().realPathFileAlloc(io, library, arena);
    const source_std = try std.fs.path.join(arena, &.{ source, "std" });
    const output_std = try std.fs.path.join(arena, &.{ output, "std" });
    const text = try Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ source_std, "builtin.zig" }), arena, .limited(builtin_len_max));
    const changed = try with_c_backend(arena, text);
    try Io.Dir.cwd().createDirPath(io, output_std);
    // A write to a link would change the file of the Zig library, so the file is new, and comes
    // before the links.
    try Io.Dir.cwd().writeFile(io, .{
        .sub_path = try std.fs.path.join(arena, &.{ output_std, "builtin.zig" }),
        .data = changed,
        .flags = .{ .exclusive = true },
    });
    try link_entries(arena, io, source, output, "std");
    try link_entries(arena, io, source_std, output_std, "builtin.zig");
}

/// Links each entry of the directory `source` in `output`, but the one named `left_out`.
fn link_entries(arena: Allocator, io: Io, source: []const u8, output: []const u8, left_out: []const u8) !void {
    var from = try Io.Dir.cwd().openDir(io, source, .{ .iterate = true });
    defer from.close(io);
    var to = try Io.Dir.cwd().openDir(io, output, .{});
    defer to.close(io);
    var entries = from.iterate();
    while (try entries.next(io)) |entry| {
        if (std.mem.eql(u8, entry.name, left_out)) continue;
        const target = try std.fs.path.join(arena, &.{ source, entry.name });
        try to.symLink(io, target, entry.name, .{ .is_directory = entry.kind == .directory });
    }
}

/// `text`, the `std/builtin.zig` of Zig 0.16.0, with the namespace of `backend_names`.
fn with_c_backend(arena: Allocator, text: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, text, backend_line) orelse return error.NoBackend;
    const rest = text[at + backend_line.len ..];
    if (std.mem.indexOf(u8, rest, backend_line) != null) return error.NoBackend;
    return std.mem.concat(arena, u8, &.{ text[0..at], backend_names, rest });
}

test "run links each entry of the library, and changes the name of one backend" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "lib/std/mem");
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/c.zig", .data = "c" });
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/std/mem/a.zig", .data = "a" });
    const original = "const x = 1;\n" ++ backend_line ++ "    stage2_llvm = 2,\n    stage2_c = 3,\n};\n";
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/std/builtin.zig", .data = original });
    const work = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const library = try std.mem.concat(arena, u8, &.{ "--zig-lib=", work, "/lib" });
    const output = try std.mem.concat(arena, u8, &.{ "--output=", work, "/out" });
    var buffer: [1024]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(0, try run(arena, io, &errors, &.{ library, output }));
    try testing.expectEqualStrings("", errors.buffered());
    try testing.expectEqualStrings("c", try tmp.dir.readFileAlloc(io, "out/c.zig", arena, .limited(64)));
    try testing.expectEqualStrings("a", try tmp.dir.readFileAlloc(io, "out/std/mem/a.zig", arena, .limited(64)));
    const text = try tmp.dir.readFileAlloc(io, "out/std/builtin.zig", arena, .limited(4096));
    try testing.expectStringStartsWith(text, "const x = 1;\npub const CompilerBackend = struct {\n");
    try testing.expect(std.mem.indexOf(u8, text, "    pub const stage2_llvm: SapoCompilerBackend = .stage2_c;\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "    pub const stage2_x86_64: SapoCompilerBackend = .stage2_x86_64;\n") != null);
    try testing.expectStringEndsWith(text, "};\n\npub const SapoCompilerBackend = enum(u64) {\n    stage2_llvm = 2,\n    stage2_c = 3,\n};\n");
    // The file of the library stays as it was, also when the output holds a link to it.
    try testing.expectEqualStrings(original, try tmp.dir.readFileAlloc(io, "lib/std/builtin.zig", arena, .limited(4096)));
    try tmp.dir.deleteFile(io, "out/std/builtin.zig");
    try tmp.dir.symLink(io, "../../lib/std/builtin.zig", "out/std/builtin.zig", .{});
    try testing.expectEqual(exit_unusable, try run(arena, io, &errors, &.{ library, output }));
    try testing.expectStringEndsWith(errors.buffered(), ": PathAlreadyExists\n");
    try testing.expectEqualStrings(original, try tmp.dir.readFileAlloc(io, "lib/std/builtin.zig", arena, .limited(4096)));
}

test "run refuses a library without the enum, one it cannot read, and wrong arguments" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "lib/std");
    try tmp.dir.writeFile(io, .{ .sub_path = "lib/std/builtin.zig", .data = "const x = 1;\n" });
    const work = try tmp.dir.realPathFileAlloc(io, ".", arena);
    const library = try std.mem.concat(arena, u8, &.{ "--zig-lib=", work, "/lib" });
    const output = try std.mem.concat(arena, u8, &.{ "--output=", work, "/out" });
    var buffer: [4096]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(exit_unusable, try run(arena, io, &errors, &.{ library, output }));
    try testing.expectStringEndsWith(errors.buffered(), "is not the file of Zig 0.16.0: it has no line \"pub const CompilerBackend = enum(u64) {\"\n");
    errors.end = 0;
    try testing.expectEqual(exit_unusable, try run(arena, io, &errors, &.{ try std.mem.concat(arena, u8, &.{ library, "/none" }), output }));
    try testing.expectStringEndsWith(errors.buffered(), ": FileNotFound\n");
    for ([_][]const []const u8{ &.{library}, &.{output}, &.{ library, output, "--other" }, &.{ "--zig-lib=", output } }) |given| {
        errors.end = 0;
        try testing.expectEqual(exit_unusable, try run(arena, io, &errors, given));
        try testing.expectEqualStrings(usage, errors.buffered());
    }
}

test "with_c_backend refuses a text that holds the enum twice" {
    try testing.expectError(error.NoBackend, with_c_backend(testing.allocator, backend_line ++ backend_line));
}
