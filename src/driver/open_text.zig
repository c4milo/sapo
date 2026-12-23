//! The Zig text that `sapo open` adds to the copy of a module (decision 51). Each `.zig` file of the
//! copy gets an accessor of its own declarations, and the root file gets an index of the files.
//! The text goes after the file's own text, so each line of the file keeps its number.

const std = @import("std");
const Io = std.Io;

/// The prefix of each name that the text declares. `sapo open` refuses a file that already holds a
/// name with it.
pub const name_prefix = "sapo_private";

/// Writes the accessor that each `.zig` file of the copy gets. `file` is the file's path inside the
/// module, which the refusals name. The accessor walks the part of a path after the file's name,
/// from `start`, through containers that this file declares: Zig lets only this file read their
/// private declarations. Its refusals name the whole path.
pub fn write_accessor(writer: *Io.Writer, file: []const u8) Io.Writer.Error!void {
    try writer.writeAll(
        \\
        \\// Sapo (decision 51): only the copy of this module that a proof build of Sapo makes holds
        \\// the declarations below. They give `sapo.private` the declarations of this file. Each
        \\// parameter and local starts with `sapo_private`, so that it shadows no declaration.
        \\pub fn sapo_private_declaration(comptime sapo_private_path: []const u8, comptime sapo_private_start: usize) type {
        \\    const sapo_private_file = "
    );
    try writer.writeAll(file);
    try writer.writeAll(
        \\";
        \\    comptime var sapo_private_container: type = @This();
        \\    comptime var sapo_private_rest: []const u8 = sapo_private_path[sapo_private_start..];
        \\    inline while (comptime @import("std").mem.indexOfScalar(u8, sapo_private_rest, '.')) |sapo_private_dot| {
        \\        const sapo_private_part = sapo_private_rest[0..sapo_private_dot];
        \\        sapo_private_check(sapo_private_container, sapo_private_part, sapo_private_file, sapo_private_path);
        \\        const sapo_private_inner = @field(sapo_private_container, sapo_private_part);
        \\        if (@TypeOf(sapo_private_inner) != type) @compileError("sapo: the path " ++ sapo_private_path ++ " goes on past " ++ sapo_private_part ++ " of " ++ sapo_private_file ++ ", which is not a type");
        \\        sapo_private_container = sapo_private_inner;
        \\        sapo_private_rest = sapo_private_rest[sapo_private_dot + 1 ..];
        \\    }
        \\    sapo_private_check(sapo_private_container, sapo_private_rest, sapo_private_file, sapo_private_path);
        \\    const sapo_private_found_container = sapo_private_container;
        \\    const sapo_private_found_name = sapo_private_rest;
        \\    return struct {
        \\        pub const sapo_private_value = @field(sapo_private_found_container, sapo_private_found_name);
        \\    };
        \\}
        \\
        \\fn sapo_private_check(comptime sapo_private_container: type, comptime sapo_private_name: []const u8, comptime sapo_private_file: []const u8, comptime sapo_private_path: []const u8) void {
        \\    switch (@typeInfo(sapo_private_container)) {
        \\        .@"struct", .@"enum", .@"union", .@"opaque" => {},
        \\        else => @compileError("sapo: the path " ++ sapo_private_path ++ " looks for " ++ sapo_private_name ++ " in " ++ @typeName(sapo_private_container) ++ " of " ++ sapo_private_file ++ ", which holds no declarations"),
        \\    }
        \\    if (!@hasDecl(sapo_private_container, sapo_private_name)) @compileError("sapo: " ++ sapo_private_file ++ " has no declaration " ++ sapo_private_name ++ " on the path " ++ sapo_private_path ++ " that it can read");
        \\}
        \\
    );
}

/// One `.zig` file of the module's folder: its path inside the folder, with `/` between names,
/// and the name that a path gives it: a `.` for each `/` and no `.zig`.
pub const File = struct {
    path: []const u8,
    dotted: []const u8,
};

