//! The code that `codec_proofs.zig` proves, in a module of its own, as the README's Install
//! step has it.

/// The point halfway between `low` and `high`. `high` must not be less than `low`.
pub fn midpoint(low: u16, high: u16) u16 {
    return low + (high - low) / 2;
}
