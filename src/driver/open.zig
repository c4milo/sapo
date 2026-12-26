//! `sapo open` (decision 51): writes the copy of a module's folder that a proof reads with
//! `sapo.private`. Each `.zig` file of the copy ends with an accessor of its own declarations, and
//! the root file also ends with an index of the files. The build gives the step a copy of the
//! folder whose path changes with its contents, so the step runs again when a file changes.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const locate = @import("locate.zig");
const open_text = @import("open_text.zig");

const exit_success = 0;
const exit_unusable = 2;

/// The most files of a folder that the step copies, as many as the locator indexes.
const files_max = locate.index_files_max;

/// The longest file that the step copies, as long as a source file that the locator reads.
const file_len_max = locate.source_len_max;

/// The most bytes that the accessor and the index add to a file, beside a line for each file.
const added_len_max = 8192;

pub const usage =
    \\usage: sapo open --folder=<directory> --root=<file> --output=<directory>
    \\
    \\Copies the module folder --folder to --output. Each .zig file of the copy ends with an
    \\accessor of its own declarations, and the root file, --root inside the folder, also ends with
    \\an index of the .zig files. sapo.private reads a private declaration through them
    \\(decision 51). add_proofs runs it for each import of .private_imports.
    \\
    \\exit status: 0 when the copy is written, 2 when the step cannot read or write a file, or
    \\when two files give one path.
    \\
;

const Arguments = struct {
    folder: []const u8,
    root: []const u8,
    output: []const u8,
};

const ArgumentError = error{ UnknownArgument, MissingFolder, MissingRoot, MissingOutput, RootNotZig };

fn parse_arguments(given: []const []const u8) ArgumentError!Arguments {
    var folder: ?[]const u8 = null;
    var root: ?[]const u8 = null;
    var output: ?[]const u8 = null;
    for (given) |argument| {
        if (value_of(argument, "--folder=")) |value| {
            folder = value;
        } else if (value_of(argument, "--root=")) |value| {
            root = value;
        } else if (value_of(argument, "--output=")) |value| {
            output = value;
        } else return error.UnknownArgument;
    }
    const found_root = root orelse return error.MissingRoot;
    if (!std.mem.endsWith(u8, found_root, ".zig")) return error.RootNotZig;
    return .{
        .folder = folder orelse return error.MissingFolder,
        .root = found_root,
        .output = output orelse return error.MissingOutput,
    };
}

fn value_of(argument: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, argument, prefix)) return null;
    return argument[prefix.len..];
}

fn reason_of(failure: ArgumentError) []const u8 {
    return switch (failure) {
        error.UnknownArgument => "an argument is not one of --folder=, --root= and --output=",
        error.MissingFolder => "no --folder= names the module's folder",
        error.MissingRoot => "no --root= names the module's root file",
        error.MissingOutput => "no --output= names the folder of the copy",
        error.RootNotZig => "the --root= file does not end in .zig",
    };
}

/// Runs `sapo open` on `given`, the arguments after `open`, and returns the exit status.
pub fn run(arena: Allocator, io: Io, errors: *Io.Writer, given: []const []const u8) !u8 {
    const arguments = parse_arguments(given) catch |failure| {
        try errors.print("sapo: {s}\n\n{s}", .{ reason_of(failure), usage });
        return exit_unusable;
    };
    const paths = list_files(arena, io, arguments.folder) catch |failure| {
        try errors.print("sapo: cannot read the folder {s}: {s}\n", .{ arguments.folder, @errorName(failure) });
        return exit_unusable;
    };
    const indexed = try index_of(arena, errors, paths) orelse return exit_unusable;
    if (!contains(paths, arguments.root)) {
        try errors.print("sapo: the folder {s} holds no root file {s}\n", .{ arguments.folder, arguments.root });
        return exit_unusable;
    }
    for (paths) |path| {
        if (!try copy_file(arena, io, errors, arguments, path, indexed)) return exit_unusable;
    }
    return exit_success;
}

