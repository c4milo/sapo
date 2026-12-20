//! Proofs of a module that the build makes for another target, in another mode (decision 48). The
//! proofs build each module that they import for the architecture that CBMC models, in Debug. The
//! replay tests build it for the host, in Debug. So the module's `builtin` gives what the proofs
//! prove, whatever target and mode its build names.

const std = @import("std");
const builtin = @import("builtin");
const sapo = @import("sapo");
const machine = @import("module_target_machine");

pub fn proof_module_builds_for_the_proofs_architecture() void {
    sapo.assert(machine.architecture == builtin.cpu.arch, "the module builds for the proofs' architecture");
}

pub fn proof_module_builds_in_debug() void {
    sapo.assert(machine.mode == .Debug, "the module builds in Debug");
}

/// The most words whose bytes a `usize` holds, on the architecture of the proofs.
const words_max = std.math.maxInt(usize) / @sizeOf(usize);

pub fn proof_word_is_a_usize() void {
    const count = sapo.any(usize);
    sapo.assume(count <= words_max);
    sapo.assert(machine.bytes_of_words(count) == count * @sizeOf(usize), "a word of the module is a usize");
}

pub const proof_bytes_of_words_overflows_options: sapo.Options = .{ .should_fail = true };
pub fn proof_bytes_of_words_overflows() void {
    _ = machine.bytes_of_words(sapo.any(usize));
}

test "replay proof_bytes_of_words_overflows" {
    sapo.replay(proof_bytes_of_words_overflows, &.{0x2000000000000000});
}
