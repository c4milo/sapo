//! The check behind the CLAUDE.md rule that a function stays at cognitive complexity 15 or less.
//!
//! Run: `zig build lint`, which passes `--max 15`, build.zig, src, examples and tools.
//!
//! The scorer is pepegrillo's (decision 16): SonarSource Cognitive Complexity mapped onto Zig, with
//! each function and each `test` block scored. It prints one line for each declaration over the
//! threshold, in the form of a Zig compiler error:
//!
//!     path:line:column: error: [cognitive-complexity] name scored SCORE (max N)
//!
//! It prints a summary line when no declaration is over it. The threshold and the paths come from
//! build.zig, so this entry point configures nothing.

const std = @import("std");
const pepegrillo = @import("pepegrillo");

pub fn main(init: std.process.Init) !void {
    return pepegrillo.complexity.main(init);
}
