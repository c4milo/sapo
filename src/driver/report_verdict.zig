//! The verdict of a proof, from the statuses that CBMC gives its properties (design §7).

const std = @import("std");
const cbmc = @import("cbmc.zig");
const manifest = @import("manifest.zig");
const checks = @import("checks.zig");
const stubs = @import("stubs.zig");

pub const Verdict = enum {
    /// No check fails, and the proof does not set `should_fail`.
    proved,
    /// A check fails, and the proof does not set `should_fail`.
    failed,
    /// A check fails, and the proof sets `should_fail`.
    failed_as_expected,
    /// No check fails, but the proof sets `should_fail`.
    proved_unexpectedly,
    /// No check fails, but no input reaches one of the proof's reach checks (decision 38).
    vacuous,
    /// CBMC gave no result, or a check it could not decide and no check that fails.
    not_decided,

    /// Whether the proof gave the result it expects.
    pub fn passes(verdict: Verdict) bool {
        return verdict == .proved or verdict == .failed_as_expected;
    }

    pub fn text(verdict: Verdict) []const u8 {
        return switch (verdict) {
            .proved => "PROVED",
            .failed => "FAILED",
            .failed_as_expected => "FAILED, as should_fail expects",
            .proved_unexpectedly => "PROVED, but should_fail expects a failure",
            .vacuous => "VACUOUS",
            .not_decided => "NOT DECIDED",
        };
    }
};

/// The verdict of a proof. A check that fails decides the proof, also when CBMC leaves other
/// checks undecided: after a read of freed memory, CBMC decides no check of the value it read
/// (decision 29). A reach check fails when an input reaches it, so it is no failure (decision 38).
pub fn verdict_of(proof: manifest.Proof, outcome: cbmc.Outcome) Verdict {
    if (!outcome.complete) return .not_decided;
    var failed = false;
    var undecided = false;
    for (outcome.properties) |property| {
        if (is_cover(property) or is_reach(property)) continue;
        switch (property.status) {
            .success => {},
            .failure => failed = true,
            .unknown, .other => undecided = true,
        }
    }
    if (failed) return if (proof.should_fail) .failed_as_expected else .failed;
    if (undecided) return .not_decided;
    return passed_verdict(proof, outcome);
}

/// The verdict of a proof whose checks all pass.
fn passed_verdict(proof: manifest.Proof, outcome: cbmc.Outcome) Verdict {
    if (proof.should_fail) return .proved_unexpectedly;
    return if (proof.reach_checks and unreached(proof, outcome) > 0) .vacuous else .proved;
}

/// The count of the reach checks of `proof` that no input reaches.
pub fn unreached(proof: manifest.Proof, outcome: cbmc.Outcome) usize {
    var count: usize = 0;
    for (outcome.properties) |property| {
        if (is_unreached(proof, property)) count += 1;
    }
    return count;
}

/// Whether `property` is a reach check of `proof` that no input reaches. A stub of the proof
/// jumps over the body of the function that it replaces, so no reach check there counts.
pub fn is_unreached(proof: manifest.Proof, property: cbmc.Property) bool {
    if (!is_reach(property) or property.status != .success) return false;
    for (proof.defines) |define| {
        const stubbed = define[0 .. std.mem.indexOfScalar(u8, define, '=') orelse define.len];
        if (std.mem.startsWith(u8, stubbed, stubs.macro_prefix) and std.mem.eql(u8, stubbed[stubs.macro_prefix.len..], property.function)) return false;
    }
    return true;
}

pub fn is_reach(property: cbmc.Property) bool {
    return checks.is_reach(property.check);
}

pub fn is_cover(property: cbmc.Property) bool {
    return std.mem.eql(u8, property.check, checks.cover_check);
}

const testing = std.testing;

