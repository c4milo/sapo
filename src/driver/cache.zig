//! The cache of the results of CBMC's runs (decision 36). The key of a result reads what the last
//! step of a run reads: CBMC's arguments and the file that CBMC proves, the preprocessed C or the
//! goto program of a proof with contracts. The goto program holds what goto-cc and goto-instrument
//! made of the C, so the key reads neither program. It reads the bytes of `cbmc`, of `kissat` and of
//! `z3`, and the version of the Zig whose `zig cc` reads the C of CBMC's own library (decision 25).
//!
//! A result is CBMC's own output: its standard output and its standard error, whether it exited
//! with status 0, its peak and its seconds. The report reads it as it reads the output of a run.
//! A result that the driver cannot write or read costs a run of CBMC, and nothing else.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Environ = std.process.Environ;
const Sha256 = std.crypto.hash.sha2.Sha256;
const stdx = @import("stdx");
const CpuFeatures = stdx.platform.CpuFeatures;
const cbmc = @import("cbmc.zig");
const cbmc_process = @import("cbmc_process.zig");
const cache_record = @import("cache_record.zig");

pub const format_version = cache_record.format_version;
pub const Stored = cache_record.Stored;
pub const output_len_max = cache_record.output_len_max;
const stored_len_max = cache_record.stored_len_max;
const encode = cache_record.encode;
const decode = cache_record.decode;

/// The longest program whose bytes a key reads. `cbmc` 6.11.0 holds 19 MB.
pub const program_len_max = 1024 * 1024 * 1024;

/// The longest file that CBMC proves whose result the driver keeps.
pub const input_len_max = 1024 * 1024 * 1024;

/// The limits of a run of `zig version`.
const version_limits: cbmc_process.Limits = .{
    .timeout_seconds = 60,
    .memory_bytes = 1024 * 1024 * 1024,
    .output_len_max = 4096,
};

/// The word that a stored output holds in place of the path of the work directory: a NUL byte,
/// which no JSON text holds. A read gives the output the path of the current run.
const work_word = "\x00";

/// The words that a key reads for a NUL byte of the input and for the path of the work directory.
/// A goto program is binary and can hold a NUL byte, so the key reads each one as a word too.
const nul_key_word = "\x00\x01";
const work_key_word = "\x00\x02";

/// The name of a stored result: the SHA-256 of its key, in hexadecimal.
pub const Key = [Sha256.digest_length * 2]u8;

pub const Cache = struct {
    directory: []const u8,
    /// The SHA-256 of the format, the Zig version and the bytes of the programs: the part of each
    /// key that no run changes.
    identity: [Sha256.digest_length]u8,
    /// The Kissat program as the arguments of a run name it, which the key reads as a word.
    kissat_program: []const u8,
    /// Z3, or null when no proof of the run chose it.
    z3: ?Z3 = null,
    features: CpuFeatures,
};

/// The Z3 program as the arguments of a run name it, and the word that the key reads for it, which
/// holds the SHA-256 of its bytes.
pub const Z3 = struct { program: []const u8, word: []const u8 };

/// The programs whose bytes or version the key reads. `z3` is null when no proof of the run chose
/// Z3: its 30 MB take a tenth of a second to read, so only a proof that runs Z3 pays for them.
pub const Programs = struct {
    cbmc: []const u8,
    kissat: []const u8,
    z3: ?[]const u8,
    zig: []const u8,
};

