//! The names of the command line (decision 37): `zig build verify -- <part>` runs only the
//! proofs whose names hold the part, or whose qualified names do: the stem of the proof file, a
//! `.` and the proof's name, as Zig's test filter reads a test's name (decision 54). This file
//! says which proof a name selects, and holds `sapo names`, the step that stops a build when a
//! name matches no proof of any of its files.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const manifest = @import("manifest.zig");

/// The longest C file that the step reads, as long as the C that `sapo verify` reads.
const c_len_max = 1024 * 1024 * 1024;

const exit_success = 0;
const exit_unusable = 2;

pub const usage =
    \\usage: sapo names (--c=<file.c> [--file=<proofs.zig>] [--proof=<name>]...)... --name=<part>...
    \\
    \\Reads the proofs of the C of each proof build of a build, and stops the build when a part
    \\matches no proof. A part matches each proof whose name holds it, or whose qualified name
    \\does: the stem of the --file= of its C, a dot and its name. Each --file= and --proof= is of
    \\the --c= before it. add_proofs runs it when the build takes arguments after --.
    \\
    \\exit status: 0 when each part matches a proof, 2 when one does not or the step cannot read
    \\a file.
    \\
;

/// Whether a run proves the proof `name` of a file whose stem is `stem`: `wanted` names it, or
/// names no proof, and one of `parts` matches it, or `parts` is empty.
pub fn selects(stem: []const u8, name: []const u8, wanted: []const []const u8, parts: []const []const u8) bool {
    if (wanted.len > 0 and !names_one(wanted, name)) return false;
    if (parts.len == 0) return true;
    for (parts) |part| {
        if (matches(stem, name, part)) return true;
    }
    return false;
}

/// Whether `part` is a part of `<stem>.<name>`, the qualified name of the proof `name` of a file
/// whose stem is `stem`. Zig's test filter reads `<stem>.test.<name>` the same way (decision 54).
pub fn matches(stem: []const u8, name: []const u8, part: []const u8) bool {
    if (std.mem.indexOf(u8, name, part) != null) return true;
    const qualified_len = stem.len + 1 + name.len;
    if (part.len > qualified_len) return false;
    for (0..qualified_len - part.len + 1) |start| {
        if (matches_at(stem, name, part, start)) return true;
    }
    return false;
}

fn matches_at(stem: []const u8, name: []const u8, part: []const u8, start: usize) bool {
    for (part, start..) |byte, at| {
        if (qualified_byte(stem, name, at) != byte) return false;
    }
    return true;
}

/// The byte at `at` of `<stem>.<name>`.
fn qualified_byte(stem: []const u8, name: []const u8, at: usize) u8 {
    if (at < stem.len) return stem[at];
    if (at == stem.len) return '.';
    return name[at - stem.len - 1];
}

/// The stem of the proof file at `path`: its name, with no folder and no `.zig`.
pub fn stem_of(path: []const u8) []const u8 {
    return std.fs.path.stem(path);
}

fn names_one(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

/// The C of one proof build, the stem of its proof file, and the proofs that its `.proofs` names.
const File = struct {
    c_path: []const u8,
    stem: []const u8 = "",
    proofs: std.ArrayList([]const u8) = .empty,
};

const Arguments = struct {
    files: []File,
    parts: []const []const u8,
};

const ArgumentError = error{ UnknownArgument, ProofBeforeC, FileBeforeC, MissingC, MissingName } || Allocator.Error;

fn parse_arguments(arena: Allocator, given: []const []const u8) ArgumentError!Arguments {
    var files: std.ArrayList(File) = .empty;
    var parts: std.ArrayList([]const u8) = .empty;
    for (given) |argument| {
        if (value_of(argument, "--c=")) |value| {
            try files.append(arena, .{ .c_path = value });
        } else if (value_of(argument, "--file=")) |value| {
            if (files.items.len == 0) return error.FileBeforeC;
            files.items[files.items.len - 1].stem = stem_of(value);
        } else if (value_of(argument, "--proof=")) |value| {
            if (files.items.len == 0) return error.ProofBeforeC;
            try files.items[files.items.len - 1].proofs.append(arena, value);
        } else if (value_of(argument, "--name=")) |value| {
            try parts.append(arena, value);
        } else return error.UnknownArgument;
    }
    if (files.items.len == 0) return error.MissingC;
    if (parts.items.len == 0) return error.MissingName;
    return .{ .files = files.items, .parts = parts.items };
}

fn value_of(argument: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, argument, prefix)) return null;
    return argument[prefix.len..];
}

