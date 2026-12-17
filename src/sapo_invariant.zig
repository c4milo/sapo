//! Loop invariants (decision 21), as Kani's `#[kani::loop_invariant]` and `#[kani::loop_modifies]`
//! give them.
//!
//! A loop invariant is a fact that holds when a loop starts and after each pass of the loop. CBMC
//! checks the two, and then proves the code after the loop for every count of passes, with no
//! unwind bound. A proof names the invariant in its options, so the code under proof imports
//! nothing from sapo:
//!
//! ```zig
//! fn count_below_holds(index: u32, n: u32, total: u64) bool {
//!     return index <= n and total == index;
//! }
//!
//! pub const proof_count_options: sapo.Options = .{ .loop_invariants = &.{
//!     sapo.loop_invariant(count_below, count_below_holds, .{ .values = &.{ "index", "n", "total" } }),
//! } };
//! ```

const std = @import("std");

/// The most loop invariants of one proof. The driver runs one step of CBMC's tools for each
/// function `holds`, so this bounds the steps of a run.
pub const loop_invariants_max = 16;
/// The most values that one invariant takes, and the most names of its `.modifies`.
pub const values_max = 16;
/// The longest name of a value.
pub const name_len_max = 64;

/// One loop invariant of a proof, which `loop_invariant` makes.
pub const LoopInvariant = struct {
    /// The function that holds the loop.
    function: *const anyopaque,
    /// The function that gives true when the invariant holds.
    holds: *const anyopaque,
    loop: u32,
    values: []const []const u8,
    modifies: []const []const u8,
};

pub const LoopInvariantOptions = struct {
    /// The loop of the function, counted from 0 in the order of the source. A loop inside another
    /// counts after the outer loop. An `inline` loop does not count.
    loop: u32 = 0,
    /// The names of the values that `holds` takes, in its order: a parameter of the function, or
    /// a `var` or `const` that the function declares before the loop.
    values: []const []const u8 = &.{},
    /// The names of the slices and pointers whose memory the loop writes. The loop may write the
    /// whole object that each one points into. A write to other memory fails the proof.
    modifies: []const []const u8 = &.{},
};

/// The invariant `holds` of a loop of `function`. `holds` takes the values that `options.values`
/// names and gives a `bool`. It must not write memory other than its own locals: CBMC cannot
/// check that, so the driver checks it in the C, and refuses a `holds` that does.
pub fn loop_invariant(comptime function: anytype, comptime holds: anytype, comptime options: LoopInvariantOptions) LoopInvariant {
    comptime {
        check_function(@TypeOf(function));
        check_holds(@TypeOf(holds), options.values.len);
        check_names("values", options.values);
        check_names("modifies", options.modifies);
        return .{
            .function = @ptrCast(&function),
            .holds = @ptrCast(&holds),
            .loop = options.loop,
            .values = options.values,
            .modifies = options.modifies,
        };
    }
}

fn check_function(comptime Function: type) void {
    const info = switch (@typeInfo(Function)) {
        .@"fn" => |known| known,
        else => @compileError("sapo: a loop invariant names the function that holds the loop, not a " ++ @typeName(Function)),
    };
    if (info.is_generic) @compileError("sapo: a loop invariant cannot name a generic function; name one instance of it");
}

fn check_holds(comptime Holds: type, comptime values_len: usize) void {
    const info = switch (@typeInfo(Holds)) {
        .@"fn" => |known| known,
        else => @compileError("sapo: the holds of a loop invariant is a function, not a " ++ @typeName(Holds)),
    };
    if (info.is_generic or info.is_var_args) @compileError("sapo: the holds of a loop invariant cannot be generic");
    if (info.return_type != bool) @compileError("sapo: the holds of a loop invariant gives a bool");
    if (info.params.len != values_len) @compileError(std.fmt.comptimePrint(
        "sapo: the holds of a loop invariant takes {d} values, and .values names {d}",
        .{ info.params.len, values_len },
    ));
    if (values_len > values_max) @compileError(std.fmt.comptimePrint("sapo: a loop invariant takes at most {d} values", .{values_max}));
}

/// Refuses a name that is not a Zig identifier, and a name that the list holds twice. The
/// manifest joins the names with commas, so a name holds no other byte.
fn check_names(comptime field: []const u8, comptime names: []const []const u8) void {
    if (names.len > values_max) @compileError(std.fmt.comptimePrint("sapo: .{s} of a loop invariant names more than {d} values", .{ field, values_max }));
    for (names, 0..) |name, index| {
        if (!is_identifier(name)) @compileError("sapo: ." ++ field ++ " of a loop invariant names '" ++ name ++ "', which is not a Zig identifier");
        for (names[0..index]) |earlier| {
            if (std.mem.eql(u8, earlier, name)) @compileError("sapo: ." ++ field ++ " of a loop invariant names " ++ name ++ " twice");
        }
    }
}

fn is_identifier(name: []const u8) bool {
    if (name.len == 0 or name.len > name_len_max) return false;
    if (std.ascii.isDigit(name[0])) return false;
    for (name) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return true;
}

test "is_identifier takes a Zig identifier and refuses other text" {
    try std.testing.expect(is_identifier("index"));
    try std.testing.expect(is_identifier("_total2"));
    try std.testing.expect(!is_identifier(""));
    try std.testing.expect(!is_identifier("2nd"));
    try std.testing.expect(!is_identifier("a,b"));
    try std.testing.expect(!is_identifier("a b"));
    try std.testing.expect(!is_identifier("x" ** (name_len_max + 1)));
}

fn count(n: u32) u32 {
    var total: u32 = 0;
    var index: u32 = 0;
    while (index < n) : (index += 1) total += 1;
    return total;
}

fn count_holds(index: u32, n: u32, total: u32) bool {
    return index <= n and total == index;
}

test "loop_invariant keeps the loop, the values and the memory that the loop writes" {
    const invariant = comptime loop_invariant(count, count_holds, .{ .loop = 1, .values = &.{ "index", "n", "total" }, .modifies = &.{"out"} });
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count)), invariant.function);
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count_holds)), invariant.holds);
    try std.testing.expectEqual(1, invariant.loop);
    try std.testing.expectEqualStrings("total", invariant.values[2]);
    try std.testing.expectEqualStrings("out", invariant.modifies[0]);
}