/// The cache in `directory`, or null when the driver cannot read a program of the key. `reason`
/// then says which, and why.
pub fn open(
    arena: Allocator,
    io: Io,
    directory: []const u8,
    programs: Programs,
    environ_map: ?*const Environ.Map,
    features: CpuFeatures,
    reason: *[]const u8,
) Allocator.Error!?Cache {
    const cbmc_path = try find(arena, io, programs.cbmc, environ_map) orelse {
        reason.* = try std.fmt.allocPrint(arena, "cannot find {s}", .{programs.cbmc});
        return null;
    };
    const cbmc_digest = try digest_of_file(arena, io, cbmc_path, reason) orelse return null;
    const kissat_digest = try digest_of_solver(arena, io, programs.kissat, environ_map, reason) orelse return null;
    var z3: ?Z3 = null;
    if (programs.z3) |program| {
        const digest = try digest_of_solver(arena, io, program, environ_map, reason) orelse return null;
        z3 = .{ .program = program, .word = try std.fmt.allocPrint(arena, "<z3 {x}>", .{&digest}) };
    }
    const version = try zig_version(arena, io, programs.zig, environ_map, reason) orelse return null;
    var hash: Sha256 = .init(.{});
    update_text(&hash, cache_record.header_tag);
    update_number(&hash, format_version);
    update_text(&hash, version);
    hash.update(&cbmc_digest);
    hash.update(&kissat_digest);
    return .{
        .directory = directory,
        .identity = hash.finalResult(),
        .kissat_program = programs.kissat,
        .z3 = z3,
        .features = features,
    };
}

/// The digest of a solver that CBMC runs as a program of its own, or zeros when the host has none:
/// a proof whose solver it is cannot run without it, so the digest only needs to differ.
fn digest_of_solver(arena: Allocator, io: Io, program: []const u8, environ_map: ?*const Environ.Map, reason: *[]const u8) Allocator.Error!?[Sha256.digest_length]u8 {
    const path = try find(arena, io, program, environ_map) orelse return @as([Sha256.digest_length]u8, @splat(0));
    return digest_of_file(arena, io, path, reason);
}

/// The key of a run of `argv`, whose input is the file at `input_path`, which holds `input`. The
/// key reads the program of `argv` as a word, since the identity holds its bytes. It also reads the
/// path of the input, the paths of Kissat and Z3, and each path of the input that starts with
/// `work`, the work directory with its separator, as words. So a run of the same C from another work
/// directory gives the same key, as a build with other options does. An empty `work` reads no path as
/// a word.
pub fn key(cache: *const Cache, argv: []const []const u8, input_path: []const u8, input: []const u8, work: []const u8) Key {
    std.debug.assert(argv.len > 0);
    std.debug.assert(input_path.len > 0);
    var hash: Sha256 = .init(.{});
    hash.update(&cache.identity);
    update_number(&hash, argv.len);
    for (argv, 0..) |argument, index| {
        // Without the bytes of Z3, another Z3 at the same path would get the result of the first.
        if (std.mem.eql(u8, argument, cbmc.smt_solver_option)) std.debug.assert(cache.z3 != null);
        update_text(&hash, word_of(cache, argument, index, input_path));
    }
    update_input(&hash, input, work);
    return std.fmt.bytesToHex(hash.finalResult(), .lower);
}

/// The result of `found`, with `work` in place of the word of the work directory, or null when the
/// cache holds none that the driver can read.
pub fn read(arena: Allocator, io: Io, cache: *const Cache, found: Key, work: []const u8) Allocator.Error!?Stored {
    const path = try std.fs.path.join(arena, &.{ cache.directory, &found });
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(stored_len_max)) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    var stored = try decode(arena, cache.features, bytes) orelse return null;
    if (work.len > 0) {
        stored.stdout = try std.mem.replaceOwned(u8, arena, stored.stdout, work_word, work);
        stored.stderr = try std.mem.replaceOwned(u8, arena, stored.stderr, work_word, work);
    }
    return stored;
}

