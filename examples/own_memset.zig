//! A module that exports a `memset` of its own (decision 68). The `memset` that Zig 0.16 gives a
//! Linux program writes a byte at a time, so a program can export one that writes vectors.
//!
//! A `@memset` of a proof does not call the module's function. It takes CBMC's model, which sets each
//! byte and nothing else. So `proof_fill_is_a_memset` proves that the function does the same.

const sapo = @import("sapo");

/// The bytes that one store writes.
const store_len = 16;

/// C's `memset`: writes the low byte of `value` to `len` bytes at `target`, and returns `target`.
fn fill(target: ?[*]u8, value: c_int, len: usize) callconv(.c) ?[*]u8 {
    const bytes = (target orelse return target)[0..len];
    const byte: u8 = @truncate(@as(c_uint, @bitCast(value)));
    if (len < store_len) {
        for (bytes) |*each| each.* = byte;
        return target;
    }
    const store: @Vector(store_len, u8) = @splat(byte);
    for (0..len / store_len) |index| bytes[index * store_len ..][0..store_len].* = store;
    // The last store overlaps the one before it when `len` is no whole number of stores.
    bytes[len - store_len ..][0..store_len].* = store;
    return target;
}

comptime {
    @export(&fill, .{ .name = "memset" });
}

/// A message that a connection builds, and clears before the next one.
const Message = struct {
    bytes: [64]u8,
    len: usize,

    fn clear(message: *Message) void {
        @memset(message.bytes[0..message.len], 0);
        message.len = 0;
    }
};

pub fn proof_clear_leaves_no_byte() void {
    var message: Message = .{ .bytes = undefined, .len = sapo.any(usize) };
    sapo.assume(message.len <= message.bytes.len);
    const len = message.len;
    message.clear();
    const at = sapo.any(usize);
    if (at < len) sapo.assert(message.bytes[at] == 0, "clear leaves no byte of the message");
}

/// The longest slice that a proof fills, and the bytes of the array that holds it.
const filled_len_max = 40;
const storage_len = 80;

pub const proof_fill_is_a_memset_options: sapo.Options = .{ .unwind = store_len + 1 };
/// `fill` sets each byte of the slice to `value`, and changes no byte after it.
pub fn proof_fill_is_a_memset() void {
    var bytes: [storage_len]u8 = undefined;
    const before = sapo.any(u8);
    const at = sapo.any(usize);
    const len = sapo.any(usize);
    sapo.assume(len <= filled_len_max and at < bytes.len);
    bytes[at] = before;
    const value = sapo.any(u8);
    sapo.assert(fill(&bytes, value, len) == @as(?[*]u8, &bytes), "fill returns its target");
    sapo.assert(bytes[at] == if (at < len) value else before, "fill sets the bytes of the slice alone");
}

/// The slip: no store writes the bytes after the last whole one.
fn fill_whole_stores(target: ?[*]u8, value: c_int, len: usize) callconv(.c) ?[*]u8 {
    const bytes = (target orelse return target)[0..len];
    const store: @Vector(store_len, u8) = @splat(@truncate(@as(c_uint, @bitCast(value))));
    for (0..len / store_len) |index| bytes[index * store_len ..][0..store_len].* = store;
    return target;
}

pub const proof_fill_whole_stores_misses_a_byte_options: sapo.Options = .{ .should_fail = true, .unwind = store_len + 1 };
pub fn proof_fill_whole_stores_misses_a_byte() void {
    var bytes: [storage_len]u8 = @splat(0);
    const len = sapo.any(usize);
    const at = sapo.any(usize);
    sapo.assume(len <= filled_len_max and at < len);
    _ = fill_whole_stores(&bytes, 1, len);
    sapo.assert(bytes[at] == 1, "fill_whole_stores sets each byte");
}
