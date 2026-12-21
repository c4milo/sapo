//! The architectures of a proof build, and the names that CBMC and goto-cc give each one.

/// The architectures that a proof build targets, by their Zig names. CBMC models the same one
/// (decision 7).
pub const Architecture = enum {
    x86_64,
    aarch64,

    /// The name that CBMC's `--arch` takes.
    pub fn cbmc_name(architecture: Architecture) []const u8 {
        return switch (architecture) {
            .x86_64 => "x86_64",
            .aarch64 => "arm64",
        };
    }

    /// The `--target` of goto-cc, which gives the goto program the same architecture. Without it,
    /// goto-cc takes the host's.
    pub fn goto_cc_target(architecture: Architecture) []const u8 {
        return switch (architecture) {
            .x86_64 => "--target=x86_64-linux-gnu",
            .aarch64 => "--target=aarch64-linux-gnu",
        };
    }
};