/// Keeps `stored` as the result of `found`, with a word in place of each path that starts with
/// `work`. A file of a new name takes the bytes, and then becomes the result, so two drivers do not
/// write one file at once. A result that another driver kept first stays. An output that holds a
/// NUL byte is not kept, since the word is one.
pub fn write(arena: Allocator, io: Io, cache: *const Cache, found: Key, stored: Stored, work: []const u8) Allocator.Error!void {
    if (std.mem.indexOfScalar(u8, stored.stdout, 0) != null or std.mem.indexOfScalar(u8, stored.stderr, 0) != null) return;
    var kept = stored;
    if (work.len > 0) {
        kept.stdout = try std.mem.replaceOwned(u8, arena, stored.stdout, work, work_word);
        kept.stderr = try std.mem.replaceOwned(u8, arena, stored.stderr, work, work_word);
    }
    const bytes = try encode(arena, cache.features, kept);
    const path = try std.fs.path.join(arena, &.{ cache.directory, &found });
    var atomic = Io.Dir.cwd().createFileAtomic(io, path, .{ .make_path = true, .replace = false }) catch return;
    defer atomic.deinit(io);
    atomic.file.writeStreamingAll(io, bytes) catch return;
    atomic.link(io) catch return;
}

/// The word that the key reads for argument `index` of a run.
fn word_of(cache: *const Cache, argument: []const u8, index: usize, input_path: []const u8) []const u8 {
    if (index == 0) return "<cbmc>";
    if (std.mem.eql(u8, argument, input_path)) return "<input>";
    if (std.mem.eql(u8, argument, cache.kissat_program)) return "<kissat>";
    if (cache.z3) |z3| {
        if (std.mem.eql(u8, argument, z3.program)) return z3.word;
    }
    return argument;
}

/// Adds `input` to `hash`, with a word for each NUL byte and for each path that starts with `work`.
/// The input is the last part of a key, so it needs no length.
fn update_input(hash: *Sha256, input: []const u8, work: []const u8) void {
    var rest = input;
    while (work.len > 0) {
        const at = std.mem.indexOf(u8, rest, work) orelse break;
        update_escaped(hash, rest[0..at]);
        hash.update(work_key_word);
        rest = rest[at + work.len ..];
    }
    update_escaped(hash, rest);
}

/// Adds `text` to `hash`, with a word for each NUL byte.
fn update_escaped(hash: *Sha256, text: []const u8) void {
    var pieces = std.mem.splitScalar(u8, text, 0);
    hash.update(pieces.first());
    while (pieces.next()) |piece| {
        hash.update(nul_key_word);
        hash.update(piece);
    }
}

/// Adds `text` to `hash`, after its length, so two texts cannot join into another.
fn update_text(hash: *Sha256, text: []const u8) void {
    update_number(hash, text.len);
    hash.update(text);
}

fn update_number(hash: *Sha256, value: u64) void {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, value, .little);
    hash.update(&bytes);
}

/// The path of the program `name`: `name` when it holds a separator, else the first file of that
/// name in a directory of PATH. Null when PATH holds none.
pub fn find(arena: Allocator, io: Io, name: []const u8, environ_map: ?*const Environ.Map) Allocator.Error!?[]const u8 {
    if (std.mem.indexOfScalar(u8, name, std.fs.path.sep) != null) return name;
    const directories = (environ_map orelse return null).get("PATH") orelse return null;
    var each = std.mem.tokenizeScalar(u8, directories, std.fs.path.delimiter);
    while (each.next()) |directory| {
        const candidate = try std.fs.path.join(arena, &.{ directory, name });
        Io.Dir.cwd().access(io, candidate, .{}) catch continue;
        return candidate;
    }
    return null;
}

/// The SHA-256 of the file at `path`, or null when the driver cannot read it.
fn digest_of_file(arena: Allocator, io: Io, path: []const u8, reason: *[]const u8) Allocator.Error!?[Sha256.digest_length]u8 {
    const bytes = Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(program_len_max)) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            reason.* = try std.fmt.allocPrint(arena, "cannot read {s} ({s})", .{ path, @errorName(failure) });
            return null;
        },
    };
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    return digest;
}