/// The path of each file under `folder`, with `/` between names. It leaves out the entries that
/// the locator leaves out: a hidden one, and a folder of built files or of fetched packages.
fn list_files(arena: Allocator, io: Io, folder: []const u8) ![]const []const u8 {
    var directory = try Io.Dir.cwd().openDir(io, folder, .{ .iterate = true });
    defer directory.close(io);
    var walker = try directory.walkSelectively(arena);
    defer walker.deinit();
    var paths: std.ArrayList([]const u8) = .empty;
    while (try walker.next(io)) |entry| {
        if (entry.basename.len == 0 or entry.basename[0] == '.') continue;
        if (entry.kind == .directory and !locate.is_skipped_directory(entry.basename)) try walker.enter(io, entry);
        if (entry.kind != .file) continue;
        if (paths.items.len == files_max) return error.TooManyFiles;
        const path = try arena.dupe(u8, entry.path);
        std.mem.replaceScalar(u8, path, std.fs.path.sep, '/');
        try paths.append(arena, path);
    }
    std.mem.sort([]const u8, paths.items, {}, less_than);
    return paths.items;
}

fn less_than(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

fn contains(paths: []const []const u8, wanted: []const u8) bool {
    for (paths) |path| {
        if (std.mem.eql(u8, path, wanted)) return true;
    }
    return false;
}

/// The `.zig` files that the index names, or null when two of them give one name, after the step
/// wrote why. A file whose path a Zig string would have to escape stays out of the index.
fn index_of(arena: Allocator, errors: *Io.Writer, paths: []const []const u8) !?[]const open_text.File {
    var files: std.ArrayList(open_text.File) = .empty;
    var by_name: std.StringHashMapUnmanaged([]const u8) = .empty;
    for (paths) |path| {
        if (!std.mem.endsWith(u8, path, ".zig") or !open_text.is_plain(path)) continue;
        const dotted = try open_text.dotted_of(arena, path);
        const found = try by_name.getOrPut(arena, dotted);
        if (found.found_existing) {
            try errors.print("sapo: the files {s} and {s} both give the path {s}\n", .{ found.value_ptr.*, path, dotted });
            return null;
        }
        found.value_ptr.* = path;
        try files.append(arena, .{ .path = path, .dotted = dotted });
    }
    return files.items;
}

/// Copies the file at `path` of the folder to the output. A `.zig` file gets its accessor, and the
/// root file the index too. Returns false when the step cannot, after it wrote why.
fn copy_file(arena: Allocator, io: Io, errors: *Io.Writer, arguments: Arguments, path: []const u8, files: []const open_text.File) !bool {
    const source = try std.fs.path.join(arena, &.{ arguments.folder, path });
    const text = Io.Dir.cwd().readFileAlloc(io, source, arena, .limited(file_len_max)) catch |failure| {
        try errors.print("sapo: cannot read {s}: {s}\n", .{ source, @errorName(failure) });
        return false;
    };
    const destination = try std.fs.path.join(arena, &.{ arguments.output, path });
    if (std.fs.path.dirname(destination)) |parent| try Io.Dir.cwd().createDirPath(io, parent);
    const is_zig = std.mem.endsWith(u8, path, ".zig") and open_text.is_plain(path);
    if (!is_zig) {
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = destination, .data = text });
        return true;
    }
    if (std.mem.indexOf(u8, text, open_text.name_prefix) != null) {
        try errors.print("sapo: {s} holds a name that starts with {s}, which sapo's copy declares\n", .{ path, open_text.name_prefix });
        return false;
    }
    const is_root = std.mem.eql(u8, path, arguments.root);
    const capacity = text.len + added_len_max + if (is_root) files.len * (2 * path_line_len_max) else 0;
    var output: Io.Writer.Allocating = try .initCapacity(arena, capacity);
    try output.writer.writeAll(text);
    try open_text.write_accessor(&output.writer, path);
    if (is_root) try open_text.write_index(&output.writer, arguments.root, files);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = destination, .data = output.written() });
    return true;
}

