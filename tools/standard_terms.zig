//! The check behind the CLAUDE.md rule that a name uses the standard term, such as `idle_timeout_ns`
//! and not `silence_ns`.
//!
//! Run: `zig build lint`, which passes build.zig, src, examples and tools. The rule and its list of
//! words are pepegrillo's `standard_terms`.

const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;

const Rule = lint.rules.standard_terms.Rule(.{ .scope = .{ .extensions = &.{".zig"} } });

const Linter = lint.Linter(.{Rule});

pub fn main(init: std.process.Init) !void {
    return Linter.main(init);
}

// Tests.

const testing = std.testing;
const harness = lint.harness;

test "standard-terms refuses a made-up word" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/driver/main.zig", "const silence_ns = 1;");
    try harness.expect_messages(findings, &.{
        "\"silence_ns\" holds \"silence\": use the standard term, such as timeout or idle",
    });
}
