//! The functions that `examples/aliases_names.zig` names from another file.

/// The count of the items of `items` that equal `value`.
pub fn count(comptime T: type, items: []const T, value: T) usize {
    var found: usize = 0;
    for (items) |item| {
        if (item == value) found += 1;
    }
    return found;
}

/// The value halfway between `low` and `high`. The slip: `low + high` overflows when the sum does
/// not fit `T`.
pub fn midpoint(comptime T: type, low: T, high: T) T {
    return (low + high) / 2;
}
