//! Automatic proofs of generic functions (decision 34). Each `comptime` type parameter and each
//! `anytype` parameter takes each type of `.types`, and an integer `comptime` parameter takes 2.
//! The path of each proof holds its types, as `last(u8)`.

const sapo = @import("sapo");

/// A proof of each instance of each public function of `generic_items.zig`. `last` takes `u8`
/// alone, and the set leaves out `is_even(i16)`, which does not compile.
pub const items = sapo.automatic(@import("generic_items.zig"), .{
    .types = &.{ u8, i16 },
    .types_of = &.{.{ "last", &.{u8} }},
    .exclude = &.{"is_even(i16)"},
});

test "replay automatic_last_u8" {
    sapo.replay(items.proof("last(u8)"), &.{ 0x0, 0x0, 0x0, 0x0, 0x0 });
}
