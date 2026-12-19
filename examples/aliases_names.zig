//! A module that names its functions through declarations, which `examples/aliases.zig` proves
//! with one declaration. The build follows each declaration to its function, in this file or in
//! the file it imports, and reads the shape of each parameter there (decision 41).

const parts = @import("aliases_parts.zig");

/// The first item of `items`, or null when it holds none. The function is private, and this public
/// declaration names it.
pub const first_or_null = firstOrNull;

fn firstOrNull(comptime T: type, items: []const T) ?T {
    if (items.len == 0) return null;
    return items[0];
}

/// The count of the items of `items` that equal `value`, from the file of `parts`.
pub const count = parts.count;

/// The value halfway between `low` and `high`, from the same file, through its `@import`.
pub const midpoint = @import("aliases_parts.zig").midpoint;

/// A range of values. The type states its rule, so the set proves its functions too.
pub const Range = struct {
    low: u8,
    high: u8,

    pub fn sapo_invariant(range: Range) bool {
        return range.low <= range.high;
    }

    /// Whether `value` is in the range. This public declaration names a private function.
    pub const has = contains;

    fn contains(range: Range, value: anytype) bool {
        return range.low <= value and value <= range.high;
    }
};
