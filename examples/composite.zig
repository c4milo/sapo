//! Composite inputs in the report (decision 46). An input of a struct, an array, a slice, an
//! optional, an error union, an enum or a union is one line of the report, as a Zig value: a field
//! by its name, an enum by its tag, bytes as a string literal, and a slice up to its length.

const std = @import("std");
const sapo = @import("sapo");

/// The largest body that the store takes, in bytes.
const size_max = 512;
/// The bytes of each key of the store.
const key_len = 3;

const Method = enum(u8) { get, put, delete };

/// A request to a store of keys of `key_len` bytes.
const Request = struct {
    method: Method,
    key: [key_len]u8,
    /// The size of the body, or null for a request that has no body.
    size: ?u16,
};

/// Whether the store runs `request`. A get runs. A put runs with a body of up to `size_max`
/// bytes. A delete runs on each key but "cfg". The slip: a put of `size_max` bytes does not run.
fn runs(request: Request) bool {
    return switch (request.method) {
        .get => true,
        .put => if (request.size) |size| size < size_max else false,
        .delete => !std.mem.eql(u8, &request.key, "cfg"),
    };
}

pub fn proof_put_needs_a_body() void {
    const request = sapo.any(Request);
    if (request.method == .put and request.size == null) sapo.assert(!runs(request), "a put with no body does not run");
}

pub const proof_put_up_to_the_largest_body_runs_options: sapo.Options = .{ .should_fail = true };
pub fn proof_put_up_to_the_largest_body_runs() void {
    const request = sapo.any(Request);
    sapo.assume(request.method == .put and request.size != null and request.size.? <= size_max);
    sapo.assert(runs(request), "a put of up to size_max bytes runs");
}

/// The value of a key of the store, or null for a key that the store does not hold. The slip:
/// the store compares the start of each key alone.
fn lookup(key: []const u8) ?u16 {
    const keys = [_]*const [key_len]u8{ "cfg", "log" };
    for (keys, 0..) |known, index| {
        if (std.mem.startsWith(u8, known, key)) return @intCast(index);
    }
    return null;
}

pub const proof_lookup_takes_whole_keys_options: sapo.Options = .{ .should_fail = true, .unwind = key_len + 1 };
pub fn proof_lookup_takes_whole_keys() void {
    var storage: [key_len]u8 = undefined;
    const key = sapo.any_slice(u8, &storage);
    if (lookup(key) != null) sapo.assert(key.len == key_len, "the store finds only a whole key");
}

test "replay proof_put_up_to_the_largest_body_runs" {
    sapo.replay(proof_put_up_to_the_largest_body_runs, &.{ 0x1, 0x63, 0x66, 0x67, 0x1, 0x200 });
}
