//! The format of a result in the cache of decision 36: a first line of its numbers, and then the
//! gzip of CBMC's standard output and standard error. It is a piece of `cache.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const stdx = @import("stdx");
const gzip = stdx.compress.gzip;
const CpuFeatures = stdx.platform.CpuFeatures;
const cbmc_process = @import("cbmc_process.zig");

/// The version of the format of a result and of its key. A change to either raises it, so that
/// the driver reads no result of an older format.
pub const format_version = 1;

/// The first word of a stored result.
pub const header_tag = "sapo-result";

/// The deflate level of a stored result: the fastest, which made a report of 3.6 MB 143 KB.
const gzip_level = 1;

/// The longest standard output and the longest standard error of a stored run, as
/// `cbmc.output_len_max` bounds the output of a run.
pub const output_len_max = 1024 * 1024 * 1024;

/// The longest first line of a stored result.
const header_len_max = 128;

/// The longest file of a stored result: its first line, and the gzip of two outputs.
pub const stored_len_max = header_len_max + 3 * output_len_max;

/// The most bytes that one byte of DEFLATE gives: a code of 1 bit for a length of 258 bytes,
/// at a distance of 1 bit (RFC 1951 §3.2.5). A stored result whose outputs pass this ratio is
/// corrupt, and the driver allocates nothing for it.
const deflate_ratio_max = 1032;

/// What a run of CBMC gave: what the cache keeps of it.
pub const Stored = struct {
    stdout: []const u8,
    stderr: []const u8,
    succeeded: bool,
    peak_bytes: u64,
    nanoseconds: u64,

    /// The run, as a run of CBMC that exited gives it.
    pub fn result(stored: Stored) cbmc_process.Result {
        return .{ .ending = .exited, .stdout = stored.stdout, .stderr = stored.stderr, .peak_bytes = stored.peak_bytes, .succeeded = stored.succeeded };
    }

    pub fn seconds(stored: Stored) f64 {
        return @as(f64, @floatFromInt(stored.nanoseconds)) / std.time.ns_per_s;
    }
};

/// The bytes of a stored result: a first line of its numbers, and the gzip of its two outputs.
pub fn encode(arena: Allocator, features: CpuFeatures, stored: Stored) Allocator.Error![]const u8 {
    std.debug.assert(stored.stdout.len <= output_len_max);
    std.debug.assert(stored.stderr.len <= output_len_max);
    const header = try std.fmt.allocPrint(arena, "{s} {d} {d} {d} {d} {d} {d}\n", .{
        header_tag,        format_version,                 stored.stdout.len,  stored.stderr.len,
        stored.peak_bytes, @intFromBool(stored.succeeded), stored.nanoseconds,
    });
    std.debug.assert(header.len <= header_len_max);
    const Encoder = gzip.Encoder(.{ .level = gzip_level });
    const encoder = try arena.create(Encoder);
    encoder.init(features);
    const outputs = try std.mem.concat(arena, u8, &.{ stored.stdout, stored.stderr });
    const bytes = try arena.alloc(u8, header.len + Encoder.encoded_len_max(outputs.len));
    @memcpy(bytes[0..header.len], header);
    // `encoded_len_max` bounds what `encode_all` writes.
    const written = encoder.encode_all(outputs, bytes[header.len..]) catch unreachable;
    return bytes[0 .. header.len + written];
}

/// The stored result that `bytes` holds, or null when they hold none of this format.
pub fn decode(arena: Allocator, features: CpuFeatures, bytes: []const u8) Allocator.Error!?Stored {
    const end = std.mem.indexOfScalar(u8, bytes[0..@min(bytes.len, header_len_max)], '\n') orelse return null;
    const numbers = parse_header(bytes[0..end]) orelse return null;
    const coded = bytes[end + 1 ..];
    const total = numbers.stdout_len + numbers.stderr_len;
    if (total > coded.len * deflate_ratio_max) return null;
    const outputs = try arena.alloc(u8, total);
    const decoder = try arena.create(gzip.Decoder);
    decoder.init(features);
    const whole = decoder.decode_all(coded, outputs) catch return null;
    if (whole.written != total or whole.consumed != coded.len) return null;
    return .{
        .stdout = outputs[0..numbers.stdout_len],
        .stderr = outputs[numbers.stdout_len..],
        .succeeded = numbers.succeeded,
        .peak_bytes = numbers.peak_bytes,
        .nanoseconds = numbers.nanoseconds,
    };
}

/// The numbers of the first line of a stored result.
const Header = struct {
    stdout_len: usize,
    stderr_len: usize,
    peak_bytes: u64,
    succeeded: bool,
    nanoseconds: u64,
};

