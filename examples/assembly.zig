//! Proofs over inline assembly (decision 9). A barrier, an empty template whose output is tied to
//! its input, copies its input, and sapo models it. Each other `asm` makes the proof fail where it
//! reaches it.

const builtin = @import("builtin");
const sapo = @import("sapo");

/// `value` through a barrier that keeps the optimizer from moving it.
fn kept(value: u32) u32 {
    return asm (""
        : [ret] "=r" (-> u32),
        : [value] "0" (value),
    );
}

/// The low 32 bits of the CPU's counter: an instruction sapo cannot model.
fn ticks() u32 {
    return switch (builtin.cpu.arch) {
        .x86_64 => ticks_x86_64(),
        .aarch64 => ticks_aarch64(),
        else => @compileError("the example reads the counter of x86-64 and aarch64 alone"),
    };
}

/// The time-stamp counter of x86-64.
fn ticks_x86_64() u32 {
    return asm volatile ("rdtsc"
        : [low] "={eax}" (-> u32),
        :
        : .{ .edx = true });
}

/// The virtual counter of aarch64.
fn ticks_aarch64() u32 {
    const count = asm volatile ("mrs %[count], cntvct_el0"
        : [count] "=r" (-> u64),
    );
    return @truncate(count);
}

pub fn proof_barrier_keeps_its_value() void {
    const value = sapo.any(u32);
    sapo.assert(kept(value) == value, "the barrier gives its input back");
}

pub fn proof_instruction_fails_the_proof() void {
    _ = ticks();
}

pub const proof_instruction_fails_the_proof_options: sapo.Options = .{ .should_fail = true };
