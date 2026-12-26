//! Finds the Zig function behind a name in the C that the Zig C backend writes (decision 5).
//!
//! The C backend names a function by its fully qualified name, with each `.` written as `_`, and
//! appends `__<index>`. A fully qualified name starts with the path of the file inside its module,
//! as in `unicode.utf8.encoding.decode`. An inline block's comment `/* inline:<name> */` gives the
//! same name with its dots. The locator indexes the `.zig` files under each module root, takes the
//! longest file path that starts the name, and walks the declarations of that file to the function.

const std = @import("std");
const Io = std.Io;
const Ast = std.zig.Ast;
const Allocator = std.mem.Allocator;
const locate_cut = @import("locate_cut.zig");

/// The most `.zig` files that the locator indexes.
pub const index_files_max = 50_000;
/// The longest source file the locator reads.
pub const source_len_max = 16 * 1024 * 1024;
/// The deepest chain of declarations the locator follows inside one file.
pub const declaration_depth_max = 16;

/// A Zig function: where it is, and the tokens of its file, to check a statement against it.
pub const Function = struct {
    /// The function's name, without its containers.
    name: []const u8,
    path: []const u8,
    /// The line of the declaration's first token, counted from 1. The C backend counts the
    /// lines of a function's statements from this line.
    decl_line: u32,
    /// The line of the declaration's last token.
    last_line: u32,
    source: *const Source,
    /// The function's declaration in the tree of `source`.
    node: Ast.Node.Index,
    /// The path of its file inside its module, with dots, then the names of its containers and
    /// its own name, as `sapo.stub_private` takes it (decision 49).
    qualified: []const u8 = "",

    /// The line of a statement that the C backend marks `/* file:<relative_line>:<column> */`.
    pub fn absolute_line(function: Function, relative_line: u32) u32 {
        return function.decl_line + relative_line -| 1;
    }

    /// The names of the parameters that the C keeps, in order: each one but a `comptime` one. The
    /// C backend names them `a0`, `a1` and on. It also drops a parameter of a type with no bits,
    /// so the driver maps a name to a C parameter only when the two counts agree.
    pub fn parameter_names(function: Function, arena: Allocator) Allocator.Error![]const []const u8 {
        const tree = &function.source.tree;
        var buffer: [1]Ast.Node.Index = undefined;
        const proto = tree.fullFnProto(&buffer, function.node) orelse return &.{};
        var names: std.ArrayList([]const u8) = .empty;
        var parameters = proto.iterate(tree);
        while (parameters.next()) |parameter| {
            if (parameter.comptime_noalias) |token| {
                if (tree.tokenTag(token) == .keyword_comptime) continue;
            }
            const token = parameter.name_token orelse continue;
            try names.append(arena, tree.tokenSlice(token));
        }
        return names.items;
    }

    /// Whether a statement at `line` and `column` can belong to this function: the line is inside
    /// the declaration, and a token starts at that column.
    pub fn fits(function: Function, line: u32, column: u32) bool {
        if (line < function.decl_line or line > function.last_line) return false;
        return function.source.token_starts.contains(token_key(line, column));
    }
};

/// A Zig file and its path inside a module, with dots. A file under two roots has an entry for each.
const File = struct { path: []const u8, dotted: []const u8 };

/// A parsed Zig file and the start of each of its tokens.
pub const Source = struct {
    path: []const u8,
    tree: Ast,
    token_starts: std.AutoHashMapUnmanaged(u64, void),
};

fn token_key(line: u32, column: u32) u64 {
    return @as(u64, line) << 32 | column;
}

