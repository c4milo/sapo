//! The replay tests of the examples, and the name of the part that each one takes: a table of
//! `checks.zig`, in a file of its own. Only sapo's own `zig build examples` reads it.

const std = @import("std");
const checks = @import("checks.zig");

/// The stem of the file of the replay check `replay`, a dot and the name of its proof. Each check
/// takes its test through `names.replay_filters`, as `add_replays` takes a part (decision 54).
pub fn replay_part(allocator: std.mem.Allocator, replay: anytype) []const u8 {
    return std.fmt.allocPrint(allocator, "{s}.{s}", .{ std.fs.path.stem(replay.file), replay.test_name["replay ".len..] }) catch @panic("OOM");
}

/// The replay tests that `zig build examples` runs. Each replay must stop at the failure that its
/// proof found. A test runs with no build protocol, so its panic reaches stderr.
pub const replays = [_]struct { file: []const u8, test_name: []const u8, panic: []const u8, module: ?checks.ExampleModule = null, private_imports: []const []const u8 = &.{} }{
    .{ .file = "examples/replay.zig", .test_name = "replay proof_midpoint_naive_overflows", .panic = "panic: integer overflow" },
    .{ .file = "examples/replay.zig", .test_name = "replay proof_value_is_not_seven", .panic = "panic: sapo.assert: the value is not 7" },
    .{ .file = "examples/replay.zig", .test_name = "replay proof_midpoint_below_high_fails", .panic = "panic: sapo.Contract: the result meets the ensures of the contract" },
    .{ .file = "examples/private.zig", .test_name = "replay proof_sum_narrow_overflows", .panic = "panic: integer overflow" },
    .{ .file = "examples/private_import.zig", .test_name = "replay proof_short_len_slip_overflows", .panic = "panic: integer does not fit in destination type", .module = checks.text_module, .private_imports = &.{"text"} },
    .{ .file = "examples/automatic.zig", .test_name = "replay automatic_average", .panic = "panic: integer overflow" },
    .{ .file = "examples/automatic_contracts.zig", .test_name = "replay automatic_last", .panic = "panic: sapo.Contract: the result meets the ensures of the contract" },
    .{ .file = "examples/sentinel.zig", .test_name = "replay automatic_copy_terminated", .panic = "panic: index out of bounds: index 4, len 4" },
    .{ .file = "examples/inputs.zig", .test_name = "replay proof_magnitude", .panic = "panic: integer overflow" },
    .{ .file = "examples/inputs.zig", .test_name = "replay proof_refund", .panic = "panic: integer overflow" },
    .{ .file = "examples/type_values.zig", .test_name = "replay automatic_narrow", .panic = "panic: sapo: narrow breaks the invariant of argument 1" },
    .{ .file = "examples/type_methods.zig", .test_name = "replay automatic_Counter_add", .panic = "panic: sapo: Counter.add breaks the invariant of argument 1" },
    .{ .file = "examples/automatic_slices.zig", .test_name = "replay automatic_pseudo_count", .panic = "panic: index out of bounds: index 0, len 0" },
    .{ .file = "examples/generic.zig", .test_name = "replay automatic_last_u8", .panic = "panic: integer overflow" },
    .{ .file = "examples/aliases.zig", .test_name = "replay automatic_midpoint_u8", .panic = "panic: integer overflow" },
    .{ .file = "examples/floats.zig", .test_name = "replay proof_percent_byte", .panic = "panic: integer part of floating point value out of bounds" },
    .{ .file = "examples/remainder.zig", .test_name = "replay proof_wrap_degrees_below_turn", .panic = "panic: sapo.assert: the wrapped angle is less than 360" },
    .{ .file = "examples/formatting.zig", .test_name = "replay proof_content_length_short", .panic = "panic: attempt to unwrap error" },
    .{ .file = "examples/composite.zig", .test_name = "replay proof_put_up_to_the_largest_body_runs", .panic = "panic: sapo.assert: a put of up to size_max bytes runs" },
    .{ .file = "examples/quantifier.zig", .test_name = "replay proof_binary_search_of_any_items", .panic = "panic: sapo.assert: the search finds the value" },
    .{ .file = "examples/quantifier.zig", .test_name = "replay proof_len_above_len_max", .panic = "panic: sapo.assert: the length of a quantifier is at most its len_max" },
    // The replay builds the module for the host, in Debug, so the overflow panics (decision 48).
    .{ .file = "examples/module_target.zig", .test_name = "replay proof_bytes_of_words_overflows", .panic = "panic: integer overflow", .module = checks.machine_module },
};