fn reason_of(failure: ArgumentError) ?[]const u8 {
    return switch (failure) {
        error.OutOfMemory => null,
        error.UnknownArgument => "an argument is not an option of sapo names",
        error.ProofBeforeC => "each --proof= follows the --c= of its file",
        error.FileBeforeC => "each --file= follows the --c= of its file",
        error.MissingC => "--c=<file.c> is missing",
        error.MissingName => "--name=<part> is missing",
    };
}

/// Runs `sapo names` on `given`, the arguments after `names`, and returns the exit status.
pub fn run(arena: Allocator, io: Io, errors: *Io.Writer, given: []const []const u8) !u8 {
    const arguments = parse_arguments(arena, given) catch |failure| {
        const reason = reason_of(failure) orelse return failure;
        try errors.print("sapo: {s}\n\n{s}", .{ reason, usage });
        return exit_unusable;
    };
    const matched = try arena.alloc(bool, arguments.parts.len);
    @memset(matched, false);
    for (arguments.files) |file| {
        const proofs = try read_proofs(arena, io, errors, file.c_path) orelse return exit_unusable;
        mark(file.stem, proofs, file.proofs.items, arguments.parts, matched);
    }
    var status: u8 = exit_success;
    for (arguments.parts, matched) |part, found| {
        if (found) continue;
        try errors.print("sapo: no proof of the build matches {s}\n", .{part});
        status = exit_unusable;
    }
    return status;
}

/// The proofs of the manifest of the C at `c_path`, or null when the step cannot read them, after
/// it wrote why.
fn read_proofs(arena: Allocator, io: Io, errors: *Io.Writer, c_path: []const u8) !?[]const manifest.Proof {
    const c_text = Io.Dir.cwd().readFileAlloc(io, c_path, arena, .limited(c_len_max)) catch |failure| {
        try errors.print("sapo: cannot read {s}: {s}\n", .{ c_path, @errorName(failure) });
        return null;
    };
    return manifest.parse(arena, c_text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            try errors.print("sapo: {s} holds no proof manifest ({s}); build it from sapo's proof root\n", .{ c_path, @errorName(failure) });
            return null;
        },
    };
}

/// Marks each part that matches a proof of `proofs`, of the proofs that `wanted` selects, in a file
/// whose stem is `stem`.
fn mark(stem: []const u8, proofs: []const manifest.Proof, wanted: []const []const u8, parts: []const []const u8, matched: []bool) void {
    std.debug.assert(parts.len == matched.len);
    for (proofs) |proof| {
        if (!selects(stem, proof.name, wanted, &.{})) continue;
        for (parts, matched) |part, *found| {
            if (matches(stem, proof.name, part)) found.* = true;
        }
    }
}

// Tests.

const testing = std.testing;

test "selects takes a proof whose name holds a part, within the proofs that wanted names" {
    try testing.expect(selects("", "proof_midpoint_bounded", &.{}, &.{}));
    try testing.expect(selects("", "proof_midpoint_bounded", &.{}, &.{"midpoint"}));
    try testing.expect(selects("", "proof_midpoint_bounded", &.{}, &.{ "parse", "bounded" }));
    try testing.expect(!selects("", "proof_midpoint_bounded", &.{}, &.{"parse"}));
    // A part matches inside the name, at its end, and as the whole name.
    try testing.expect(selects("", "proof_midpoint_bounded", &.{}, &.{"proof_midpoint_bounded"}));
    try testing.expect(!selects("", "proof_midpoint", &.{}, &.{"proof_midpoint_bounded"}));
    try testing.expect(selects("", "proof_a", &.{ "proof_b", "proof_a" }, &.{}));
    try testing.expect(!selects("", "proof_c", &.{ "proof_b", "proof_a" }, &.{}));
    try testing.expect(selects("", "proof_a", &.{"proof_a"}, &.{"_a"}));
    try testing.expect(!selects("", "proof_a", &.{"proof_a"}, &.{"_b"}));
    try testing.expect(!selects("", "proof_b", &.{"proof_a"}, &.{"_b"}));
}

