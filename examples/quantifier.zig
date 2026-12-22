//! Facts about each item of a slice (decision 59). `sapo.forall` and `sapo.exists` call a predicate
//! at each index below a length. A long slice takes one free index in their place.

const sapo = @import("sapo");

/// The most items of the slices of these proofs.
const len_max = 8;

/// The index of the first item with the value, or null.
fn index_of(items: []const u8, value: u8) ?usize {
    for (items, 0..) |item, index| if (item == value) return index;
    return null;
}

/// What a predicate reads: a function in Zig cannot read the locals around it, so the proof gives
/// them as one value.
const Search = struct { items: []const u8, value: u8 };

fn is_value(search: Search, index: usize) bool {
    return search.items[index] == search.value;
}

fn is_other(search: Search, index: usize) bool {
    return search.items[index] != search.value;
}

pub fn proof_index_of_gives_the_first() void {
    var storage: [len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const search: Search = .{ .items = items, .value = sapo.any(u8) };
    if (index_of(items, search.value)) |found| {
        sapo.assert(is_value(search, found), "the item at the index has the value");
        sapo.assert(sapo.forall(len_max, found, search, is_other), "no item before the index has the value");
    } else {
        sapo.assert(!sapo.exists(len_max, items.len, search, is_value), "no item has the value");
    }
}

pub const proof_index_of_gives_the_first_options: sapo.Options = .{ .unwind = len_max + 1 };

/// Whether the item is at least the item before it.
fn ascends(items: []const u8, index: usize) bool {
    return index == 0 or items[index - 1] <= items[index];
}

/// The index of an item with the value, or null. The items ascend.
fn binary_search(items: []const u8, value: u8) ?usize {
    var low: usize = 0;
    var high: usize = items.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (items[middle] == value) return middle;
        if (items[middle] < value) low = middle + 1 else high = middle;
    }
    return null;
}

/// The most passes of `binary_search` over `len_max` items, and one more.
const search_unwind = 5;

/// Items that ascend, and one of them has the value: the search must find it.
pub fn proof_binary_search_finds_the_value() void {
    var storage: [len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const search: Search = .{ .items = items, .value = sapo.any(u8) };
    sapo.assume(sapo.forall(len_max, items.len, items, ascends));
    sapo.assume(sapo.exists(len_max, items.len, search, is_value));
    const found = binary_search(items, search.value) orelse items.len;
    sapo.assert(found < items.len and is_value(search, found), "the search finds the value");
}

pub const proof_binary_search_finds_the_value_options: sapo.Options = .{ .unwind = search_unwind };

/// The same proof with no order of the items, which the search needs.
pub fn proof_binary_search_of_any_items() void {
    var storage: [len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const search: Search = .{ .items = items, .value = sapo.any(u8) };
    sapo.assume(sapo.exists(len_max, items.len, search, is_value));
    const found = binary_search(items, search.value) orelse items.len;
    sapo.assert(found < items.len and is_value(search, found), "the search finds the value");
}

pub const proof_binary_search_of_any_items_options: sapo.Options = .{ .unwind = search_unwind, .should_fail = true };

/// A slice of more items than the quantifier takes: the proof fails, and proves nothing less.
pub fn proof_len_above_len_max() void {
    var storage: [len_max + 1]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    sapo.assume(sapo.forall(len_max, items.len, items, ascends));
}

pub const proof_len_above_len_max_options: sapo.Options = .{ .should_fail = true };

/// Writes the value to each item.
fn fill(items: []u8, value: u8) void {
    var index: usize = 0;
    while (index < items.len) : (index += 1) items[index] = value;
}

/// Each item before `index` has the value.
fn fill_holds(index: usize, items: []u8, value: u8) bool {
    return index <= items.len and sapo.forall(len_max, index, Search{ .items = items, .value = value }, is_value);
}

pub fn proof_fill_by_an_invariant() void {
    var storage: [len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const value = sapo.any(u8);
    fill(items, value);
    sapo.assert(sapo.forall(len_max, items.len, Search{ .items = items, .value = value }, is_value), "each item has the value");
}

pub const proof_fill_by_an_invariant_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(fill, fill_holds, .{ .values = &.{ "index", "items", "value" }, .modifies = &.{"items"} }),
} };

const fill_contract = sapo.Contract(fill, struct {
    pub fn ensures(_: void, items: []u8, value: u8) bool {
        return sapo.forall(len_max, items.len, Search{ .items = items, .value = value }, is_value);
    }
    pub fn modifies(items: []u8, _: u8) struct { []u8 } {
        return .{items};
    }
});

pub fn proof_fill_contract() void {
    var storage: [len_max]u8 = undefined;
    fill_contract.check(.{ sapo.any_slice(u8, &storage), sapo.any(u8) });
}

pub const proof_fill_contract_options: sapo.Options = .{ .unwind = len_max + 1, .contract = fill_contract.checked };

/// The most items of the long slice, which no quantifier of `len_max` items takes.
const long_len_max = 512;

/// The free index: the proof gives it any value, and nothing changes it after that.
var chosen: usize = 0;

/// The item at the free index has the value, once the loop has passed it.
fn fill_holds_at_chosen(index: usize, items: []u8, value: u8) bool {
    return index <= items.len and (chosen >= index or items[chosen] == value);
}

/// CBMC checks each value of `chosen`, so the last assertion holds for each item.
pub fn proof_fill_a_long_slice() void {
    var storage: [long_len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const value = sapo.any(u8);
    chosen = sapo.any(usize);
    sapo.assume(chosen < items.len);
    fill(items, value);
    sapo.assert(items[chosen] == value, "each item has the value");
}

pub const proof_fill_a_long_slice_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(fill, fill_holds_at_chosen, .{ .values = &.{ "index", "items", "value" }, .modifies = &.{"items"} }),
} };

test "replay proof_binary_search_of_any_items" {
    sapo.replay(proof_binary_search_of_any_items, &.{
        0xe5, 0x1,  0xe4, 0xe4, 0x65, 0xed, 0x20, 0x65,
        0x5,  0xe5,
    });
}

test "replay proof_len_above_len_max" {
    sapo.replay(proof_len_above_len_max, &.{
        0x0, 0xc1, 0x80, 0x23, 0x2, 0x1, 0x0, 0x0,
        0x0, 0x9,
    });
}