/// What `zig version` prints, or null when it does not exit with status 0.
fn zig_version(arena: Allocator, io: Io, zig: []const u8, environ_map: ?*const Environ.Map, reason: *[]const u8) Allocator.Error!?[]const u8 {
    const result = cbmc_process.run(arena, io, &.{ zig, "version" }, environ_map, version_limits) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            reason.* = try std.fmt.allocPrint(arena, "cannot run {s} version ({s})", .{ zig, @errorName(failure) });
            return null;
        },
    };
    if (result.ending != .exited or !result.succeeded) {
        reason.* = try std.fmt.allocPrint(arena, "{s} version failed", .{zig});
        return null;
    }
    return result.stdout;
}

// Tests.

const testing = std.testing;
const test_run = cache_record.test_run;
const expect_run = cache_record.expect_run;

fn test_cache(directory: []const u8, identity_byte: u8, kissat_program: []const u8) Cache {
    return .{ .directory = directory, .identity = @splat(identity_byte), .kissat_program = kissat_program, .features = .{} };
}

test "key reads the input and the arguments, and the paths of the program, the input and Kissat as words" {
    const cache = test_cache("/c", 1, "/a/kissat");
    const base = key(&cache, &.{ "/a/cbmc", "/w/p.i", "--unwind", "3", "--external-sat-solver", "/a/kissat" }, "/w/p.i", "int x;", "");
    const moved = test_cache("/c", 1, "/b/kissat");
    try testing.expectEqualSlices(u8, &base, &key(&moved, &.{ "/b/cbmc", "/v/q.i", "--unwind", "3", "--external-sat-solver", "/b/kissat" }, "/v/q.i", "int x;", ""));
    try testing.expect(!std.mem.eql(u8, &base, &key(&cache, &.{ "/a/cbmc", "/w/p.i", "--unwind", "4", "--external-sat-solver", "/a/kissat" }, "/w/p.i", "int x;", "")));
    try testing.expect(!std.mem.eql(u8, &base, &key(&cache, &.{ "/a/cbmc", "/w/p.i", "--unwind", "3", "--external-sat-solver", "/a/kissat" }, "/w/p.i", "int y;", "")));
    const other = test_cache("/c", 2, "/a/kissat");
    try testing.expect(!std.mem.eql(u8, &base, &key(&other, &.{ "/a/cbmc", "/w/p.i", "--unwind", "3", "--external-sat-solver", "/a/kissat" }, "/w/p.i", "int x;", "")));
    // Z3 at another path gives the same key. Z3 with other bytes gives another, to its runs alone.
    var z3 = cache;
    z3.z3 = .{ .program = "/a/z3", .word = "<z3 01>" };
    var moved_z3 = cache;
    moved_z3.z3 = .{ .program = "/b/z3", .word = "<z3 01>" };
    var other_z3 = cache;
    other_z3.z3 = .{ .program = "/a/z3", .word = "<z3 02>" };
    const smt = key(&z3, &.{ "/a/cbmc", "/w/p.i", "--external-smt2-solver", "/a/z3" }, "/w/p.i", "int x;", "");
    try testing.expectEqualSlices(u8, &smt, &key(&moved_z3, &.{ "/a/cbmc", "/w/p.i", "--external-smt2-solver", "/b/z3" }, "/w/p.i", "int x;", ""));
    try testing.expect(!std.mem.eql(u8, &smt, &key(&z3, &.{ "/a/cbmc", "/w/p.i", "--external-smt2-solver", "/a/kissat" }, "/w/p.i", "int x;", "")));
    try testing.expect(!std.mem.eql(u8, &smt, &key(&other_z3, &.{ "/a/cbmc", "/w/p.i", "--external-smt2-solver", "/a/z3" }, "/w/p.i", "int x;", "")));
    try testing.expectEqualSlices(u8, &base, &key(&z3, &.{ "/a/cbmc", "/w/p.i", "--unwind", "3", "--external-sat-solver", "/a/kissat" }, "/w/p.i", "int x;", ""));
    // A length before each argument keeps two arguments from reading as one.
    try testing.expect(!std.mem.eql(u8, &key(&cache, &.{ "/a/cbmc", "/w/p.i", "ab", "c" }, "/w/p.i", "", ""), &key(&cache, &.{ "/a/cbmc", "/w/p.i", "a", "bc" }, "/w/p.i", "", "")));
}

