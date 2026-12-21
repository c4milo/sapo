//! The contract of a recursive function (decision 56). While `check` runs `skip`, each call of
//! `skip` that it makes, through `skip_group` too, takes the contract's stub: the stub checks
//! `requires` and `decreases`, and gives any result that meets `ensures`. CBMC then checks one
//! level of the recursion, for every input, and the contract covers every depth.

const sapo = @import("sapo");

/// The byte that opens a group of values, and the byte that closes it. Each byte below
/// `group_open` is a value of its own.
const group_open = 0x80;
const group_close = 0x81;
/// The most groups that `skip` enters, one inside another.
const depth_max = 8;

/// The end of the value that starts at `position` in `bytes`, or null when the bytes end inside it,
/// when a group is deeper than `depth_max`, or at a byte that is no value.
fn skip(bytes: []const u8, position: usize, depth: u8) ?usize {
    if (position >= bytes.len) return null;
    const tag = bytes[position];
    if (tag < group_open) return position + 1;
    if (tag != group_open) return null;
    return skip_group(bytes, position + 1, depth);
}

/// The end of the group whose values start at `start`, after its close.
fn skip_group(bytes: []const u8, start: usize, depth: u8) ?usize {
    if (depth == depth_max) return null;
    var at = start;
    while (at < bytes.len) {
        if (bytes[at] == group_close) return at + 1;
        at = skip(bytes, at, depth + 1) orelse return null;
    }
    return null;
}

/// The groups left above `depth`. Each inner call enters one more group, so the value falls.
fn groups_left(bytes: []const u8, position: usize, depth: u8) u8 {
    _ = bytes;
    _ = position;
    return depth_max -| depth;
}

const skip_contract = sapo.Contract(skip, struct {
    pub fn requires(bytes: []const u8, position: usize, depth: u8) bool {
        return position <= bytes.len and depth <= depth_max;
    }
    pub fn ensures(result: ?usize, bytes: []const u8, position: usize, depth: u8) bool {
        _ = depth;
        const end = result orelse return true;
        return position < end and end <= bytes.len;
    }
    pub const decreases = groups_left;
});

/// Proves the contract for any 8 bytes, at any position and depth. A proof that runs the whole
/// recursion would follow each depth of each group.
pub fn proof_skip_contract() void {
    var storage: [8]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    skip_contract.check(.{ bytes, sapo.any(usize), sapo.any(u8) });
}

pub const proof_skip_contract_options: sapo.Options = .{ .unwind = 9, .contract = skip_contract.checked };

/// Without its check of the depth, `skip_group` calls `skip` past `depth_max`, and the stub's
/// `requires` fails at that call.
fn skip_unbounded(bytes: []const u8, position: usize, depth: u8) ?usize {
    if (position >= bytes.len) return null;
    if (bytes[position] < group_open) return position + 1;
    if (bytes[position] != group_open) return null;
    var at = position + 1;
    while (at < bytes.len) {
        if (bytes[at] == group_close) return at + 1;
        at = skip_unbounded(bytes, at, depth + 1) orelse return null;
    }
    return null;
}

/// The bytes left after `position`. Each inner call starts past the position of its caller, so the
/// value falls even where the depth does not stop the recursion.
fn bytes_left(bytes: []const u8, position: usize, depth: u8) usize {
    _ = depth;
    return bytes.len -| position;
}

const unbounded_contract = sapo.Contract(skip_unbounded, struct {
    pub fn requires(bytes: []const u8, position: usize, depth: u8) bool {
        return position <= bytes.len and depth <= depth_max;
    }
    pub fn ensures(result: ?usize, bytes: []const u8, position: usize, depth: u8) bool {
        _ = depth;
        const end = result orelse return true;
        return position < end and end <= bytes.len;
    }
    pub const decreases = bytes_left;
});

pub fn proof_skip_unbounded_fails() void {
    var storage: [4]u8 = undefined;
    unbounded_contract.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize), sapo.any(u8) });
}

pub const proof_skip_unbounded_fails_options: sapo.Options = .{
    .unwind = 5,
    .should_fail = true,
    .contract = unbounded_contract.checked,
};

/// The depth grows at each inner call, so it gives no value that falls: `decreases` fails at the
/// call, and the proof shows nothing about the end of the recursion.
const rising_contract = sapo.Contract(skip, struct {
    pub fn requires(bytes: []const u8, position: usize, depth: u8) bool {
        return position <= bytes.len and depth <= depth_max;
    }
    pub fn decreases(bytes: []const u8, position: usize, depth: u8) u8 {
        _ = bytes;
        _ = position;
        return depth;
    }
});

pub fn proof_skip_rising_fails() void {
    var storage: [4]u8 = undefined;
    rising_contract.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize), sapo.any(u8) });
}

pub const proof_skip_rising_fails_options: sapo.Options = .{
    .unwind = 5,
    .should_fail = true,
    .contract = rising_contract.checked,
};

/// A call through a pointer does not take the stub. DFCC then finds the recursive call of the
/// function under the contract, and the proof fails as `[contract]`.
var count_down_call: *const fn (u8) u8 = &count_down;

fn count_down(count: u8) u8 {
    if (count == 0) return 0;
    return count_down_call(count - 1);
}

const count_down_contract = sapo.Contract(count_down, struct {
    pub fn ensures(result: u8, count: u8) bool {
        _ = count;
        return result == 0;
    }
});

pub fn proof_count_down_through_a_pointer_fails() void {
    count_down_contract.check(.{sapo.any(u8)});
}

pub const proof_count_down_through_a_pointer_fails_options: sapo.Options = .{
    .should_fail = true,
    .contract = count_down_contract.checked,
};
