//! Proofs over inline assembly (decision 9). A barrier, an empty template whose output is tied to
//! its input, copies its input, and sapo models it. Each other `asm` makes the proof fail where it
//! reaches it.

const sapo = @import("sapo");

/// `value` through a barrier that keeps the optimizer from moving it.
fn kept(value: u32) u32 {
    return asm (""
        : [ret] "=r" (-> u32),
        : [value] "0" (value),
    );
}

/// The time-stamp counter's low 32 bits: an instruction sapo cannot model.
fn ticks() u32 {
    return asm volatile ("rdtsc"
        : [low] "={eax}" (-> u32),
        :
        : .{ .edx = true });
}

pub fn proof_barrier_keeps_its_value() void {
    const value = sapo.any(u32);
    sapo.assert(kept(value) == value, "the barrier gives its input back");
}

pub fn proof_instruction_fails_the_proof() void {
    _ = ticks();
}

pub const proof_instruction_fails_the_proof_options: sapo.Options = .{ .should_fail = true };
