//! The limits that Sapo refuses in the options of a proof or of an automatic set, and the text of
//! some options in the manifest that the driver reads.

const std = @import("std");
const sapo = @import("sapo.zig");

/// Refuses a limit of a proof's options that CBMC or the driver cannot take.
pub fn check_limits(comptime name: []const u8, comptime options: sapo.Options) void {
    if (options.memory_mib == 0) @compileError("sapo: proof " ++ name ++ " sets .memory_mib to 0; give it the MiB that CBMC may hold, or null");
    if (options.object_bits) |bits| {
        if (bits == 0 or bits > sapo.object_bits_max) {
            @compileError(std.fmt.comptimePrint("sapo: proof {s} sets .object_bits to {d}; CBMC takes 1 to {d}", .{ name, bits, sapo.object_bits_max }));
        }
    }
    check_copy_len("proof " ++ name, options.copy_len_max);
    if (options.undefined_reads == true and (options.loop_invariants.len > 0 or options.contract != null)) @compileError("sapo: proof " ++ name ++ " sets .undefined_reads and has loop invariants or a contract; CBMC's contracts keep no marks of undefined bytes");
    if (options.loop_invariants.len > sapo.loop_invariants_max) {
        @compileError(std.fmt.comptimePrint("sapo: proof {s} has more than {d} loop invariants", .{ name, sapo.loop_invariants_max }));
    }
}

/// The loop invariants of a proof as the manifest writes them: for each one, its loop, its values,
/// the memory it modifies, its decreases and the legal values of its values, joined by `/`, and the
/// invariants by `;`. The decreases is empty for none, 0 for an integer, and else a tuple's fields.
pub fn invariants_text(comptime invariants: []const sapo.LoopInvariant) []const u8 {
    var text: []const u8 = "";
    for (invariants, 0..) |invariant, index| {
        const separator = if (index == 0) "" else ";";
        const decreases = if (invariant.decreases == null) "" else std.fmt.comptimePrint("{d}", .{invariant.decreases_fields});
        text = text ++ std.fmt.comptimePrint("{s}{d}/{s}/{s}/{s}/{s}", .{ separator, invariant.loop, joined(invariant.values), joined(invariant.modifies), decreases, joined(invariant.legal) });
        if (invariant.path.len > 0) text = text ++ "/" ++ invariant.path;
    }
    return text;
}

/// `<index>:<path>` for each stub of a private function, joined by commas (decision 49).
pub fn stub_paths_text(comptime stubs: []const sapo.Stub) []const u8 {
    var text: []const u8 = "";
    for (stubs, 0..) |stub, index| {
        if (stub.original != null) continue;
        const separator = if (text.len == 0) "" else ",";
        text = text ++ std.fmt.comptimePrint("{s}{d}:{s}", .{ separator, index, stub.path });
    }
    return text;
}

fn joined(comptime names: []const []const u8) []const u8 {
    var text: []const u8 = "";
    for (names, 0..) |name, index| text = text ++ (if (index == 0) "" else ",") ++ name;
    return text;
}

/// Refuses a `.copy_len_max` that is 0, or more items than a copy of a proof can take. `owner` is
/// the proof or the set that gives it.
pub fn check_copy_len(comptime owner: []const u8, comptime copy_len_max: ?u32) void {
    const len_max = copy_len_max orelse return;
    if (len_max > 0 and len_max <= sapo.copy_len_limit) return;
    @compileError(std.fmt.comptimePrint("sapo: {s} sets .copy_len_max to {d}; give it 1 to {d}, or null", .{ owner, len_max, sapo.copy_len_limit }));
}

/// The field of the manifest that holds `.copy_len_max`, or no text for a proof without one.
pub fn copy_text(comptime copy_len_max: ?u32) []const u8 {
    const len_max = copy_len_max orelse return "";
    return std.fmt.comptimePrint("copy_len_max={d} ", .{len_max});
}

/// The value of the field `contract=` of the manifest: the count of the places of the contract, or
/// `null` for a proof that checks none, and `:<path>` when a path names the function.
pub fn contract_text(comptime contract: ?sapo.ContractCheck) []const u8 {
    const checked = contract orelse return "null";
    const places = std.fmt.comptimePrint("{d}", .{checked.places_len});
    return if (checked.path.len > 0) places ++ ":" ++ checked.path else places;
}

// Tests.

const testing = std.testing;

test "copy_text gives a field for a set limit alone" {
    try testing.expectEqualStrings("copy_len_max=8 ", comptime copy_text(8));
    try testing.expectEqualStrings("", comptime copy_text(null));
    comptime check_copy_len("proof proof_a", sapo.copy_len_limit);
    comptime check_copy_len("proof proof_a", null);
}

test "contract_text gives the count of the places, and the path of a contract that has one" {
    const spec = struct {
        pub fn ensures(result: u8, value: *u8) bool {
            return result == value.*;
        }
        pub fn modifies(value: *u8) struct { *u8 } {
            return .{value};
        }
    };
    try testing.expectEqualStrings("null", comptime contract_text(null));
    try testing.expectEqualStrings("1:lines.read", comptime contract_text(sapo.Contract("lines.read", spec).checked));
    const named = sapo.Contract(first, spec).checked;
    try testing.expectEqualStrings("1", comptime contract_text(named));
}

fn first(value: *u8) u8 {
    return value.*;
}
