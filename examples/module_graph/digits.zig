//! The value of a decimal digit: the module that `examples/module_graph_checksum.zig` imports.
//! Its root sits in a directory of its own, as the root of each module of a larger project does.

/// The value of the digit `byte`, or null for a byte that is not a digit.
pub fn value(byte: u8) ?u8 {
    if (byte < '0' or byte > '9') return null;
    return byte - '0';
}

/// The value of the digit `byte`. The slip: it takes each byte for a digit, so a byte below `'0'`
/// overflows.
pub fn value_slip(byte: u8) u8 {
    return byte - '0';
}