/// Writes the index of the files and the entry that `sapo.private` calls, which the root file
/// gets after its accessor. `root` is the root file's path inside the folder.
pub fn write_index(writer: *Io.Writer, root: []const u8, files: []const File) Io.Writer.Error!void {
    try writer.writeAll(
        \\
        \\// Sapo (decision 51): each `.zig` file of the folder of this root, by its path from the
        \\// folder, with a `.` for each `/` and no `.zig`.
        \\pub const sapo_private_files = struct {
        \\
    );
    for (files) |file| {
        try writer.print("    pub const @\"{s}\" = @import(\"{s}\");\n", .{ file.dotted, file.path });
    }
    try writer.writeAll(
        \\};
        \\
        \\// Sapo (decision 51): the declaration that a path names: the longest name of a file of
        \\// `sapo_private_files` that starts the path, then the declaration of that file.
        \\pub fn sapo_private(comptime sapo_private_path: []const u8) type {
        \\    comptime var sapo_private_file_name: []const u8 = "";
        \\    inline for (comptime @typeInfo(sapo_private_files).@"struct".decls) |sapo_private_declaration_info| {
        \\        const sapo_private_name = sapo_private_declaration_info.name;
        \\        const sapo_private_starts = comptime sapo_private_path.len > sapo_private_name.len + 1 and
        \\            @import("std").mem.startsWith(u8, sapo_private_path, sapo_private_name) and
        \\            sapo_private_path[sapo_private_name.len] == '.';
        \\        if (sapo_private_starts and sapo_private_name.len > sapo_private_file_name.len) sapo_private_file_name = sapo_private_name;
        \\    }
        \\    if (sapo_private_file_name.len == 0) @compileError("sapo: no .zig file in the folder of
    );
    try writer.print(" {s} starts the path \" ++ sapo_private_path);\n", .{root});
    try writer.writeAll(
        \\    const sapo_private_file = @field(sapo_private_files, sapo_private_file_name);
        \\    return sapo_private_file.sapo_private_declaration(sapo_private_path, sapo_private_file_name.len + 1);
        \\}
        \\
    );
}

/// The name that a path gives the file at `path`, a path with `/` between names that ends in
/// `.zig`.
pub fn dotted_of(arena: std.mem.Allocator, path: []const u8) std.mem.Allocator.Error![]const u8 {
    std.debug.assert(std.mem.endsWith(u8, path, ".zig"));
    const dotted = try arena.dupe(u8, path[0 .. path.len - ".zig".len]);
    std.mem.replaceScalar(u8, dotted, '/', '.');
    return dotted;
}

/// Whether the index can name the file at `path`: each byte is printable, and none is `"` or
/// `\`, which a string of Zig would have to escape.
pub fn is_plain(path: []const u8) bool {
    for (path) |byte| {
        if (byte < ' ' or byte > '~' or byte == '"' or byte == '\\') return false;
    }
    return true;
}

test "dotted_of writes a . for each / and drops .zig" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("message.message_scan", try dotted_of(arena.allocator(), "message/message_scan.zig"));
    try std.testing.expectEqualStrings("text", try dotted_of(arena.allocator(), "text.zig"));
}

test "is_plain refuses a quote, a backslash and a control byte" {
    try std.testing.expect(is_plain("message/message_scan.zig"));
    try std.testing.expect(!is_plain("say\"hi.zig"));
    try std.testing.expect(!is_plain("back\\slash.zig"));
    try std.testing.expect(!is_plain("tab\t.zig"));
}

test "write_index names each file and the root in the refusal" {
    var buffer: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try write_index(&writer, "text.zig", &.{
        .{ .path = "text.zig", .dotted = "text" },
        .{ .path = "text/word.zig", .dotted = "text.word" },
    });
    const written = writer.buffered();
    try std.testing.expect(std.mem.indexOf(u8, written, "pub const @\"text.word\" = @import(\"text/word.zig\");\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "pub const @\"text\" = @import(\"text.zig\");\n") != null);
    try std.testing.expect(std.mem.indexOf(u8, written, "in the folder of text.zig starts the path \" ++ sapo_private_path);\n") != null);
}

test "write_accessor names its file in the refusals" {
    var buffer: [4096]u8 = undefined;
    var writer: Io.Writer = .fixed(&buffer);
    try write_accessor(&writer, "text/word.zig");
    try std.testing.expect(std.mem.indexOf(u8, writer.buffered(), "const sapo_private_file = \"text/word.zig\";\n") != null);
}

/// The source of a file that declares each identifier of `added`, and then holds `added`: the
/// worst file for the added text, whose names it could shadow. It leaves out the primitives, and
/// the names with `name_prefix`, which `sapo open` refuses in a file.
fn shadowed_source(arena: std.mem.Allocator, added: [:0]const u8) std.mem.Allocator.Error![:0]const u8 {
    var source: std.ArrayList(u8) = .empty;
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    var tokenizer: std.zig.Tokenizer = .init(added);
    while (true) {
        const token = tokenizer.next();
        if (token.tag == .eof) break;
        if (token.tag != .identifier) continue;
        const name = added[token.loc.start..token.loc.end];
        if (std.zig.primitives.isPrimitive(name) or std.mem.startsWith(u8, name, name_prefix)) continue;
        if (declared.contains(name)) continue;
        try declared.put(arena, name, {});
        try source.print(arena, "const {s} = 0;\n", .{name});
    }
    try source.appendSlice(arena, added);
    return source.toOwnedSliceSentinel(arena, 0);
}

test "the added text declares no parameter or local that a declaration of the file shadows" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var added: Io.Writer.Allocating = .init(arena);
    try write_accessor(&added.writer, "text.zig");
    try write_index(&added.writer, "text.zig", &.{.{ .path = "text.zig", .dotted = "text" }});
    const source = try shadowed_source(arena, try arena.dupeZ(u8, added.written()));
    var tree = try std.zig.Ast.parse(std.testing.allocator, source, .zig);
    defer tree.deinit(std.testing.allocator);
    try std.testing.expectEqual(0, tree.errors.len);
    var zir = try std.zig.AstGen.generate(std.testing.allocator, tree);
    defer zir.deinit(std.testing.allocator);
    try std.testing.expect(!zir.hasCompileErrors());
}
