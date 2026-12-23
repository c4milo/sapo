//! Writes the test that runs a failure again under `zig test`, as Kani's concrete playback does
//! (decision 14). The test calls `sapo.replay` with each value that a `sapo_nondet_` function gave
//! on the way to the failure, in the order the proof took them.

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const checks = @import("checks.zig");
const manifest = @import("manifest.zig");

/// The values that the test writes on one line.
pub const values_per_line = 8;

/// The variable CBMC assigns the return value of a `sapo_nondet_` function to.
const value_prefix = @import("rewrite_nondet.zig").value_prefix;

/// Whether a native run can give the failure again: a Zig safety check, an assert and the check of
/// the rule of a type after a call can. CBMC's own checks, such as a pointer check or an unwinding
/// assertion, are not in the native code, and inline assembly runs there as the CPU runs it.
pub fn replays(property: cbmc.Property) bool {
    if (std.mem.eql(u8, property.check, checks.assert_check)) return true;
    if (std.mem.eql(u8, property.check, checks.ensures_check)) return true;
    if (std.mem.eql(u8, property.check, checks.type_invariant_check)) return true;
    // A loop invariant fails on CBMC's abstraction of the loop, which a native run does not give,
    // so its check `loop_invariant` takes no replay.
    for (checks.kinds) |kind| {
        if (std.mem.eql(u8, property.check, kind.check)) return true;
    }
    return false;
}

/// The value of each `sapo_nondet_` call in `trace`, in order, or null when one has no value of
/// at most 64 bits. CBMC gives a bool all the bits of a byte, and any bit set makes it TRUE, so a
/// bool is 1 or 0, as `sapo.any(bool)` reads it in a replay.
pub fn values_of(arena: Allocator, trace: []const cbmc.Step) Allocator.Error!?[]const u64 {
    var values: std.ArrayList(u64) = .empty;
    for (trace) |step| {
        if (step.kind != .assignment or !std.mem.startsWith(u8, step.lhs, value_prefix)) continue;
        if (step.binary.len == 0 or step.binary.len > 64) return null;
        const value = std.fmt.parseInt(u64, step.binary, 2) catch return null;
        const is_bool = std.mem.eql(u8, step.lhs[value_prefix.len..], "bool");
        try values.append(arena, if (is_bool) @intFromBool(value != 0) else value);
    }
    return values.items;
}

/// Writes the test that replays `values` for `proof`. A proof in the struct `namespace` of the
/// proof file is `<namespace>.<name>` in the call (decision 18), and an automatic proof is
/// `<set>.proof("<function>")` (decision 31).
pub fn write(out: *Io.Writer, proof: manifest.Proof, values: []const u64) Io.Writer.Error!void {
    try out.print("    replay: add this test to the proof file, and run it with zig test:\n", .{});
    try out.print("test \"replay {s}\" {{\n", .{proof.name});
    const separator = if (proof.namespace.len == 0) "" else ".";
    try out.print("    sapo.replay({s}{s}", .{ proof.namespace, separator });
    if (proof.automatic_set.len == 0) {
        try out.print("{s}, &.{{", .{proof.name});
    } else {
        try out.print("{s}.proof(\"{s}\"), &.{{", .{ proof.automatic_set, proof.automatic_function });
    }
    if (values.len <= values_per_line) {
        try write_one_line(out, values);
    } else {
        try write_lines(out, values);
    }
    try out.writeAll("}\n");
}

/// Writes the values of the call on its first line: ` 0x1, 0x2 });`.
fn write_one_line(out: *Io.Writer, values: []const u64) Io.Writer.Error!void {
    for (values, 0..) |value, index| try out.print("{s}0x{x}", .{ if (index == 0) " " else ", ", value });
    try out.print("{s}}});\n", .{if (values.len == 0) "" else " "});
}

/// Writes the values of the call with `values_per_line` on each line, each followed by a comma.
fn write_lines(out: *Io.Writer, values: []const u64) Io.Writer.Error!void {
    try out.writeByte('\n');
    var start: usize = 0;
    while (start < values.len) : (start += values_per_line) {
        const end = @min(start + values_per_line, values.len);
        try out.writeAll("        ");
        for (values[start..end], 0..) |value, index| try out.print("{s}0x{x},", .{ if (index == 0) "" else " ", value });
        try out.writeByte('\n');
    }
    try out.writeAll("    });\n");
}