pub const Locator = struct {
    arena: Allocator,
    io: Io,
    /// Each file's path inside its module, written as the C backend writes a name, to the paths
    /// of the files with that key. Two modules can hold a file with the same key.
    files: std.StringHashMapUnmanaged(std.ArrayList(File)) = .empty,
    sources: std.StringHashMapUnmanaged(?*Source) = .empty,
    functions: std.StringHashMapUnmanaged(?Function) = .empty,
    /// The directory of Zig's standard library. The report passes over its calls to find the
    /// caller of `sapo.allocator` (decision 26).
    library: []const u8 = "",
    /// The fully qualified names of the functions of the LLVM IR, for a name that the C cuts.
    full_names: []const locate_cut.FullName = &.{},

    /// Indexes the `.zig` files and the links to them under each directory of `roots`: that of each
    /// module's root file. It enters no linked directory, since two of them can form a cycle.
    pub fn init(arena: Allocator, io: Io, roots: []const []const u8) !Locator {
        var locator: Locator = .{ .arena = arena, .io = io };
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        var indexed: usize = 0;
        for (roots) |root| {
            if (seen.contains(root)) continue;
            try seen.put(arena, root, {});
            indexed += try locator.index_root(root, index_files_max - indexed);
        }
        return locator;
    }

    fn index_root(locator: *Locator, root: []const u8, files_max: usize) !usize {
        var directory = Io.Dir.cwd().openDir(locator.io, root, .{ .iterate = true }) catch return 0;
        defer directory.close(locator.io);
        var walker = try directory.walkSelectively(locator.arena);
        defer walker.deinit();
        var indexed: usize = 0;
        while (walker.next(locator.io) catch null) |entry| {
            if (entry.basename.len == 0 or entry.basename[0] == '.') continue;
            if (entry.kind == .directory and !is_skipped_directory(entry.basename)) {
                try walker.enter(locator.io, entry);
            }
            if ((entry.kind != .file and entry.kind != .sym_link) or !std.mem.endsWith(u8, entry.basename, ".zig")) continue;
            if (indexed == files_max) return indexed;
            try locator.add_file(entry.path, try std.fs.path.join(locator.arena, &.{ root, entry.path }));
            indexed += 1;
        }
        return indexed;
    }

    fn add_file(locator: *Locator, relative: []const u8, path: []const u8) !void {
        const stem = relative[0 .. relative.len - ".zig".len];
        const dotted = try locator.arena.dupe(u8, stem);
        for (dotted) |*byte| {
            if (byte.* == std.fs.path.sep) byte.* = '.';
        }
        const key = try c_ident(locator.arena, dotted);
        const result = try locator.files.getOrPut(locator.arena, key);
        if (!result.found_existing) result.value_ptr.* = .empty;
        try result.value_ptr.append(locator.arena, .{ .path = path, .dotted = dotted });
    }

    /// The Zig function of the C function `c_name`, such as `unicode_utf8_encoding_decode__1234`.
    pub fn of_c_name(locator: *Locator, c_name: []const u8) !?Function {
        return locator.of_name(c_name, locate_cut.is_cut(locator, c_name));
    }

    /// The function a fully qualified name names, such as `unicode.utf8.encoding.encode`.
    pub fn of_fqn(locator: *Locator, fqn: []const u8) Allocator.Error!?Function {
        return locator.of_name(try c_ident(locator.arena, fqn), false);
    }

    /// The locator keeps a copy of `name`, since the report reads names from the arena of a run,
    /// which the driver frees after the proof.
    fn of_name(locator: *Locator, name: []const u8, is_cut: bool) !?Function {
        if (locator.functions.get(name)) |known| return known;
        const function = if (is_cut) try locate_cut.function_of(locator, name) else try locator.resolve(strip_generic(strip_index(name)));
        try locator.functions.put(locator.arena, try locator.arena.dupe(u8, name), function);
        return function;
    }

    fn resolve(locator: *Locator, name: []const u8) !?Function {
        var end = name.len;
        while (std.mem.lastIndexOfScalar(u8, name[0..end], '_')) |split| : (end = split) {
            const files = locator.files.get(name[0..split]) orelse continue;
            for (files.items) |file| {
                if (try locator.resolve_in_file(file, name[split + 1 ..])) |function| return function;
            }
        }
        return null;
    }

    fn resolve_in_file(locator: *Locator, file: File, declarations: []const u8) !?Function {
        const source = try locator.source_of(file.path) orelse return null;
        const tree = &source.tree;
        var containers: std.ArrayList(Ast.Node.Index) = .empty;
        var qualified: std.ArrayList(u8) = .empty;
        try qualified.appendSlice(locator.arena, file.dotted);
        var rest = declarations;
        var depth: usize = 0;
        while (depth < declaration_depth_max) : (depth += 1) {
            const member = try best_member(locator.arena, tree, if (depth == 0) null else containers.items, rest) orelse return null;
            try qualified.print(locator.arena, ".{s}", .{member.name});
            if (rest.len == member.ident_len) {
                var function = function_of(source, member.node, member.name) orelse return null;
                function.qualified = qualified.items;
                return function;
            }
            rest = skip_arguments(rest[member.ident_len + 1 ..]);
            containers.clearRetainingCapacity();
            try direct_containers(locator.arena, tree, member.node, &containers);
        }
        return null;
    }

    /// The line of the declaration that `names` gives in the file `path`, such as `proofs` and
    /// then `proof_a`: a function or a constant, each one after the first inside the one before it.
    pub fn declaration_line(locator: *Locator, path: []const u8, names: []const []const u8) !?u32 {
        const source = try locator.source_of(path) orelse return null;
        const tree = &source.tree;
        var containers: std.ArrayList(Ast.Node.Index) = .empty;
        var node: ?Ast.Node.Index = null;
        for (names) |name| {
            const ident = try c_ident(locator.arena, name);
            const member = try best_member(locator.arena, tree, if (node == null) null else containers.items, ident) orelse return null;
            if (member.ident_len != ident.len) return null;
            node = member.node;
            containers.clearRetainingCapacity();
            try direct_containers(locator.arena, tree, member.node, &containers);
        }
        return @intCast(tree.tokenLocation(0, tree.firstToken(node orelse return null)).line + 1);
    }

    pub fn source_of(locator: *Locator, path: []const u8) !?*Source {
        if (locator.sources.get(path)) |known| return known;
        const source = try load_source(locator.arena, locator.io, path);
        try locator.sources.put(locator.arena, path, source);
        return source;
    }
};