/// The numbers of `line`, or null when it is not the first line of a result of this format.
fn parse_header(line: []const u8) ?Header {
    var words = std.mem.tokenizeScalar(u8, line, ' ');
    if (!std.mem.eql(u8, words.next() orelse return null, header_tag)) return null;
    const version = number(&words, u32) orelse return null;
    if (version != format_version) return null;
    const stdout_len = number(&words, usize) orelse return null;
    const stderr_len = number(&words, usize) orelse return null;
    const peak_bytes = number(&words, u64) orelse return null;
    const succeeded = number(&words, u1) orelse return null;
    const nanoseconds = number(&words, u64) orelse return null;
    if (words.next() != null) return null;
    if (stdout_len > output_len_max or stderr_len > output_len_max) return null;
    return .{ .stdout_len = stdout_len, .stderr_len = stderr_len, .peak_bytes = peak_bytes, .succeeded = succeeded == 1, .nanoseconds = nanoseconds };
}

fn number(words: *std.mem.TokenIterator(u8, .scalar), comptime T: type) ?T {
    return std.fmt.parseInt(T, words.next() orelse return null, 10) catch null;
}

// Tests.

const testing = std.testing;

pub const test_run: Stored = .{ .stdout = "[{\"result\": []}]\n", .stderr = "a warning\n", .succeeded = true, .peak_bytes = 7340032, .nanoseconds = 1_250_000_000 };

pub fn expect_run(expected: Stored, actual: Stored) !void {
    try testing.expectEqualStrings(expected.stdout, actual.stdout);
    try testing.expectEqualStrings(expected.stderr, actual.stderr);
    try testing.expectEqual(expected.succeeded, actual.succeeded);
    try testing.expectEqual(expected.peak_bytes, actual.peak_bytes);
    try testing.expectEqual(expected.nanoseconds, actual.nanoseconds);
}

test "decode gives back the run that encode wrote, also a run with no output" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try encode(arena, .{}, test_run);
    try testing.expectStringStartsWith(bytes, "sapo-result 1 17 10 7340032 1 1250000000\n");
    try expect_run(test_run, (try decode(arena, .{}, bytes)).?);
    const silent: Stored = .{ .stdout = "", .stderr = "", .succeeded = false, .peak_bytes = 0, .nanoseconds = 0 };
    try expect_run(silent, (try decode(arena, .{}, try encode(arena, .{}, silent))).?);
    try testing.expectEqual(1.25, test_run.seconds());
}

test "decode refuses a result of another format, and a result whose bytes changed" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try encode(arena, .{}, test_run);
    const end = std.mem.indexOfScalar(u8, bytes, '\n').?;
    const coded = bytes[end + 1 ..];
    const headers = [_][]const u8{
        "sapo-result 2 17 10 7340032 1 1250000000",
        "sapo-cache 1 17 10 7340032 1 1250000000",
        "sapo-result 1 17 10 7340032 1",
        "sapo-result 1 17 10 7340032 1 1250000000 9",
        "sapo-result 1 17 10 7340032 2 1250000000",
        "sapo-result 1 18 10 7340032 1 1250000000",
        "sapo-result 1 17 1073741825 7340032 1 1250000000",
        "sapo-result 1 1073741824 10 7340032 1 1250000000",
    };
    for (headers) |header| {
        const changed = try std.mem.concat(arena, u8, &.{ header, "\n", coded });
        try testing.expectEqual(null, try decode(arena, .{}, changed));
    }
    try testing.expectEqual(null, try decode(arena, .{}, bytes[0 .. bytes.len - 1]));
    const flipped = try arena.dupe(u8, bytes);
    flipped[end + 12] ^= 0x20;
    try testing.expectEqual(null, try decode(arena, .{}, flipped));
    try testing.expectEqual(null, try decode(arena, .{}, "no line"));
}

test "decode allocates nothing for a result whose outputs pass the ratio of DEFLATE" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const coded = try encode(arena_state.allocator(), .{}, test_run);
    const end = std.mem.indexOfScalar(u8, coded, '\n').?;
    const claimed = try std.mem.concat(arena_state.allocator(), u8, &.{ "sapo-result 1 100000000 0 0 1 0\n", coded[end + 1 ..] });
    // An allocator of 64 KiB fails an allocation of the 100 MB that the first line claims.
    var buffer: [64 * 1024]u8 = undefined;
    var small: std.heap.FixedBufferAllocator = .init(&buffer);
    try testing.expectEqual(null, try decode(small.allocator(), .{}, claimed));
}