test "matches takes a part of the name, or of the stem, a dot and the name" {
    try testing.expect(matches("wire_proofs", "proof_encode", "encode"));
    try testing.expect(matches("wire_proofs", "proof_encode", "wire_proofs"));
    try testing.expect(matches("wire_proofs", "proof_encode", "wire"));
    try testing.expect(matches("wire_proofs", "proof_encode", "wire_proofs."));
    try testing.expect(matches("wire_proofs", "proof_encode", "wire_proofs.proof_enc"));
    try testing.expect(matches("wire_proofs", "proof_encode", "proofs.proof"));
    try testing.expect(matches("wire_proofs", "proof_encode", "wire_proofs.proof_encode"));
    // A part runs across the dot alone in that order, and names no file by its extension.
    try testing.expect(!matches("wire_proofs", "proof_encode", "proof_encode.wire_proofs"));
    try testing.expect(!matches("wire_proofs", "proof_encode", "wire_proofs.zig"));
    try testing.expect(!matches("wire_proofs", "proof_encode", "wire_proofs.proof_encode_"));
    try testing.expect(!matches("wire_proofs", "proof_encode", "h11"));
    try testing.expect(!matches("wire_proofs", "proof_encode", "wire_proofsproof"));
    // A file with no stem leaves the name and the dot.
    try testing.expect(matches("", "proof_a", ".proof_a"));
    try testing.expect(!matches("", "proof_a", "x.proof_a"));
}

test "selects takes a file's proofs by its stem, within the proofs that wanted names" {
    try testing.expect(selects("wire_proofs", "proof_a", &.{}, &.{"wire_proofs"}));
    try testing.expect(selects("wire_proofs", "proof_a", &.{}, &.{ "h11", "wire_proofs.proof_a" }));
    try testing.expect(!selects("h11_proofs", "proof_a", &.{}, &.{"wire_proofs"}));
    try testing.expect(!selects("wire_proofs", "proof_b", &.{"proof_a"}, &.{"wire_proofs"}));
}

test "stem_of leaves out the folder and .zig" {
    try testing.expectEqualStrings("wire_proofs", stem_of("/home/spec/sapo/wire_proofs.zig"));
    try testing.expectEqualStrings("wire_proofs", stem_of("wire_proofs.zig"));
    try testing.expectEqualStrings("message.v2", stem_of("spec/message.v2.zig"));
}

fn write_c(arena: Allocator, directory: std.testing.TmpDir, name: []const u8, proofs: []const u8) ![]const u8 {
    const c_text = try std.mem.concat(arena, u8, &.{
        "#define root_sapo_manifest__1 sapo_manifest\n",
        "struct arr_9_u8_1 const root_sapo_manifest__1 = {\"",
        proofs,
        "\"};\n",
    });
    try directory.dir.writeFile(testing.io, .{ .sub_path = name, .data = c_text });
    const root = try directory.dir.realPathFileAlloc(testing.io, ".", arena);
    return std.mem.concat(arena, u8, &.{ "--c=", root, "/", name });
}

/// The line of the manifest of `name`.
fn manifest_line(comptime name: []const u8) []const u8 {
    return name ++ " unwind=null should_fail=false solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\\n";
}

fn run_names(arena: Allocator, errors: *Io.Writer, given: []const []const u8) !u8 {
    return run(arena, testing.io, errors, given);
}

test "run passes when each part matches a proof of some file, and names each part that matches none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const first = try write_c(arena, tmp, "first.c", manifest_line("proof_parse_header"));
    const second = try write_c(arena, tmp, "second.c", comptime (manifest_line("proof_encode") ++ manifest_line("proof_decode")));
    var buffer: [512]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(0, try run_names(arena, &errors, &.{ first, second, "--name=parse", "--name=code" }));
    try testing.expectEqual(0, errors.buffered().len);
    try testing.expectEqual(2, try run_names(arena, &errors, &.{ first, second, "--name=header", "--name=pars_e", "--name=zip" }));
    try testing.expectEqualStrings("sapo: no proof of the build matches pars_e\nsapo: no proof of the build matches zip\n", errors.buffered());
}