/// Whether a walk of a module's folder passes over the folder `basename`: one of built files or of
/// fetched packages. `sapo open` passes over the same folders (decision 51).
pub fn is_skipped_directory(basename: []const u8) bool {
    const skipped = [_][]const u8{ "zig-cache", "zig-out", "zig-pkg", "node_modules" };
    for (skipped) |name| {
        if (std.mem.eql(u8, basename, name)) return true;
    }
    return false;
}

fn load_source(arena: Allocator, io: Io, path: []const u8) !?*Source {
    const text = Io.Dir.cwd().readFileAllocOptions(io, path, arena, .limited(source_len_max), .of(u8), 0) catch return null;
    const tree = try Ast.parse(arena, text, .zig);
    const source = try arena.create(Source);
    source.* = .{ .path = path, .tree = tree, .token_starts = .empty };
    var line: u32 = 1;
    var line_start: usize = 0;
    var scanned: usize = 0;
    for (tree.tokens.items(.start)) |start| {
        while (scanned < start) : (scanned += 1) {
            if (text[scanned] == '\n') {
                line += 1;
                line_start = scanned + 1;
            }
        }
        const column: u32 = @intCast(start - line_start + 1);
        try source.token_starts.put(arena, token_key(line, column), {});
    }
    return source;
}

const Member = struct { node: Ast.Node.Index, name: []const u8, ident_len: usize };

/// The member of `containers`, or of the file's root when null, whose name starts `rest` and is
/// the longest such name.
fn best_member(arena: Allocator, tree: *const Ast, containers: ?[]const Ast.Node.Index, rest: []const u8) !?Member {
    var best: ?Member = null;
    if (containers) |nodes| {
        for (nodes) |container| {
            var buffer: [2]Ast.Node.Index = undefined;
            const full = tree.fullContainerDecl(&buffer, container) orelse continue;
            best = try better_member(arena, tree, full.ast.members, rest, best);
        }
    } else {
        best = try better_member(arena, tree, tree.rootDecls(), rest, best);
    }
    return best;
}

fn better_member(arena: Allocator, tree: *const Ast, members: []const Ast.Node.Index, rest: []const u8, best: ?Member) !?Member {
    var chosen = best;
    for (members) |member| {
        const name = member_name(tree, member) orelse continue;
        const ident = try c_ident(arena, name);
        if (!std.mem.startsWith(u8, rest, ident)) continue;
        if (rest.len != ident.len and rest[ident.len] != '_') continue;
        if (chosen != null and chosen.?.ident_len >= ident.len) continue;
        chosen = .{ .node = member, .name = name, .ident_len = ident.len };
    }
    return chosen;
}

