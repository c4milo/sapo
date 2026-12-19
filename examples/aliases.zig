//! Automatic proofs of the functions that a module names through declarations (decision 41). The
//! build follows a name, a field access or an `@import` to each function, and reads the shape of
//! each parameter there. Each proof takes the name of the declaration.

const sapo = @import("sapo");

/// A proof of each public function of `aliases_names.zig`, and of `Range.has`, for `u8`.
pub const names = sapo.automatic(@import("aliases_names.zig"), .{ .types = &.{u8} });

test "replay automatic_midpoint_u8" {
    sapo.replay(names.proof("midpoint(u8)"), &.{ 0x80, 0x81 });
}
