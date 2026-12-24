//! A module of generic functions, which `examples/generic.zig` proves with one declaration. The
//! build reads the shape of each parameter from this file, and each function takes a proof for
//! each type of the set (decision 34).

/// The last item of `items`. The slip: an empty slice has no last item, and `items.len - 1`
/// overflows.
pub fn last(comptime T: type, items: []const T) T {
    return items[items.len - 1];
}

/// The last item of `items`, or null when it holds none.
pub fn last_or_null(comptime T: type, items: []const T) ?T {
    if (items.len == 0) return null;
    return items[items.len - 1];
}

/// Whether `value` is even. Zig refuses `%` on a signed integer that can be negative, so this
/// function takes no signed type.
pub fn is_even(value: anytype) bool {
    return value % 2 == 0;
}

/// The first `count` items, or null when `items` holds fewer.
pub fn prefix(comptime count: usize, comptime T: type, items: []const T) ?[count]T {
    if (items.len < count) return null;
    return items[0..count].*;
}

/// The value halfway between `a` and `b`, rounded toward `a`. The type of `b` is the type of `a`,
/// a shape that Sapo does not read, so the set skips this function.
pub fn midpoint(a: anytype, b: @TypeOf(a)) @TypeOf(a) {
    return a + (b - a) / 2;
}