test "verdict_of counts a failed cover as found, not as a failure" {
    const cover: cbmc.Property = .{ .id = "f.assertion.1", .check = "cover", .column = 3, .message = "m", .path = "a.zig", .line = 4, .function = "f", .status = .failure, .trace = &.{} };
    const outcome: cbmc.Outcome = .{ .properties = &.{cover}, .errors = &.{}, .complete = true };
    try testing.expectEqual(Verdict.proved, verdict_of(.{ .name = "proof_a", .unwind = null, .should_fail = false }, outcome));
    try testing.expectEqual(Verdict.proved_unexpectedly, verdict_of(.{ .name = "proof_a", .unwind = null, .should_fail = true }, outcome));
}

test "verdict_of lets a failure decide, and gives no verdict for an undecided check alone" {
    const failed: cbmc.Property = .{ .id = "f.pointer_dereference.9", .check = "pointer_dereference", .column = 0, .message = "m", .path = "a.zig", .line = 4, .function = "f", .status = .failure, .trace = &.{} };
    var unknown = failed;
    unknown.status = .unknown;
    var other = failed;
    other.status = .other;
    var held = failed;
    held.status = .success;
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    const expected: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = true };
    for ([_][]const cbmc.Property{ &.{ failed, unknown }, &.{ unknown, failed }, &.{ other, failed, held } }) |properties| {
        const outcome: cbmc.Outcome = .{ .properties = properties, .errors = &.{}, .complete = true };
        try testing.expectEqual(Verdict.failed, verdict_of(proof, outcome));
        try testing.expectEqual(Verdict.failed_as_expected, verdict_of(expected, outcome));
    }
    for ([_][]const cbmc.Property{ &.{ held, unknown }, &.{ other, held } }) |properties| {
        const outcome: cbmc.Outcome = .{ .properties = properties, .errors = &.{}, .complete = true };
        try testing.expectEqual(Verdict.not_decided, verdict_of(proof, outcome));
        try testing.expectEqual(Verdict.not_decided, verdict_of(expected, outcome));
    }
}

test "verdict_of makes a proof vacuous when no input reaches one of its reach checks" {
    const reached: cbmc.Property = .{ .id = "f.assertion.1", .check = "reach", .column = 3, .message = "m", .path = "a.zig", .line = 4, .function = "f", .status = .failure, .trace = &.{} };
    var not_reached = reached;
    not_reached.status = .success;
    var call = not_reached;
    call.check = "reach_call";
    var failed = reached;
    failed.check = "assert";
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    const expected: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = true };
    const unchecked: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .reach_checks = false };
    // A stub of f jumps over the body of f, and a stub of g leaves f alone.
    const stubbed: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .defines = &.{ "SAPO_STUB_g=h", "SAPO_STUB_f=h" } };
    const other: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .defines = &.{"SAPO_STUB_ff=h"} };
    const cases = .{
        .{ &.{reached}, proof, Verdict.proved },
        .{ &.{ reached, not_reached }, proof, Verdict.vacuous },
        .{ &.{call}, proof, Verdict.vacuous },
        .{ &.{ not_reached, failed }, proof, Verdict.failed },
        .{ &.{not_reached}, expected, Verdict.proved_unexpectedly },
        .{ &.{ not_reached, failed }, expected, Verdict.failed_as_expected },
        .{ &.{not_reached}, unchecked, Verdict.proved },
        .{ &.{ not_reached, call }, stubbed, Verdict.proved },
        .{ &.{not_reached}, other, Verdict.vacuous },
    };
    inline for (cases) |case| {
        const outcome: cbmc.Outcome = .{ .properties = case[0], .errors = &.{}, .complete = true };
        try testing.expectEqual(case[2], verdict_of(case[1], outcome));
    }
    try testing.expect(!Verdict.vacuous.passes());
    try testing.expectEqualStrings("VACUOUS", Verdict.vacuous.text());
}

test "verdict_of gives no verdict without a complete result" {
    const outcome: cbmc.Outcome = .{ .properties = &.{}, .errors = &.{"parse error"}, .complete = false };
    try testing.expectEqual(Verdict.not_decided, verdict_of(.{ .name = "proof_a", .unwind = null, .should_fail = false }, outcome));
}
