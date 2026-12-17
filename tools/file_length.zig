//! The check behind the CLAUDE.md rule that a hand-written file stays at or under 500 lines, its
//! tests included (decision 16 as amended on 2026-12-17).
//!
//! Run: `zig build lint`, which passes build.zig, src, examples and tools. The rule is pepegrillo's
//! `file_length`. It counts lines as an editor numbers them, and reports a `.zig` file over the
//! limit once, at the first line past it:
//!
//!     path:line:1: error: [file-length] LINES lines, over the 500-line limit; split the file
//!
//! It reads no Markdown, since the lint step passes no document.

const std = @import("std");
const pepegrillo = @import("pepegrillo");
const lint = pepegrillo.lint;
const file_length = lint.rules.file_length;

/// The most lines a hand-written file may hold.
pub const lines_max: u32 = 500;

/// The configuration: each `.zig` file that the lint step passes.
pub const config: file_length.Config = .{
    .scope = .{ .extensions = &.{".zig"} },
    .lines_max = lines_max,
    .message_suffix = "; split the file",
};

const Rule = file_length.Rule(config);

const Linter = lint.Linter(.{Rule});

pub fn main(init: std.process.Init) !void {
    return Linter.main(init);
}

// Tests.

const testing = std.testing;
const harness = lint.harness;

/// One line of a fixture. A comment line, so that a fixture is also a file that parses.
const fixture_line = "//\n";

const at_limit: [:0]const u8 = fixture_line ** lines_max;
const over_limit: [:0]const u8 = fixture_line ** (lines_max + 1);

test "file-length passes a file of 500 lines" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/driver/main.zig", at_limit);
    try harness.expect_messages(findings, &.{});
}

test "file-length flags a file of 501 lines, at line 501" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const findings = try harness.run(arena_state.allocator(), Rule, "src/driver/main.zig", over_limit);
    try harness.expect_messages(findings, &.{"501 lines, over the 500-line limit; split the file"});
    try testing.expectEqual(lines_max + 1, findings[0].line);
}

test "file-length reads each .zig file, build.zig included, and no Markdown" {
    try testing.expect(config.scope.applies("build.zig"));
    try testing.expect(config.scope.applies("src/sapo.zig"));
    try testing.expect(config.scope.applies("examples/private.zig"));
    try testing.expect(config.scope.applies("tools/file_length.zig"));
    try testing.expect(!config.scope.applies("docs/design.md"));
}
