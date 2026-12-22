//! Loop invariants (decision 21). A loop invariant lets CBMC prove a loop for every count of
//! passes, with no `.unwind`. CBMC checks that the invariant holds when the loop starts, and that
//! one pass keeps it. Then it goes on after the loop with only the invariant and the exit
//! condition. A function `holds` gives the invariant, from the values of the loop that
//! `.values` names. The loop may write only its own locals and the memory that `.modifies`
//! names.

const sapo = @import("sapo");

/// The count of the numbers below `limit`, one at a time.
fn count_below(limit: u32) u64 {
    var total: u64 = 0;
    var index: u32 = 0;
    while (index < limit) : (index += 1) {
        total += 1;
    }
    return total;
}

fn count_below_holds(index: u32, limit: u32, total: u64) bool {
    return index <= limit and total == index;
}

/// Without the invariant, CBMC must unwind the loop up to 2^32 times.
pub fn proof_count_below_is_limit() void {
    const limit = sapo.any(u32);
    sapo.assert(count_below(limit) == limit, "the count is the limit");
}

pub const proof_count_below_is_limit_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_below, count_below_holds, .{ .values = &.{ "index", "limit", "total" } }),
} };

/// The most passes of `count_passes`. A global keeps its first value in a proof with loop
/// invariants, as in each other proof.
var passes_max: u32 = 10;

fn count_passes() u32 {
    var index: u32 = 0;
    while (index < passes_max) : (index += 1) {}
    return index;
}

fn count_passes_holds(index: u32) bool {
    return index <= 10;
}

pub fn proof_count_passes_reads_a_global() void {
    sapo.assert(count_passes() == 10, "the loop runs passes_max passes");
}

pub const proof_count_passes_reads_a_global_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_passes, count_passes_holds, .{ .values = &.{"index"} }),
} };

/// An invariant that says too little: it does not tie `total` to `index`. After the loop, CBMC
/// knows nothing of `total`, so `total += 1` can overflow and the count can differ from the
/// limit.
fn count_below_weak_holds(index: u32, limit: u32) bool {
    return index <= limit;
}

pub fn proof_count_below_weak_invariant() void {
    const limit = sapo.any(u32);
    sapo.assert(count_below(limit) == limit, "the count is the limit");
}

pub const proof_count_below_weak_invariant_options: sapo.Options = .{ .should_fail = true, .loop_invariants = &.{
    sapo.loop_invariant(count_below, count_below_weak_holds, .{ .values = &.{ "index", "limit" } }),
} };

/// An invariant that is off by one: when the last pass ends, `index` is equal to `limit`. So the
/// last pass of the loop breaks the invariant.
fn count_below_off_by_one_holds(index: u32, limit: u32, total: u64) bool {
    return index < limit and total == index;
}

pub fn proof_count_below_off_by_one() void {
    const limit = sapo.any(u32);
    sapo.assert(count_below(limit) == limit, "the count is the limit");
}

pub const proof_count_below_off_by_one_options: sapo.Options = .{ .should_fail = true, .loop_invariants = &.{
    sapo.loop_invariant(count_below, count_below_off_by_one_holds, .{ .values = &.{ "index", "limit", "total" } }),
} };

/// Writes `value` to each byte of `bytes`.
fn fill(bytes: []u8, value: u8) void {
    var index: usize = 0;
    while (index < bytes.len) : (index += 1) {
        bytes[index] = value;
    }
}

fn fill_holds(index: usize, bytes: []u8) bool {
    return index <= bytes.len;
}

/// The loop writes the memory of `bytes`, so `.modifies` names it.
pub fn proof_fill_stays_in_bounds() void {
    var buffer: [64]u8 = undefined;
    const len = sapo.any(usize);
    sapo.assume(len <= buffer.len);
    fill(buffer[0..len], 7);
}

pub const proof_fill_stays_in_bounds_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(fill, fill_holds, .{ .values = &.{ "index", "bytes" }, .modifies = &.{"bytes"} }),
} };

/// The same loop, with no `.modifies`: CBMC refuses each write to `bytes`.
pub fn proof_fill_without_modifies() void {
    var buffer: [64]u8 = undefined;
    const len = sapo.any(usize);
    sapo.assume(len <= buffer.len);
    fill(buffer[0..len], 7);
}