test "read gives the result that write kept, null for another key, and the first of two results" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const cache = test_cache(try std.fs.path.join(arena, &.{ root, "sapo", "results" }), 1, "kissat");
    const found = key(&cache, &.{ "cbmc", "p.i" }, "p.i", "int x;", "");
    try testing.expectEqual(null, try read(arena, testing.io, &cache, found, ""));
    try write(arena, testing.io, &cache, found, test_run, "");
    try expect_run(test_run, (try read(arena, testing.io, &cache, found, "")).?);
    var later = test_run;
    later.stdout = "later";
    try write(arena, testing.io, &cache, found, later, "");
    try expect_run(test_run, (try read(arena, testing.io, &cache, found, "")).?);
    try testing.expectEqual(null, try read(arena, testing.io, &cache, key(&cache, &.{ "cbmc", "p.i" }, "p.i", "int y;", ""), ""));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fs.path.join(arena, &.{ "sapo", "results", &found }), .data = "sapo-result 1 0 0 0 1 0\nnot gzip" });
    try testing.expectEqual(null, try read(arena, testing.io, &cache, found, ""));
}

test "key reads each path of the work directory in the input as a word, and a NUL byte as another" {
    const cache = test_cache("/c", 1, "kissat");
    const here = key(&cache, &.{ "cbmc", "/w/p.i" }, "/w/p.i", "#line 4 \"/w/proofs.sapo.c\"\nint x;", "/w/");
    const there = key(&cache, &.{ "cbmc", "/v/q.i" }, "/v/q.i", "#line 4 \"/v/proofs.sapo.c\"\nint x;", "/v/");
    try testing.expectEqualSlices(u8, &here, &there);
    try testing.expect(!std.mem.eql(u8, &here, &key(&cache, &.{ "cbmc", "/w/p.i" }, "/w/p.i", "#line 4 \"/w/proofs.sapo.c\"\nint x;", "")));
    try testing.expect(!std.mem.eql(u8, &key(&cache, &.{ "cbmc", "p" }, "p", "a\x00b", "/w/"), &key(&cache, &.{ "cbmc", "p" }, "p", "a/w/b", "/w/")));
    try testing.expect(!std.mem.eql(u8, &key(&cache, &.{ "cbmc", "p" }, "p", "a\x00b", "/w/"), &key(&cache, &.{ "cbmc", "p" }, "p", "a\x00\x01b", "/w/")));
    try testing.expect(!std.mem.eql(u8, &key(&cache, &.{ "cbmc", "p" }, "p", "a\x00b", "/w/"), &key(&cache, &.{ "cbmc", "p" }, "p", "ab", "/w/")));
    try testing.expect(!std.mem.eql(u8, &key(&cache, &.{ "cbmc", "p" }, "p", "a\x00\x02b", "/w/"), &key(&cache, &.{ "cbmc", "p" }, "p", "a/w/b", "/w/")));
}

test "read gives a stored output the path of the current work directory, and write keeps no output with a NUL byte" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const cache = test_cache(root, 1, "kissat");
    const found = key(&cache, &.{ "cbmc", "p.i" }, "p.i", "int x;", "/w/");
    var run = test_run;
    run.stdout = "{\"file\": \"/w/proofs.sapo.c\", \"other\": \"/wx/a.zig\"}";
    run.stderr = "Parsing /w/p.i";
    try write(arena, testing.io, &cache, found, run, "/w/");
    const moved = (try read(arena, testing.io, &cache, found, "/v/")).?;
    try testing.expectEqualStrings("{\"file\": \"/v/proofs.sapo.c\", \"other\": \"/wx/a.zig\"}", moved.stdout);
    try testing.expectEqualStrings("Parsing /v/p.i", moved.stderr);
    const other = key(&cache, &.{ "cbmc", "p.i" }, "p.i", "int y;", "/w/");
    run.stdout = "a\x00b";
    try write(arena, testing.io, &cache, other, run, "/w/");
    try testing.expectEqual(null, try read(arena, testing.io, &cache, other, "/w/"));
}