// Tests.

const testing = std.testing;

test "values_of reads each nondet value in order, and nothing else" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const trace: []const cbmc.Step = &.{
        .{ .kind = .assignment, .function = "f", .path = "p.zig", .line = 3, .lhs = "goto_symex$$return_value$$sapo_nondet_u8", .value = "7", .binary = "00000111" },
        .{ .kind = .assignment, .function = "f", .path = "p.zig", .line = 3, .lhs = "x", .value = "9", .binary = "00001001" },
        .{ .kind = .assignment, .function = "f", .path = "p.zig", .line = 4, .lhs = "goto_symex$$return_value$$sapo_nondet_bool", .value = "TRUE", .binary = "00100000" },
        .{ .kind = .assignment, .function = "f", .path = "p.zig", .line = 5, .lhs = "goto_symex$$return_value$$sapo_nondet_bool", .value = "FALSE", .binary = "00000000" },
        .{ .kind = .assignment, .function = "f", .path = "p.zig", .line = 6, .lhs = "goto_symex$$return_value$$sapo_nondet_u8", .value = "32", .binary = "00100000" },
    };
    const values = (try values_of(arena_state.allocator(), trace)).?;
    try testing.expectEqualSlices(u64, &.{ 7, 1, 0, 32 }, values);
}

test "write gives a short replay one line, and a long one a line for each eight values" {
    var buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write(&out, .{ .name = "proof_a", .unwind = null, .should_fail = false }, &.{ 0x80000000, 0x1 });
    try testing.expectEqualStrings(
        \\    replay: add this test to the proof file, and run it with zig test:
        \\test "replay proof_a" {
        \\    sapo.replay(proof_a, &.{ 0x80000000, 0x1 });
        \\}
        \\
    , out.buffered());
    out = .fixed(&buffer);
    try write(&out, .{ .name = "proof_b", .unwind = null, .should_fail = false }, &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9 });
    try testing.expectEqualStrings(
        \\    replay: add this test to the proof file, and run it with zig test:
        \\test "replay proof_b" {
        \\    sapo.replay(proof_b, &.{
        \\        0x1, 0x2, 0x3, 0x4, 0x5, 0x6, 0x7, 0x8,
        \\        0x9,
        \\    });
        \\}
        \\
    , out.buffered());
}

test "replays takes Zig's checks, asserts, ensures and the rule of a type, and leaves out the rest" {
    const base: cbmc.Property = .{ .id = "", .check = "", .column = 0, .message = "", .path = "", .line = 0, .function = "", .status = .failure, .trace = &.{} };
    var property = base;
    property.check = "integer_overflow";
    try testing.expect(replays(property));
    property.check = "assert";
    try testing.expect(replays(property));
    property.check = "ensures";
    try testing.expect(replays(property));
    property.check = "type_invariant";
    try testing.expect(replays(property));
    property.check = "loop_invariant";
    try testing.expect(!replays(property));
    property.check = "pointer_dereference";
    try testing.expect(!replays(property));
    property.check = "unwind";
    try testing.expect(!replays(property));
    property.check = "assembly";
    try testing.expect(!replays(property));
    property.check = "undefined";
    try testing.expect(!replays(property));
}

test "write calls a proof of the struct proofs through the struct" {
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    try write(&out, .{ .name = "proof_secret", .unwind = null, .should_fail = false, .namespace = "proofs" }, &.{0x7});
    try testing.expectEqualStrings(
        \\    replay: add this test to the proof file, and run it with zig test:
        \\test "replay proof_secret" {
        \\    sapo.replay(proofs.proof_secret, &.{ 0x7 });
        \\}
        \\
    , out.buffered());
}

test "write calls an automatic proof through the proof of its set" {
    var buffer: [256]u8 = undefined;
    var out: Io.Writer = .fixed(&buffer);
    const proof: manifest.Proof = .{
        .name = "automatic_average",
        .unwind = 8,
        .should_fail = false,
        .namespace = "proofs",
        .automatic_set = "bytes",
        .automatic_function = "average",
    };
    try write(&out, proof, &.{ 0x80, 0x80 });
    try testing.expectEqualStrings(
        \\    replay: add this test to the proof file, and run it with zig test:
        \\test "replay automatic_average" {
        \\    sapo.replay(proofs.bytes.proof("average"), &.{ 0x80, 0x80 });
        \\}
        \\
    , out.buffered());
}
