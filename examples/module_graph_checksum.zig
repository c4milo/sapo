//! The sum of the digits of a text: the module that `examples/module_graph.zig` imports. It
//! imports the module `digits`, whose root sits in `examples/module_graph/`.

const digits = @import("digits");

/// The sum of the digits of `text`, or null when a byte is not a digit.
pub fn sum(text: []const u8) ?u32 {
    var total: u32 = 0;
    for (text) |byte| total += digits.value(byte) orelse return null;
    return total;
}

/// The sum of the digits of `text`, through `digits.value_slip`.
pub fn sum_slip(text: []const u8) u32 {
    var total: u32 = 0;
    for (text) |byte| total += digits.value_slip(byte);
    return total;
}
