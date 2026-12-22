//! The limits of a run of CBMC: the object bits, the time and the memory that a proof's run takes
//! when it sets none, and the errors of a run that passes one.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The object bits of a proof that sets none, when the driver has no `--object-bits`: 16, as
/// Kani's. CBMC's own, 8, allows 256 objects, and a proof over a slice of 31 bytes already needs
/// more (decision 10).
pub const object_bits_default = 16;
/// The object bits of each run of a proof with loop invariants or a contract that sets none, when
/// the driver has no `--object-bits`: 10, then 12, then 16. DFCC's write sets hold arrays of
/// 2^object_bits elements, so each bit costs about twice the time and memory. When CBMC stops with
/// `objects_message`, the driver runs the proof again at the next bits (decision 57).
pub const object_bits_contracts_steps = [_]u32{ 10, 12, 16 };
/// The object bits of the first run of a proof with loop invariants or a contract that sets none.
pub const object_bits_contracts_default = object_bits_contracts_steps[0];

/// The start of CBMC 6.11.0's error when a proof holds more objects than its object bits number:
/// "too many addressed objects: maximum number of objects is set to 2^n=1024 (with n=10); use the
/// `--object-bits n` option to increase the maximum number".
pub const objects_message = "too many addressed objects";

/// The object bits of a proof's run: its own, else the driver's, else the default for its kind.
pub fn object_bits_of(own: ?u32, given: ?u32, has_contracts: bool) u32 {
    return own orelse given orelse if (has_contracts) object_bits_contracts_default else object_bits_default;
}

/// Whether the driver runs a proof again with more object bits when CBMC runs out of objects: a
/// proof with loop invariants or a contract whose bits neither it nor the driver sets (decision
/// 57). A proof with no contract starts at 16, the last step.
pub fn retries_object_bits(own: ?u32, given: ?u32, has_contracts: bool) bool {
    return own == null and given == null and has_contracts;
}

/// The object bits of the next run of a proof that ran out of objects at `bits`, or null when
/// `bits` is at the last step or past it.
pub fn next_object_bits(bits: u32) ?u32 {
    for (object_bits_contracts_steps) |step| {
        if (step > bits) return step;
    }
    return null;
}

/// Whether `errors`, CBMC's error messages of a run, say that the proof ran out of objects.
pub fn ran_out_of_objects(errors: []const []const u8) bool {
    for (errors) |text| {
        if (std.mem.indexOf(u8, text, objects_message) != null) return true;
    }
    return false;
}

/// The default of `--timeout`: 600 s. A loop whose count depends on an input, in a proof with no
/// `.unwind`, keeps CBMC running with no end (decision 11).
pub const timeout_seconds_default = 600;

/// The error of a proof that CBMC did not decide in its time.
pub const timeout_message = "no result before the time limit: give .unwind to each loop whose count depends on an input, or pass a larger --timeout";

/// The default of `--memory`: 4096 MiB for each run of CBMC (decision 19).
pub const memory_mib_default = 4096;

/// The error of a proof whose run of CBMC passed its memory limit. Its argument is the limit in
/// MiB.
pub const memory_message = "stopped at the memory limit of {d} MiB: give each loop a smaller .unwind, or set a larger .memory_mib or --memory";

/// What `memory_message` adds for a proof that checks every path in one formula (decision 55).
pub const memory_paths_hint = ", or set .paths = true to check each path apart";

/// The error of a proof whose run of CBMC passed its limit of `memory_mib`, with the hint of
/// `.paths` for a proof that checks every path in one formula.
pub fn memory_text(arena: Allocator, memory_mib: u32, paths: bool) Allocator.Error![]const u8 {
    const text = try std.fmt.allocPrint(arena, memory_message, .{memory_mib});
    if (paths) return text;
    return std.mem.concat(arena, u8, &.{ text, memory_paths_hint });
}

/// Why a run gave no result, when CBMC wrote no error that says it.
pub const no_report_message = "CBMC ended with no report that sapo can read";

/// `errors`, the errors of a run with no result, and `stderr`, what CBMC wrote beside its report. A
/// run with neither gives `no_report_message`, so each run with no result has a reason.
pub fn with_reason(arena: Allocator, errors: []const []const u8, stderr: []const u8) Allocator.Error![]const []const u8 {
    if (stderr.len == 0 and errors.len > 0) return errors;
    return std.mem.concat(arena, []const u8, &.{ errors, &.{if (stderr.len > 0) stderr else no_report_message} });
}

const testing = std.testing;

test "object_bits_of takes the proof's bits, then the driver's, then the default of its kind" {
    try testing.expectEqual(10, object_bits_of(10, 14, true));
    try testing.expectEqual(14, object_bits_of(null, 14, true));
    try testing.expectEqual(object_bits_contracts_default, object_bits_of(null, null, true));
    try testing.expectEqual(object_bits_default, object_bits_of(null, null, false));
}

test "retries_object_bits holds for a proof with contracts whose bits nothing sets" {
    try testing.expect(retries_object_bits(null, null, true));
    try testing.expect(!retries_object_bits(10, null, true));
    try testing.expect(!retries_object_bits(null, 12, true));
    try testing.expect(!retries_object_bits(null, null, false));
}

test "next_object_bits gives the next step, and null at the last" {
    try testing.expectEqual(10, object_bits_contracts_default);
    try testing.expectEqual(12, next_object_bits(10).?);
    try testing.expectEqual(16, next_object_bits(12).?);
    try testing.expectEqual(12, next_object_bits(11).?);
    try testing.expectEqual(null, next_object_bits(16));
    try testing.expectEqual(null, next_object_bits(20));
}

test "ran_out_of_objects reads CBMC's error of too few object bits" {
    const out_of_objects = "too many addressed objects: maximum number of objects is set to 2^n=1024 (with n=10); use the `--object-bits n` option to increase the maximum number";
    try testing.expect(ran_out_of_objects(&.{ "a parse error", out_of_objects }));
    try testing.expect(!ran_out_of_objects(&.{ "a parse error", timeout_message }));
    try testing.expect(!ran_out_of_objects(&.{}));
}

test "memory_text names .paths for a proof that checks every path in one formula" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("stopped at the memory limit of 512 MiB: give each loop a smaller .unwind, or set a larger .memory_mib or --memory, or set .paths = true to check each path apart", try memory_text(arena, 512, false));
    try testing.expectEqualStrings("stopped at the memory limit of 512 MiB: give each loop a smaller .unwind, or set a larger .memory_mib or --memory", try memory_text(arena, 512, true));
}

test "with_reason gives each run with no result a reason" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualDeep(&[_][]const u8{no_report_message}, try with_reason(arena, &.{}, ""));
    try testing.expectEqualDeep(&[_][]const u8{"parse error"}, try with_reason(arena, &.{"parse error"}, ""));
    try testing.expectEqualDeep(&[_][]const u8{ "parse error", "killed" }, try with_reason(arena, &.{"parse error"}, "killed"));
}
