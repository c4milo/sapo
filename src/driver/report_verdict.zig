//! The verdict of a proof, from the statuses that CBMC gives its properties (design §7).

const std = @import("std");
const cbmc = @import("cbmc.zig");
const manifest = @import("manifest.zig");
const checks = @import("checks.zig");

pub const Verdict = enum {
    /// No check fails, and the proof does not set `should_fail`.
    proved,
    /// A check fails, and the proof does not set `should_fail`.
    failed,
    /// A check fails, and the proof sets `should_fail`.
    failed_as_expected,
    /// No check fails, but the proof sets `should_fail`.
    proved_unexpectedly,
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
            .not_decided => "NOT DECIDED",
        };
    }
};

/// The verdict of a proof. A check that fails decides the proof, also when CBMC leaves other
/// checks undecided: after a read of freed memory, CBMC decides no check of the value it read
/// (decision 29).
pub fn verdict_of(proof: manifest.Proof, outcome: cbmc.Outcome) Verdict {
    if (!outcome.complete) return .not_decided;
    var failed = false;
    var undecided = false;
    for (outcome.properties) |property| {
        if (is_cover(property)) continue;
        switch (property.status) {
            .success => {},
            .failure => failed = true,
            .unknown, .other => undecided = true,
        }
    }
    if (failed) return if (proof.should_fail) .failed_as_expected else .failed;
    if (undecided) return .not_decided;
    return if (proof.should_fail) .proved_unexpectedly else .proved;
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

test "verdict_of gives no verdict without a complete result" {
    const outcome: cbmc.Outcome = .{ .properties = &.{}, .errors = &.{"parse error"}, .complete = false };
    try testing.expectEqual(Verdict.not_decided, verdict_of(.{ .name = "proof_a", .unwind = null, .should_fail = false }, outcome));
}
