//! Automatic proofs (decision 31): one declaration proves each public function of a module, for
//! each value of its arguments. The proof of `average` finds its slip, and the report names
//! each input after its argument.

const sapo = @import("sapo");

/// A proof of each public function of `automatic_bytes.zig` but `at`, whose index the caller
/// keeps below the length.
pub const bytes = sapo.automatic(@import("automatic_bytes.zig"), .{ .exclude = &.{"at"} });

test "replay automatic_average" {
    sapo.replay(bytes.proof("average"), &.{ 0x80, 0x80 });
}