test "open reads the bytes of each solver and the version of zig, and says when it cannot" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "cbmc", .data = "first cbmc" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "zig", .data = "#!/bin/sh\necho 0.16.0\n", .flags = .{ .permissions = .executable_file } });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "old-zig", .data = "#!/bin/sh\necho 0.15.2\n", .flags = .{ .permissions = .executable_file } });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "failing-zig", .data = "#!/bin/sh\nexit 1\n", .flags = .{ .permissions = .executable_file } });
    var environ: Environ.Map = .init(arena);
    try environ.put("PATH", try std.mem.concat(arena, u8, &.{ "/no/such/directory:", root }));
    var reason: []const u8 = "";
    const programs: Programs = .{ .cbmc = "cbmc", .kissat = "kissat", .z3 = null, .zig = try std.fs.path.join(arena, &.{ root, "zig" }) };
    const first = (try open(arena, testing.io, "/c", programs, &environ, .{}, &reason)).?;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "cbmc", .data = "other cbmc" });
    const second = (try open(arena, testing.io, "/c", programs, &environ, .{}, &reason)).?;
    try testing.expect(!std.mem.eql(u8, &first.identity, &second.identity));
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "kissat", .data = "a solver" });
    const with_kissat = (try open(arena, testing.io, "/c", programs, &environ, .{}, &reason)).?;
    try testing.expect(!std.mem.eql(u8, &second.identity, &with_kissat.identity));
    try tmp.dir.deleteFile(testing.io, "kissat");
    // Z3 changes the word of its own runs, and no key of another solver.
    var chosen = programs;
    chosen.z3 = "z3";
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "z3", .data = "a solver" });
    const with_z3 = (try open(arena, testing.io, "/c", chosen, &environ, .{}, &reason)).?;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "z3", .data = "other solver" });
    const with_other_z3 = (try open(arena, testing.io, "/c", chosen, &environ, .{}, &reason)).?;
    try testing.expectEqual(null, second.z3);
    try testing.expectEqualSlices(u8, &second.identity, &with_z3.identity);
    try testing.expectEqualStrings("z3", with_z3.z3.?.program);
    try testing.expect(!std.mem.eql(u8, with_z3.z3.?.word, with_other_z3.z3.?.word));
    var older = programs;
    older.zig = try std.fs.path.join(arena, &.{ root, "old-zig" });
    const third = (try open(arena, testing.io, "/c", older, &environ, .{}, &reason)).?;
    try testing.expect(!std.mem.eql(u8, &second.identity, &third.identity));
    var missing = programs;
    missing.cbmc = "no-such-cbmc";
    try testing.expectEqual(null, try open(arena, testing.io, "/c", missing, &environ, .{}, &reason));
    try testing.expectEqualStrings("cannot find no-such-cbmc", reason);
    var failing = programs;
    failing.zig = try std.fs.path.join(arena, &.{ root, "failing-zig" });
    try testing.expectEqual(null, try open(arena, testing.io, "/c", failing, &environ, .{}, &reason));
    try testing.expectEqualStrings(try std.fmt.allocPrint(arena, "{s} version failed", .{failing.zig}), reason);
}

test "find takes a path as it is, and else the first directory of PATH that holds the program" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var environ: Environ.Map = .init(arena);
    try testing.expectEqualStrings("/opt/cbmc", (try find(arena, testing.io, "/opt/cbmc", null)).?);
    try testing.expectEqual(null, try find(arena, testing.io, "sh", null));
    try environ.put("PATH", "/no/such/directory:/bin:/usr/bin");
    try testing.expectEqualStrings("/bin/sh", (try find(arena, testing.io, "sh", &environ)).?);
    try testing.expectEqual(null, try find(arena, testing.io, "no-such-program-of-sapo", &environ));
}
