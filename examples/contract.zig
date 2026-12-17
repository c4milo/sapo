//! Stubs and contracts (decision 15). A stub makes one proof call a function in place of
//! another. A contract states what a function needs and gives: one proof checks it, and other
//! proofs use its stub in place of the function's body.

const std = @import("std");
const sapo = @import("sapo");

fn scale(value: u8) u8 {
    return value * 2;
}

fn scale_saturated(value: u8) u8 {
    return value *| 2;
}

fn half_of_scaled(value: u8) u8 {
    return scale(value) / 2;
}

/// The same call as `proof_scale_saturated_by_stub`, with no stub: a value of 128 or more
/// overflows in `scale`.
pub fn proof_scale_overflows() void {
    _ = half_of_scaled(sapo.any(u8));
}

pub const proof_scale_overflows_options: sapo.Options = .{ .should_fail = true };

/// The stub applies to this proof alone: `scale` saturates here, so nothing overflows.
pub fn proof_scale_saturated_by_stub() void {
    const value = sapo.any(u8);
    const half = half_of_scaled(value);
    sapo.assert(half <= value, "half of a saturated double is at most the value");
}

pub const proof_scale_saturated_by_stub_options: sapo.Options = .{
    .stubs = &.{sapo.stub(scale, scale_saturated)},
};

fn midpoint(low: usize, high: usize) usize {
    return low + (high - low) / 2;
}

const midpoint_contract = sapo.Contract(midpoint, struct {
    pub fn requires(low: usize, high: usize) bool {
        return low <= high;
    }
    pub fn ensures(result: usize, low: usize, high: usize) bool {
        return low <= result and result <= high;
    }
});

/// Checks the contract of `midpoint` for each pair of arguments that meets `requires`.
pub fn proof_midpoint_contract() void {
    midpoint_contract.check(.{ sapo.any(usize), sapo.any(usize) });
}

pub const proof_midpoint_contract_options: sapo.Options = .{ .contract = midpoint_contract.checked };

/// The index of `wanted` in `values`, which ascend, or null.
fn search(values: []const u32, wanted: u32) ?usize {
    var low: usize = 0;
    var high: usize = values.len;
    while (low < high) {
        const middle = midpoint(low, high - 1);
        if (values[middle] == wanted) return middle;
        if (values[middle] < wanted) low = middle + 1 else high = middle;
    }
    return null;
}

/// Proves `search` with the contract of `midpoint` in place of its body: each middle index in
/// the range keeps the search in bounds and gives a match.
pub fn proof_search_with_midpoint_contract() void {
    var storage: [4]u32 = undefined;
    const values = sapo.any_slice(u32, &storage);
    const wanted = sapo.any(u32);
    if (search(values, wanted)) |index| {
        sapo.assert(values[index] == wanted, "search gives the index of the wanted value");
    }
}

pub const proof_search_with_midpoint_contract_options: sapo.Options = .{
    .unwind = 5,
    .stubs = &.{midpoint_contract.stub},
};

/// The stub asserts `requires`: this caller gives a low above the high.
pub fn proof_caller_breaks_requires() void {
    const low = sapo.any(usize);
    sapo.assume(low > 0);
    _ = midpoint(low, low - 1);
}

pub const proof_caller_breaks_requires_options: sapo.Options = .{
    .should_fail = true,
    .stubs = &.{midpoint_contract.stub},
};

const midpoint_below_high = sapo.Contract(midpoint, struct {
    pub fn requires(low: usize, high: usize) bool {
        return low <= high;
    }
    pub fn ensures(result: usize, low: usize, high: usize) bool {
        _ = low;
        return result < high;
    }
});

/// A contract that does not hold: when the low and the high are equal, so is the result.
pub fn proof_midpoint_below_high_fails() void {
    midpoint_below_high.check(.{ sapo.any(usize), sapo.any(usize) });
}

pub const proof_midpoint_below_high_fails_options: sapo.Options = .{
    .should_fail = true,
    .contract = midpoint_below_high.checked,
};

fn fill(values: []u8, byte: u8) void {
    for (values) |*value| value.* = byte;
}

const fill_contract = sapo.Contract(fill, struct {
    pub fn modifies(values: []u8, byte: u8) struct { []u8 } {
        _ = byte;
        return .{values};
    }
    pub fn ensures(result: void, values: []u8, byte: u8) bool {
        _ = result;
        for (values) |value| {
            if (value != byte) return false;
        }
        return true;
    }
});

pub fn proof_fill_contract() void {
    var storage: [3]u8 = undefined;
    fill_contract.check(.{ sapo.any_slice(u8, &storage), sapo.any(u8) });
}

pub const proof_fill_contract_options: sapo.Options = .{ .unwind = 4, .contract = fill_contract.checked };

/// The stub of `fill` gives the bytes of the slice any value, then keeps only those that meet
/// `ensures`.
pub fn proof_fill_stub_writes_the_slice() void {
    var storage = [_]u8{ 0, 0, 0 };
    fill(&storage, 9);
    sapo.assert(std.mem.allEqual(u8, &storage, 9), "fill writes each byte");
}

pub const proof_fill_stub_writes_the_slice_options: sapo.Options = .{
    .unwind = 4,
    .stubs = &.{fill_contract.stub},
};

/// The stub of `fill` changes the bytes. Without that, no byte would meet `ensures`, the stub
/// would keep no input, and each proof after the call would pass with no check.
pub fn proof_fill_stub_changes_the_slice() void {
    var storage = [_]u8{ 0, 0, 0 };
    fill(&storage, 9);
    sapo.assert(storage[0] == 0, "the stub keeps the old byte");
}

pub const proof_fill_stub_changes_the_slice_options: sapo.Options = .{
    .unwind = 4,
    .should_fail = true,
    .stubs = &.{fill_contract.stub},
};

