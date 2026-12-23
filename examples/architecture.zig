//! Code that differs by architecture (decision 7). Sapo builds the proofs for one architecture,
//! x86-64 unless the `.architecture` of `add_proofs` names aarch64, and CBMC models the same one.
//! A `c_char` shows the difference: it is signed on x86-64 and unsigned on aarch64.

const builtin = @import("builtin");
const sapo = @import("sapo");

/// Whether `byte`, read as a `c_char`, widens to a negative `c_int`.
fn is_negative(byte: u8) bool {
    const char: c_char = @bitCast(byte);
    const widened: c_int = char;
    return widened < 0;
}

/// Whether the `char` of the target holds a negative value for a byte of 0x80 or more.
const char_is_signed = builtin.cpu.arch == .x86_64;

pub fn proof_c_char_has_the_sign_of_the_target() void {
    const byte = sapo.any(u8);
    sapo.assert(is_negative(byte) == (char_is_signed and byte >= 0x80), "a c_char has the sign of the target's char");
}

/// The count of the numbers below `limit`, one at a time.
fn count_below(limit: u8) u8 {
    var total: u8 = 0;
    var index: u8 = 0;
    while (index < limit) : (index += 1) {
        total += 1;
    }
    return total;
}

fn count_below_holds(index: u8, limit: u8, total: u8) bool {
    return index <= limit and total == index;
}

/// The proof above, in a proof with a loop invariant. Such a proof takes other steps, which
/// compile the C to a goto program (decision 21), and the goto program models the same
/// architecture.
pub fn proof_c_char_has_the_sign_of_the_target_beside_a_loop_invariant() void {
    const byte = sapo.any(u8);
    sapo.assert(count_below(byte) == byte, "the count is the limit");
    sapo.assert(is_negative(byte) == (char_is_signed and byte >= 0x80), "a c_char has the sign of the target's char");
}

pub const proof_c_char_has_the_sign_of_the_target_beside_a_loop_invariant_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_below, count_below_holds, .{ .values = &.{ "index", "limit", "total" } }),
} };
