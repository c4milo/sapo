//! A module that reads its target and its mode from `builtin`. The build of
//! `examples/module_target.zig` makes it for 32-bit x86 Linux, in ReleaseFast, as a project's build
//! gives each module its target and its mode (decision 48).

const builtin = @import("builtin");

/// The architecture that the module builds for.
pub const architecture = builtin.cpu.arch;

/// The mode that the module builds in.
pub const mode = builtin.mode;

/// The bytes of a pointer of the target that the module builds for.
pub const word_bytes = @divExact(builtin.target.ptrBitWidth(), 8);

/// The bytes of `count` words. The slip: a count of more than a `usize` of bytes holds overflows.
pub fn bytes_of_words(count: usize) usize {
    return count * word_bytes;
}