/// The bytes of a line of the index, beside the file's two names.
const path_line_len_max = 64;

const testing = std.testing;

test "parse_arguments takes the three paths and refuses a root that is not Zig" {
    const parsed = try parse_arguments(&.{ "--folder=in", "--root=text.zig", "--output=out" });
    try testing.expectEqualStrings("in", parsed.folder);
    try testing.expectEqualStrings("text.zig", parsed.root);
    try testing.expectEqualStrings("out", parsed.output);
    try testing.expectError(error.RootNotZig, parse_arguments(&.{ "--folder=in", "--root=text", "--output=out" }));
    try testing.expectError(error.MissingOutput, parse_arguments(&.{ "--folder=in", "--root=text.zig" }));
    try testing.expectError(error.UnknownArgument, parse_arguments(&.{"--copy=in"}));
}

test "index_of refuses two files that give one path" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var buffer: [256]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    const refused = try index_of(arena.allocator(), &errors, &.{ "text.word.zig", "text/word.zig" });
    try testing.expectEqual(null, refused);
    try testing.expectEqualStrings("sapo: the files text.word.zig and text/word.zig both give the path text.word\n", errors.buffered());
}

test "index_of names each .zig file and leaves out the others" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var buffer: [256]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    const files = (try index_of(arena.allocator(), &errors, &.{ "notes.txt", "text.zig", "text/word.zig" })).?;
    try testing.expectEqual(2, files.len);
    try testing.expectEqualStrings("text", files[0].dotted);
    try testing.expectEqualStrings("text.word", files[1].dotted);
}

test "run copies each file, adds the accessor to each .zig file and the index to the root" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "in/text");
    try tmp.dir.writeFile(io, .{ .sub_path = "in/text.zig", .data = "fn hidden() void {}\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "in/text/word.zig", .data = "const limit = 3;\n" });
    try tmp.dir.writeFile(io, .{ .sub_path = "in/table.txt", .data = "kept" });
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena.allocator());
    const folder = try std.fmt.allocPrint(arena.allocator(), "--folder={s}/in", .{base});
    const output = try std.fmt.allocPrint(arena.allocator(), "--output={s}/out", .{base});
    var buffer: [512]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(exit_success, try run(arena.allocator(), io, &errors, &.{ folder, "--root=text.zig", output }));
    const root = try tmp.dir.readFileAlloc(io, "out/text.zig", arena.allocator(), .limited(1 << 16));
    try testing.expect(std.mem.startsWith(u8, root, "fn hidden() void {}\n"));
    try testing.expect(std.mem.indexOf(u8, root, "pub const @\"text.word\" = @import(\"text/word.zig\");") != null);
    const word = try tmp.dir.readFileAlloc(io, "out/text/word.zig", arena.allocator(), .limited(1 << 16));
    try testing.expect(std.mem.indexOf(u8, word, "pub fn sapo_private_declaration") != null);
    try testing.expect(std.mem.indexOf(u8, word, "sapo_private_files") == null);
    const table = try tmp.dir.readFileAlloc(io, "out/table.txt", arena.allocator(), .limited(1 << 16));
    try testing.expectEqualStrings("kept", table);
}

test "run refuses a file that already holds a name of sapo's copy" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.createDirPath(io, "in");
    try tmp.dir.writeFile(io, .{ .sub_path = "in/text.zig", .data = "const sapo_private_files = 1;\n" });
    const base = try tmp.dir.realPathFileAlloc(io, ".", arena.allocator());
    const folder = try std.fmt.allocPrint(arena.allocator(), "--folder={s}/in", .{base});
    const output = try std.fmt.allocPrint(arena.allocator(), "--output={s}/out", .{base});
    var buffer: [512]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(exit_unusable, try run(arena.allocator(), io, &errors, &.{ folder, "--root=text.zig", output }));
    try testing.expectEqualStrings("sapo: text.zig holds a name that starts with sapo_private, which sapo's copy declares\n", errors.buffered());
}
