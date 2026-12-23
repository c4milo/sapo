//! A fast scan in a loop with an invariant (decision 71), in a reader of pairs of strings. The scan
//! compares 16 bytes a pass, with `@bitCast` and `@ctz`. The invariant proves each count of passes at once,
//! so the proof needs no bound for them.

const sapo = @import("sapo");

const block_len = 16;
const Block = @Vector(block_len, u8);

/// The index of the first zero byte at or after `start`, or null. `start` is at most `bytes.len`.
fn find_zero(bytes: []const u8, start: usize) ?usize {
    const zeros: Block = @splat(0);
    var at = start;
    while (bytes.len - at >= block_len) : (at += block_len) {
        const block: Block = bytes[at..][0..block_len].*;
        const equal: u16 = @bitCast(block == zeros);
        if (equal != 0) return at + @ctz(equal);
    }
    while (at < bytes.len) : (at += 1) {
        if (bytes[at] == 0) return at;
    }
    return null;
}

pub const Pair = struct { name: []const u8, value: []const u8 };

/// The pair at `start` of a list. A zero byte ends each name and each value, and an empty name ends the
/// list.
pub fn pair_at(list: []const u8, start: usize) error{NoEnd}!?Pair {
    if (start >= list.len) return error.NoEnd;
    const name_end = find_zero(list, start) orelse return error.NoEnd;
    if (name_end == start) return null;
    const value_end = find_zero(list, name_end + 1) orelse return error.NoEnd;
    return .{ .name = list[start..name_end], .value = list[name_end + 1 .. value_end] };
}

/// Any place of the bytes, so that one check covers each of them.
var place: usize = 0;

/// Whether `place` is outside `bytes[start..end]`, or its byte is no zero.
fn no_zero_between(bytes: []const u8, start: usize, end: usize) bool {
    return place < start or place >= end or bytes[place] != 0;
}

const search = sapo.Contract(find_zero, struct {
    pub fn requires(bytes: []const u8, start: usize) bool {
        return start <= bytes.len;
    }
    pub fn ensures(result: ?usize, bytes: []const u8, start: usize) bool {
        const end = result orelse return no_zero_between(bytes, start, bytes.len);
        return start <= end and end < bytes.len and bytes[end] == 0 and no_zero_between(bytes, start, end);
    }
});

/// Holds before each pass of both loops of `find_zero`.
fn scan_holds(at: usize, bytes: []const u8, start: usize) bool {
    return start <= at and at <= bytes.len and no_zero_between(bytes, start, at);
}

fn bytes_left(at: usize, bytes: []const u8, _: usize) usize {
    return bytes.len - at;
}

/// Checks the contract for each start of a slice of up to 512 bytes.
pub fn proof_search_contract() void {
    var storage: [512]u8 = undefined;
    place = sapo.any(usize);
    search.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize) });
}

pub const proof_search_contract_options: sapo.Options = .{ .solver = .z3, .contract = search.checked, .loop_invariants = &.{
    sapo.loop_invariant(find_zero, scan_holds, .{ .values = &.{ "at", "bytes", "start" }, .decreases = bytes_left }),
    sapo.loop_invariant(find_zero, scan_holds, .{ .loop = 1, .values = &.{ "at", "bytes", "start" }, .decreases = bytes_left }),
} };

/// The strings of a pair are in the list, one after the other, and no zero byte is in them.
pub fn proof_a_pair_holds_no_zero() void {
    var storage: [1024]u8 = undefined;
    const list = sapo.any_slice(u8, &storage);
    const start = sapo.any(usize);
    place = sapo.any(usize);
    const pair = pair_at(list, start) catch return orelse return;
    const value_start = start + pair.name.len + 1;
    sapo.assert(value_start + pair.value.len < list.len, "both strings end in the list");
    if (place < start or place >= value_start + pair.value.len) return;
    if (place < value_start) {
        if (place < value_start - 1) sapo.assert(pair.name[place - start] != 0, "a name holds no zero byte");
    } else {
        sapo.assert(pair.value[place - value_start] != 0, "a value holds no zero byte");
    }
}

pub const proof_a_pair_holds_no_zero_options: sapo.Options = .{ .stubs = &.{search.stub} };

/// A slip: a pass skips the byte after its block.
fn blocks_len(bytes: []const u8) usize {
    const zeros: Block = @splat(0);
    var at: usize = 0;
    while (at + block_len < bytes.len) : (at += block_len + 1) {
        const block: Block = bytes[at..][0..block_len].*;
        if (@reduce(.Or, block == zeros)) break;
    }
    return at;
}

fn blocks_hold(at: usize, bytes: []const u8) bool {
    return at <= bytes.len and no_zero_between(bytes, 0, at);
}

pub fn proof_a_pass_that_skips_a_byte_fails() void {
    var storage: [64]u8 = undefined;
    place = sapo.any(usize);
    _ = blocks_len(sapo.any_slice(u8, &storage));
}

pub const proof_a_pass_that_skips_a_byte_fails_options: sapo.Options = .{
    .should_fail = true,
    .loop_invariants = &.{sapo.loop_invariant(blocks_len, blocks_hold, .{ .values = &.{ "at", "bytes" } })},
};