test "run counts only the proofs that the --proof= of each file names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const first = try write_c(arena, tmp, "first.c", comptime (manifest_line("proof_encode") ++ manifest_line("proof_decode")));
    const second = try write_c(arena, tmp, "second.c", manifest_line("proof_parse"));
    var buffer: [512]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    // The --proof= of the first file leaves out proof_decode, and the second file names none.
    try testing.expectEqual(2, try run_names(arena, &errors, &.{ first, "--proof=proof_encode", second, "--name=decode" }));
    try testing.expectEqualStrings("sapo: no proof of the build matches decode\n", errors.buffered());
    errors.end = 0;
    try testing.expectEqual(0, try run_names(arena, &errors, &.{ first, "--proof=proof_encode", second, "--name=encode", "--name=parse" }));
    try testing.expectEqual(0, errors.buffered().len);
    // A --proof= after the second --c= narrows the second file alone.
    try testing.expectEqual(0, try run_names(arena, &errors, &.{ first, second, "--proof=proof_parse", "--name=decode" }));
    try testing.expectEqual(0, errors.buffered().len);
}

test "run matches a part to the stem of the --file= of each C" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const wire = try write_c(arena, tmp, "wire.c", comptime (manifest_line("proof_encode") ++ manifest_line("proof_decode")));
    const h11 = try write_c(arena, tmp, "h11.c", manifest_line("proof_head"));
    const files = [_][]const u8{ wire, "--file=/spec/sapo/wire_proofs.zig", h11, "--file=/spec/sapo/h11_proofs.zig" };
    var buffer: [2048]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(0, try run_names(arena, &errors, &(files ++ .{ "--name=wire_proofs", "--name=h11_proofs.proof_head" })));
    try testing.expectEqual(0, errors.buffered().len);
    // A part of the stem of one file and the name of another matches no proof.
    try testing.expectEqual(2, try run_names(arena, &errors, &(files ++ .{"--name=wire_proofs.proof_head"})));
    try testing.expectEqualStrings("sapo: no proof of the build matches wire_proofs.proof_head\n", errors.buffered());
    errors.end = 0;
    // The --file= of the second C names the second file alone.
    try testing.expectEqual(2, try run_names(arena, &errors, &.{ wire, h11, "--file=h11_proofs.zig", "--name=wire_proofs" }));
    try testing.expectEqualStrings("sapo: no proof of the build matches wire_proofs\n", errors.buffered());
    errors.end = 0;
    try testing.expectEqual(2, try run_names(arena, &errors, &.{ "--file=wire_proofs.zig", wire, "--name=wire" }));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: each --file= follows the --c= of its file\n");
}

test "run refuses arguments without a C or a name, and a C without a manifest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var buffer: [2048]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(2, try run_names(arena, &errors, &.{"--name=parse"}));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: --c=<file.c> is missing\n\nusage: sapo names");
    errors.end = 0;
    const first = try write_c(arena, tmp, "first.c", manifest_line("proof_parse"));
    try testing.expectEqual(2, try run_names(arena, &errors, &.{first}));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: --name=<part> is missing\n");
    errors.end = 0;
    try testing.expectEqual(2, try run_names(arena, &errors, &.{ "--proof=proof_parse", first, "--name=parse" }));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: each --proof= follows the --c= of its file\n");
    errors.end = 0;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "plain.c", .data = "int x;\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const plain = try std.mem.concat(arena, u8, &.{ root, "/plain.c" });
    try testing.expectEqual(2, try run_names(arena, &errors, &.{ try std.mem.concat(arena, u8, &.{ "--c=", plain }), "--name=parse" }));
    const line = try std.mem.concat(arena, u8, &.{ "sapo: ", plain, " holds no proof manifest (ManifestMissing); build it from sapo's proof root\n" });
    try testing.expectEqualStrings(line, errors.buffered());
}