pub const proof_fill_without_modifies_options: sapo.Options = .{ .should_fail = true, .loop_invariants = &.{
    sapo.loop_invariant(fill, fill_holds, .{ .values = &.{ "index", "bytes" } }),
} };

/// Four cells in each row. CBMC cannot unwind a loop inside a loop with an invariant, so the
/// inner loop has an invariant too. `.loop` counts the loops of the function in the order of the
/// source: the outer loop is 0, and the inner loop is 1.
fn count_cells(rows: u32) u64 {
    var total: u64 = 0;
    var row: u32 = 0;
    while (row < rows) : (row += 1) {
        var cell: u32 = 0;
        while (cell < 4) : (cell += 1) {
            total += 1;
        }
    }
    return total;
}

fn rows_holds(row: u32, rows: u32, total: u64) bool {
    return row <= rows and total == @as(u64, row) * 4;
}

fn cells_holds(cell: u32, row: u32, rows: u32, total: u64) bool {
    return cell <= 4 and row < rows and total == @as(u64, row) * 4 + cell;
}

pub fn proof_count_cells() void {
    const rows = sapo.any(u32);
    sapo.assert(count_cells(rows) == @as(u64, rows) * 4, "each row has four cells");
}

pub const proof_count_cells_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_cells, rows_holds, .{ .loop = 0, .values = &.{ "row", "rows", "total" } }),
    sapo.loop_invariant(count_cells, cells_holds, .{ .loop = 1, .values = &.{ "cell", "row", "rows", "total" } }),
} };

/// The most bytes of the buffer that `proof_fill_gives_each_byte` fills.
const filled_len = 16;

fn all_equal(bytes: []const u8, value: u8) bool {
    for (bytes) |byte| if (byte != value) return false;
    return true;
}

/// Each byte before `index` has the value. The slice becomes a slice of constant bytes for the
/// call, which is a `memcpy` in the C, both here and in the proof (design §10).
fn fill_holds_each_byte(index: usize, bytes: []u8, value: u8) bool {
    return index <= bytes.len and all_equal(bytes[0..index], value);
}

pub fn proof_fill_gives_each_byte() void {
    var buffer: [filled_len]u8 = undefined;
    const bytes = sapo.any_slice(u8, &buffer);
    const value = sapo.any(u8);
    fill(bytes, value);
    sapo.assert(all_equal(bytes, value), "each byte has the value");
}

pub const proof_fill_gives_each_byte_options: sapo.Options = .{ .unwind = filled_len + 1, .loop_invariants = &.{
    sapo.loop_invariant(fill, fill_holds_each_byte, .{ .values = &.{ "index", "bytes", "value" }, .modifies = &.{"bytes"} }),
} };

const Light = enum { red, green, amber };

/// The light after `count` changes, whether it changed, and the changes modulo 32.
fn light_after(count: u32) struct { Light, bool, u5 } {
    var index: u32 = 0;
    var light: Light = .red;
    var changed = false;
    var low: u5 = 0;
    while (index < count) : (index += 1) {
        light = switch (light) {
            .red => .green,
            .green => .amber,
            .amber => .red,
        };
        changed = true;
        low +%= 1;
    }
    return .{ light, changed, low };
}

fn light_holds(index: u32, count: u32, light: Light, changed: bool, low: u5) bool {
    _ = .{ light, changed, low };
    return index <= count;
}

/// The invariant says nothing of the light, of the bool and of the `u5`. After the loop each one
/// holds a value of its type, so the `switch` finds a name.
pub fn proof_light_has_a_name() void {
    const light, const changed, const low = light_after(sapo.any(u32));
    const code: u8 = switch (light) {
        .red => 1,
        .green => 2,
        .amber => 3,
    };
    const other = sapo.any(bool);
    sapo.assert(code >= 1 and code <= 3, "the light has a name");
    sapo.assert((changed == other) or (changed == !other), "the bool is true or false");
    sapo.assert(@as(u32, low) + 1 <= 32, "the u5 is below 32");
}

pub const proof_light_has_a_name_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(light_after, light_holds, .{ .values = &.{ "index", "count", "light", "changed", "low" } }),
} };
