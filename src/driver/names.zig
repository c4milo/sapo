//! The names of the command line (decision 37): `zig build verify -- <part>` runs only the
//! proofs whose names hold the part. This file says which proof a name selects, and holds
//! `sapo names`, the step that stops a build when a name matches no proof of any of its files.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const manifest = @import("manifest.zig");

/// The longest C file that the step reads, as long as the C that `sapo verify` reads.
const c_len_max = 1024 * 1024 * 1024;

const exit_success = 0;
const exit_unusable = 2;

pub const usage =
    \\usage: sapo names (--c=<file.c> [--proof=<name>]...)... --name=<part>...
    \\
    \\Reads the proofs of the C of each proof build of a build, and stops the build when a part
    \\matches no proof. A part matches each proof whose name holds it. Each --proof= narrows the
    \\proofs of the --c= before it. add_proofs runs it when the build takes arguments after --.
    \\
    \\exit status: 0 when each part matches a proof, 2 when one does not or the step cannot read
    \\a file.
    \\
;

/// Whether a run proves the proof `name`: `wanted` names it, or names no proof, and `name` holds
/// one of `parts`, or `parts` is empty.
pub fn selects(name: []const u8, wanted: []const []const u8, parts: []const []const u8) bool {
    if (wanted.len > 0 and !names_one(wanted, name)) return false;
    if (parts.len == 0) return true;
    for (parts) |part| {
        if (std.mem.indexOf(u8, name, part) != null) return true;
    }
    return false;
}

fn names_one(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

/// The C of one proof build, and the proofs that its `.proofs` names.
const File = struct {
    c_path: []const u8,
    proofs: std.ArrayList([]const u8) = .empty,
};

const Arguments = struct {
    files: []File,
    parts: []const []const u8,
};

const ArgumentError = error{ UnknownArgument, ProofBeforeC, MissingC, MissingName } || Allocator.Error;

fn parse_arguments(arena: Allocator, given: []const []const u8) ArgumentError!Arguments {
    var files: std.ArrayList(File) = .empty;
    var parts: std.ArrayList([]const u8) = .empty;
    for (given) |argument| {
        if (value_of(argument, "--c=")) |value| {
            try files.append(arena, .{ .c_path = value });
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
        mark(proofs, file.proofs.items, arguments.parts, matched);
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

/// Marks each part that a proof of `proofs` holds, of the proofs that `wanted` selects.
fn mark(proofs: []const manifest.Proof, wanted: []const []const u8, parts: []const []const u8, matched: []bool) void {
    std.debug.assert(parts.len == matched.len);
    for (proofs) |proof| {
        if (!selects(proof.name, wanted, &.{})) continue;
        for (parts, matched) |part, *found| {
            if (std.mem.indexOf(u8, proof.name, part) != null) found.* = true;
        }
    }
}

// Tests.

const testing = std.testing;

test "selects takes a proof whose name holds a part, within the proofs that wanted names" {
    try testing.expect(selects("proof_midpoint_bounded", &.{}, &.{}));
    try testing.expect(selects("proof_midpoint_bounded", &.{}, &.{"midpoint"}));
    try testing.expect(selects("proof_midpoint_bounded", &.{}, &.{ "parse", "bounded" }));
    try testing.expect(!selects("proof_midpoint_bounded", &.{}, &.{"parse"}));
    // A part matches inside the name, at its end, and as the whole name.
    try testing.expect(selects("proof_midpoint_bounded", &.{}, &.{"proof_midpoint_bounded"}));
    try testing.expect(!selects("proof_midpoint", &.{}, &.{"proof_midpoint_bounded"}));
    try testing.expect(selects("proof_a", &.{ "proof_b", "proof_a" }, &.{}));
    try testing.expect(!selects("proof_c", &.{ "proof_b", "proof_a" }, &.{}));
    try testing.expect(selects("proof_a", &.{"proof_a"}, &.{"_a"}));
    try testing.expect(!selects("proof_a", &.{"proof_a"}, &.{"_b"}));
    try testing.expect(!selects("proof_b", &.{"proof_a"}, &.{"_b"}));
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
