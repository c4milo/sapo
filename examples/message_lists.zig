//! A message with two lists, as a binary protocol holds them: a count, then that many items. Each
//! list takes a `for` loop, and `sapo.passes` tells its invariant how many items are written.

const std = @import("std");
const sapo = @import("sapo");

/// The bytes of a value start at `start` of the payload. A `len` of -1 is a null, with no bytes.
pub const Value = struct { start: u32, len: i32 };

pub const Message = struct { formats: []const u16, values: []const Value };

pub const ParseError = error{ TooShort, TooManyItems, BadFormat, BadLength, BytesLeft };

/// Reads the formats, of two bytes each, and then the values, each a length and its bytes.
pub fn parse(payload: []const u8, formats: []u16, values: []Value) ParseError!Message {
    var at: usize = 0;
    const formats_count = try take_count(payload, &at, formats.len);
    for (formats[0..formats_count]) |*format| {
        if (payload.len - at < 2) return error.TooShort;
        format.* = std.mem.readInt(u16, payload[at..][0..2], .big);
        at += 2;
        if (format.* > 1) return error.BadFormat;
    }
    const values_count = try take_count(payload, &at, values.len);
    for (values[0..values_count]) |*value| {
        if (payload.len - at < 4) return error.TooShort;
        const len = std.mem.readInt(i32, payload[at..][0..4], .big);
        at += 4;
        value.* = .{ .start = @intCast(at), .len = len };
        if (len == -1) continue;
        if (len < 0) return error.BadLength;
        if (len > payload.len - at) return error.TooShort;
        at += @intCast(len);
    }
    if (at != payload.len) return error.BytesLeft;
    return .{ .formats = formats[0..formats_count], .values = values[0..values_count] };
}

fn take_count(payload: []const u8, at: *usize, count_max: usize) ParseError!usize {
    if (payload.len - at.* < 2) return error.TooShort;
    const count = std.mem.readInt(u16, payload[at.*..][0..2], .big);
    at.* += 2;
    return if (count > count_max) error.TooManyItems else count;
}

/// The bytes of a value that `parse` gave, or null.
pub fn bytes_of(value: Value, payload: []const u8) ?[]const u8 {
    if (value.len == -1) return null;
    return payload[value.start..][0..@intCast(value.len)];
}

/// The slip: a null has the length -1, which is no count of bytes.
fn bytes_of_slip(value: Value, payload: []const u8) []const u8 {
    return payload[value.start..][0..@intCast(value.len)];
}

/// Any index. An invariant for this one item holds for each item, since a proof takes every index.
var item: usize = 0;

/// Holds before each pass over the formats: each format that the loop read is 0 or 1.
fn formats_hold(passes: usize, at: usize, payload: []const u8, formats: []u16) bool {
    return at <= payload.len and (item >= passes or item >= formats.len or formats[item] <= 1);
}

/// Holds before each pass over the values: each value that the loop read is in the payload.
fn values_hold(passes: usize, at: usize, payload: []const u8, values: []Value) bool {
    return at <= payload.len and (item >= passes or item >= values.len or is_inside(values[item], payload));
}

fn is_inside(value: Value, payload: []const u8) bool {
    return value.start <= payload.len and value.len >= -1 and value.len <= payload.len - value.start;
}

const parse_invariants = [_]sapo.LoopInvariant{
    sapo.loop_invariant(parse, formats_hold, .{
        .values = &.{ sapo.passes, "at", "payload", "formats" },
        .modifies = &.{"formats"},
    }),
    sapo.loop_invariant(parse, values_hold, .{
        .loop = 1,
        .values = &.{ sapo.passes, "at", "payload", "values" },
        .modifies = &.{"values"},
    }),
};

/// The most bytes of a payload, and the most items of a list, in the proofs.
const payload_len_max = 256;
const items_max = 16;

/// After `parse`, each format is known and each value has its bytes in the payload, for each
/// payload of up to 256 bytes.
pub fn proof_each_item_is_checked() void {
    var storage: [payload_len_max]u8 = undefined;
    var formats: [items_max]u16 = undefined;
    var values: [items_max]Value = undefined;
    const payload = sapo.any_slice(u8, &storage);
    item = sapo.any(usize);
    const message = parse(payload, &formats, &values) catch return;
    if (item < message.formats.len) sapo.assert(message.formats[item] <= 1, "the format is known");
    if (item < message.values.len) _ = bytes_of(message.values[item], payload);
}

pub const proof_each_item_is_checked_options: sapo.Options = .{ .loop_invariants = &parse_invariants };

pub fn proof_bytes_of_slip() void {
    var storage: [payload_len_max]u8 = undefined;
    var formats: [items_max]u16 = undefined;
    var values: [items_max]Value = undefined;
    const payload = sapo.any_slice(u8, &storage);
    item = sapo.any(usize);
    const message = parse(payload, &formats, &values) catch return;
    if (item < message.values.len) _ = bytes_of_slip(message.values[item], payload);
}

pub const proof_bytes_of_slip_options: sapo.Options = .{
    .should_fail = true,
    .loop_invariants = &parse_invariants,
};
