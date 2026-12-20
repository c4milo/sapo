//! Loop termination (decision 47). A loop invariant proves what holds after a loop ends, but not
//! that it ends. `.decreases` gives a value that falls on each pass: an unsigned integer, or a
//! tuple of them. CBMC checks that a pass lowers it, so the loop ends. CBMC orders a tuple by its
//! first field, then by the next.

const sapo = @import("sapo");

/// The index of the first item that is at least `target`, by halves. `items` is sorted.
fn lower_bound(items: []const u32, target: u32) usize {
    var low: usize = 0;
    var high: usize = items.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (items[middle] < target) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    return low;
}

/// The same search with a slip: when the middle item is too small, it keeps the middle in place
/// of the item after it. With one item left and that item too small, the loop never ends.
fn lower_bound_slow(items: []const u32, target: u32) usize {
    var low: usize = 0;
    var high: usize = items.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (items[middle] < target) {
            low = middle;
        } else {
            high = middle;
        }
    }
    return low;
}

fn search_holds(low: usize, high: usize, items: []const u32) bool {
    return low <= high and high <= items.len;
}

/// The items that the search has left to look at.
fn search_falls(low: usize, high: usize, items: []const u32) usize {
    _ = items;
    return high - low;
}

pub const proof_lower_bound_ends_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(lower_bound, search_holds, .{ .values = &.{ "low", "high", "items" }, .decreases = search_falls }),
} };
pub fn proof_lower_bound_ends() void {
    var storage: [8]u32 = undefined;
    const items = sapo.any_slice(u32, &storage);
    sapo.assert(lower_bound(items, sapo.any(u32)) <= items.len, "the bound is at most the count of items");
}

pub const proof_lower_bound_slow_ends_options: sapo.Options = .{ .should_fail = true, .loop_invariants = &.{
    sapo.loop_invariant(lower_bound_slow, search_holds, .{ .values = &.{ "low", "high", "items" }, .decreases = search_falls }),
} };
pub fn proof_lower_bound_slow_ends() void {
    var storage: [8]u32 = undefined;
    const items = sapo.any_slice(u32, &storage);
    sapo.assert(lower_bound_slow(items, sapo.any(u32)) <= items.len, "the bound is at most the count of items");
}

/// The cells of each row.
const cells = 4;

/// The cells of `rows` rows, one cell on each pass of one loop. When a row ends, `cell` goes back
/// to 0, so `cells - cell` rises. The pair `.{ rows - row, cells - cell }` still falls.
fn count_grid(rows: u32) u64 {
    var total: u64 = 0;
    var row: u32 = 0;
    var cell: u32 = 0;
    while (row < rows) {
        total += 1;
        cell += 1;
        if (cell == cells) {
            cell = 0;
            row += 1;
        }
    }
    return total;
}

fn grid_holds(row: u32, cell: u32, rows: u32, total: u64) bool {
    const inside = (row < rows and cell < cells) or (row == rows and cell == 0);
    return inside and total == @as(u64, row) * cells + cell;
}

fn grid_falls(row: u32, cell: u32, rows: u32, total: u64) struct { u32, u32 } {
    _ = total;
    return .{ rows - row, cells - cell };
}

/// The same pair in the other order, which rises when a row ends.
fn grid_falls_by_cell(row: u32, cell: u32, rows: u32, total: u64) struct { u32, u32 } {
    _ = total;
    return .{ cells - cell, rows - row };
}

pub const proof_count_grid_ends_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_grid, grid_holds, .{ .values = &.{ "row", "cell", "rows", "total" }, .decreases = grid_falls }),
} };
pub fn proof_count_grid_ends() void {
    const rows = sapo.any(u32);
    sapo.assert(count_grid(rows) == @as(u64, rows) * cells, "each row has four cells");
}

pub const proof_count_grid_by_cell_options: sapo.Options = .{ .should_fail = true, .loop_invariants = &.{
    sapo.loop_invariant(count_grid, grid_holds, .{ .values = &.{ "row", "cell", "rows", "total" }, .decreases = grid_falls_by_cell }),
} };
pub fn proof_count_grid_by_cell() void {
    const rows = sapo.any(u32);
    sapo.assert(count_grid(rows) == @as(u64, rows) * cells, "each row has four cells");
}