fn member_name(tree: *const Ast, member: Ast.Node.Index) ?[]const u8 {
    const token = switch (tree.nodeTag(member)) {
        .fn_decl => blk: {
            var buffer: [1]Ast.Node.Index = undefined;
            const proto = tree.fullFnProto(&buffer, member) orelse return null;
            break :blk proto.name_token orelse return null;
        },
        .simple_var_decl, .aligned_var_decl, .global_var_decl, .local_var_decl => blk: {
            const declaration = tree.fullVarDecl(member) orelse return null;
            break :blk declaration.ast.mut_token + 1;
        },
        else => return null,
    };
    const name = tree.tokenSlice(token);
    if (std.mem.startsWith(u8, name, "@\"") and name.len >= 3) return name[2 .. name.len - 1];
    return name;
}

fn function_of(source: *const Source, node: Ast.Node.Index, name: []const u8) ?Function {
    const tree = &source.tree;
    if (tree.nodeTag(node) != .fn_decl) return null;
    return .{
        .name = name,
        .path = source.path,
        .decl_line = @intCast(tree.tokenLocation(0, tree.firstToken(node)).line + 1),
        .last_line = @intCast(tree.tokenLocation(0, tree.lastToken(node)).line + 1),
        .source = source,
        .node = node,
    };
}

/// The container declarations inside `node` that no other container inside `node` holds: the
/// struct a generic function returns, or the struct a constant names.
fn direct_containers(arena: Allocator, tree: *const Ast, node: Ast.Node.Index, found: *std.ArrayList(Ast.Node.Index)) !void {
    const first = tree.firstToken(node);
    const last = tree.lastToken(node);
    var all: std.ArrayList(Ast.Node.Index) = .empty;
    for (0..tree.nodes.len) |raw| {
        const candidate: Ast.Node.Index = @enumFromInt(raw);
        if (candidate == node) continue;
        var buffer: [2]Ast.Node.Index = undefined;
        if (tree.fullContainerDecl(&buffer, candidate) == null) continue;
        if (tree.firstToken(candidate) < first or tree.lastToken(candidate) > last) continue;
        try all.append(arena, candidate);
    }
    for (all.items) |candidate| {
        if (!is_held_by_another(tree, candidate, all.items)) try found.append(arena, candidate);
    }
}

fn is_held_by_another(tree: *const Ast, candidate: Ast.Node.Index, all: []const Ast.Node.Index) bool {
    const first = tree.firstToken(candidate);
    const last = tree.lastToken(candidate);
    for (all) |other| {
        if (other == candidate) continue;
        if (tree.firstToken(other) <= first and tree.lastToken(other) >= last) return true;
    }
    return false;
}

/// `rest` past a generic function's argument list, `_28...29_`, that the C backend writes for
/// `(...)` in a type's name; `rest` itself when it starts with no argument list. The caller
/// already took the `_` before the list.
fn skip_arguments(rest: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, rest, "28")) return rest;
    var depth: usize = 1;
    var index: usize = 2;
    while (index + 3 <= rest.len) : (index += 1) {
        if (std.mem.startsWith(u8, rest[index..], "_28")) depth += 1;
        if (std.mem.startsWith(u8, rest[index..], "_29")) {
            depth -= 1;
            if (depth == 0) {
                const after = rest[index + 3 ..];
                return if (std.mem.startsWith(u8, after, "_")) after[1..] else after;
            }
        }
    }
    return rest;
}

/// `name` without the `__<index>` that the C backend appends.
pub fn strip_index(name: []const u8) []const u8 {
    const split = std.mem.lastIndexOf(u8, name, "__") orelse return name;
    const digits = name[split + 2 ..];
    if (digits.len == 0) return name;
    for (digits) |digit| {
        if (!std.ascii.isDigit(digit)) return name;
    }
    return name[0..split];
}

/// `name` without the `__anon_<index>` of a generic function's instance.
pub fn strip_generic(name: []const u8) []const u8 {
    const split = std.mem.lastIndexOf(u8, name, "__anon_") orelse return name;
    return name[0..split];
}

/// `text` as the C backend writes a fully qualified name: letters and `_` stay, `.` and ` `
/// become `_`, a digit stays except at the start, and each other byte becomes `_` and two
/// hexadecimal digits.
pub fn c_ident(arena: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (text, 0..) |byte, index| {
        switch (byte) {
            'a'...'z', 'A'...'Z', '_' => try out.append(arena, byte),
            '.', ' ' => try out.append(arena, '_'),
            '0'...'9' => if (index == 0) try out.print(arena, "_{x:0>2}", .{byte}) else try out.append(arena, byte),
            else => try out.print(arena, "_{x:0>2}", .{byte}),
        }
    }
    return out.items;
}