/// The stub of `midpoint` gives any result that meets `ensures`, not one value: some result is
/// above the low.
pub fn proof_midpoint_stub_gives_any_result() void {
    const low = sapo.any(usize);
    const high = sapo.any(usize);
    sapo.assume(low <= high);
    sapo.assert(midpoint(low, high) == low, "the stub gives the low");
}

pub const proof_midpoint_stub_gives_any_result_options: sapo.Options = .{
    .should_fail = true,
    .stubs = &.{midpoint_contract.stub},
};

/// Adds one to `counter`. `modifies` names the counter, and `old` keeps its value from before
/// the call, so `ensures` can compare the two.
fn bump(counter: *u32) void {
    counter.* +%= 1;
}

const bump_contract = sapo.Contract(bump, struct {
    pub fn modifies(counter: *u32) struct { *u32 } {
        return .{counter};
    }
    pub fn old(counter: *u32) u32 {
        return counter.*;
    }
    pub fn ensures(result: void, before: u32, counter: *u32) bool {
        _ = result;
        return counter.* == before +% 1;
    }
});

pub fn proof_bump_contract() void {
    var counter = sapo.any(u32);
    bump_contract.check(.{&counter});
}

pub const proof_bump_contract_options: sapo.Options = .{ .contract = bump_contract.checked };

/// The stub of `bump` gives the counter any value that meets `ensures`: the value from before
/// the call, plus one.
pub fn proof_bump_twice_with_contract() void {
    const start = sapo.any(u32);
    var counter = start;
    bump(&counter);
    bump(&counter);
    sapo.assert(counter == start +% 2, "two bumps add two");
}

pub const proof_bump_twice_with_contract_options: sapo.Options = .{ .stubs = &.{bump_contract.stub} };

/// A contract with no `modifies` lets its function write only its own locals.
const bump_unnamed = sapo.Contract(bump, struct {
    pub fn ensures(result: void, counter: *u32) bool {
        _ = result;
        _ = counter;
        return true;
    }
});

pub fn proof_bump_without_modifies() void {
    var counter = sapo.any(u32);
    bump_unnamed.check(.{&counter});
}

pub const proof_bump_without_modifies_options: sapo.Options = .{ .should_fail = true, .contract = bump_unnamed.checked };

/// The count of the calls of `bump_counted`.
var bumps: u32 = 0;

/// Writes a global that its contract does not name.
fn bump_counted(counter: *u32) void {
    counter.* +%= 1;
    bumps +%= 1;
}

const bump_counted_contract = sapo.Contract(bump_counted, struct {
    pub fn modifies(counter: *u32) struct { *u32 } {
        return .{counter};
    }
});

pub fn proof_bump_counted_writes_a_global() void {
    var counter = sapo.any(u32);
    bump_counted_contract.check(.{&counter});
}

pub const proof_bump_counted_writes_a_global_options: sapo.Options = .{
    .should_fail = true,
    .contract = bump_counted_contract.checked,
};

/// A proof checks one call of the function under its contract.
pub fn proof_bump_checked_twice() void {
    var counter = sapo.any(u32);
    bump_contract.check(.{&counter});
    bump_contract.check(.{&counter});
}

pub const proof_bump_checked_twice_options: sapo.Options = .{ .should_fail = true, .contract = bump_contract.checked };

/// Clears the first byte of `bytes`. `modifies` names that byte alone, so the stub keeps the
/// others.
fn clear_first(bytes: []u8) void {
    bytes[0] = 0;
}

const clear_first_contract = sapo.Contract(clear_first, struct {
    pub fn requires(bytes: []u8) bool {
        return bytes.len > 0;
    }
    pub fn modifies(bytes: []u8) struct { []u8 } {
        return .{bytes[0..1]};
    }
    pub fn ensures(result: void, bytes: []u8) bool {
        _ = result;
        return bytes[0] == 0;
    }
});

pub fn proof_clear_first_contract() void {
    var storage: [3]u8 = undefined;
    clear_first_contract.check(.{sapo.any_slice(u8, &storage)});
}

pub const proof_clear_first_contract_options: sapo.Options = .{ .unwind = 4, .contract = clear_first_contract.checked };

pub fn proof_clear_first_stub_keeps_the_rest() void {
    var storage = [_]u8{ 5, 6, 7 };
    clear_first(&storage);
    sapo.assert(storage[0] == 0 and storage[1] == 6 and storage[2] == 7, "the stub writes the first byte alone");
}

pub const proof_clear_first_stub_keeps_the_rest_options: sapo.Options = .{
    .unwind = 4,
    .stubs = &.{clear_first_contract.stub},
};

/// Swaps the values behind `left` and `right`. `modifies` names both places, and `old` gives both
/// values from before the call.
fn swap(left: *u32, right: *u32) void {
    const value = left.*;
    left.* = right.*;
    right.* = value;
}

/// The values of `left` and `right` before a call of `swap`.
const SwapValues = struct { u32, u32 };

const swap_contract = sapo.Contract(swap, struct {
    pub fn modifies(left: *u32, right: *u32) struct { *u32, *u32 } {
        return .{ left, right };
    }
    pub fn old(left: *u32, right: *u32) SwapValues {
        return .{ left.*, right.* };
    }
    pub fn ensures(result: void, before: SwapValues, left: *u32, right: *u32) bool {
        _ = result;
        return left.* == before[1] and right.* == before[0];
    }
});

pub fn proof_swap_contract() void {
    var left = sapo.any(u32);
    var right = sapo.any(u32);
    swap_contract.check(.{ &left, &right });
}

pub const proof_swap_contract_options: sapo.Options = .{ .contract = swap_contract.checked };
