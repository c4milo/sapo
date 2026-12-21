//! The limits of a run of CBMC: the object bits, the time and the memory that a proof's run takes
//! when it sets none, and the errors of a run that passes one.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The object bits of a proof that sets none, when the driver has no `--object-bits`: 16, as
/// Kani's. CBMC's own, 8, allows 256 objects, and a proof over a slice of 31 bytes already needs
/// more (decision 10).
pub const object_bits_default = 16;
/// The object bits of a proof with loop invariants or a contract that sets none, when the driver
/// has no `--object-bits`. DFCC's write sets hold arrays of 2^object_bits elements, so 16 bits
/// cost ten times the time and memory of 12 (decision 10).
pub const object_bits_contracts_default = 12;

/// The object bits of a proof's run: its own, else the driver's, else the default for its kind.
pub fn object_bits_of(own: ?u32, given: ?u32, has_contracts: bool) u32 {
    return own orelse given orelse if (has_contracts) object_bits_contracts_default else object_bits_default;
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

const testing = std.testing;

test "object_bits_of takes the proof's bits, then the driver's, then the default of its kind" {
    try testing.expectEqual(10, object_bits_of(10, 14, true));
    try testing.expectEqual(14, object_bits_of(null, 14, true));
    try testing.expectEqual(object_bits_contracts_default, object_bits_of(null, null, true));
    try testing.expectEqual(object_bits_default, object_bits_of(null, null, false));
}

test "memory_text names .paths for a proof that checks every path in one formula" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("stopped at the memory limit of 512 MiB: give each loop a smaller .unwind, or set a larger .memory_mib or --memory, or set .paths = true to check each path apart", try memory_text(arena, 512, false));
    try testing.expectEqualStrings("stopped at the memory limit of 512 MiB: give each loop a smaller .unwind, or set a larger .memory_mib or --memory", try memory_text(arena, 512, true));
}