// Tests.

const testing = std.testing;

test "c_ident writes a name as the C backend writes it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("unicode_utf8_encoding_decode", try c_ident(arena, "unicode.utf8.encoding.decode"));
    try testing.expectEqualStrings("array_list_Aligned_28u8_2cnull_29_append", try c_ident(arena, "array_list.Aligned(u8,null).append"));
    try testing.expectEqualStrings("_37z", try c_ident(arena, "7z"));
}

test "strip_index and strip_generic take off what the C backend appends" {
    try testing.expectEqualStrings("basic_twice", strip_index("basic_twice__932"));
    try testing.expectEqualStrings("basic_fail__anon_1068", strip_index("basic_fail__anon_1068__964"));
    try testing.expectEqualStrings("basic_fail", strip_generic("basic_fail__anon_1068"));
    try testing.expectEqualStrings("basic_x__y", strip_index("basic_x__y"));
}

test "skip_arguments steps over a generic function's argument list" {
    try testing.expectEqualStrings("append", skip_arguments("28u8_2cnull_29_append"));
    try testing.expectEqualStrings("put", skip_arguments("28u32_2cAuto_28u32_29_29_put"));
    try testing.expectEqualStrings("append", skip_arguments("append"));
}

test "the locator finds a function, a method and a generic type's method, with their lines" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "unicode");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "unicode/codec.zig", .data =
        \\const std = @import("std");
        \\
        \\/// Doc comment.
        \\pub fn decode(
        \\    octets: []const u8,
        \\) u21 {
        \\    return octets[0];
        \\}
        \\
        \\pub const Validator = struct {
        \\    needed: u2 = 0,
        \\    pub fn accept(self: *Validator, octet: u8) bool {
        \\        _ = self;
        \\        return octet < 0x80;
        \\    }
        \\};
        \\
        \\fn scale(comptime factor: u8, value: u32, noalias out: *u32) void {
        \\    out.* = value * factor;
        \\}
        \\
        \\pub fn Queue(comptime T: type) type {
        \\    return struct {
        \\        items: []T,
        \\        pub fn push_back(self: *@This()) void {
        \\            _ = self;
        \\        }
        \\    };
        \\}
        \\
    });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var locator: Locator = try .init(arena, testing.io, &.{root});

    const decode = (try locator.of_c_name("unicode_codec_decode__812")).?;
    try testing.expectEqualStrings("decode", decode.name);
    try testing.expectEqual(4, decode.decl_line);
    try testing.expectEqual(8, decode.last_line);
    try testing.expect(decode.fits(decode.absolute_line(4), 5));
    try testing.expect(!decode.fits(decode.absolute_line(4), 6));

    const accept = (try locator.of_fqn("unicode.codec.Validator.accept")).?;
    try testing.expectEqual(12, accept.decl_line);
    try testing.expectEqualStrings("unicode.codec.Validator.accept", accept.qualified);
    try testing.expectEqualStrings("unicode.codec.decode", decode.qualified);

    const push_back = (try locator.of_c_name("unicode_codec_Queue_28u8_29_push_back__77")).?;
    try testing.expectEqual(25, push_back.decl_line);

    // The locator keeps its own copy of a name: the report reads names from a run's arena, which
    // the driver frees after each proof.
    var name_buffer = "unicode_codec_decode__813".*;
    _ = try locator.of_c_name(&name_buffer);
    const count = locator.functions.count();
    @memcpy(&name_buffer, "unicode_codec_decode__999");
    _ = try locator.of_c_name("unicode_codec_decode__813");
    try testing.expectEqual(count, locator.functions.count());

    const decode_names = try decode.parameter_names(arena);
    try testing.expectEqual(1, decode_names.len);
    try testing.expectEqualStrings("octets", decode_names[0]);
    const scale_names = try (try locator.of_c_name("unicode_codec_scale__90")).?.parameter_names(arena);
    try testing.expectEqual(2, scale_names.len);
    try testing.expectEqualStrings("value", scale_names[0]);
    try testing.expectEqualStrings("out", scale_names[1]);

    try testing.expectEqual(null, try locator.of_c_name("unicode_codec_missing__3"));
    try testing.expectEqual(null, try locator.of_c_name("zig_addo_u32"));
}
