//! Loop invariants (decision 21), as Kani's `#[kani::loop_invariant]` and `#[kani::loop_modifies]`
//! give them.
//!
//! A loop invariant is a fact that holds when a loop starts and after each pass of the loop. CBMC
//! checks the two, and then proves the code after the loop for every count of passes, with no
//! unwind bound. A proof names the invariant in its options, so the code under proof imports
//! nothing from sapo. Its `.decreases` gives a value that falls on each pass, so CBMC also proves
//! that the loop ends (decision 47):
//!
//! ```zig
//! fn count_below_holds(index: u32, n: u32, total: u64) bool {
//!     return index <= n and total == index;
//! }
//!
//! fn count_below_falls(index: u32, n: u32, total: u64) u32 {
//!     _ = total;
//!     return n - index;
//! }
//!
//! pub const proof_count_options: sapo.Options = .{ .loop_invariants = &.{
//!     sapo.loop_invariant(count_below, count_below_holds, .{
//!         .values = &.{ "index", "n", "total" },
//!         .decreases = count_below_falls,
//!     }),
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
/// The most fields of the tuple that a `.decreases` gives. The driver calls the function once for
/// each field in the loop contract, so this bounds the calls of one contract.
pub const decreases_fields_max = 8;

/// One loop invariant of a proof, which `loop_invariant` makes.
pub const LoopInvariant = struct {
    /// The function that holds the loop.
    function: *const anyopaque,
    /// The function that gives true when the invariant holds.
    holds: *const anyopaque,
    loop: u32,
    values: []const []const u8,
    modifies: []const []const u8,
    /// The function that gives the value that falls on each pass, or null when the proof does not
    /// check that the loop ends.
    decreases: ?*const anyopaque = null,
    /// The fields of the tuple that `decreases` gives, or 0 when it gives an unsigned integer.
    decreases_fields: u32 = 0,
};

/// The options of `loop_invariant` but `.decreases`. `.decreases` is a function, so the type of the
/// field is the type of that function, and no struct of fixed types can hold it. `loop_invariant`
/// takes the four options as one struct literal.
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
/// check that, so the driver checks it in the C, and refuses a `holds` that does. `options` holds
/// the fields of `LoopInvariantOptions`, and `.decreases`: a function that takes the same values
/// and gives an unsigned integer, or a tuple of them, that falls on each pass of the loop. CBMC
/// orders a tuple field by field. The driver checks the C of `.decreases` as it checks `holds`.
pub fn loop_invariant(comptime function: anytype, comptime holds: anytype, comptime options: anytype) LoopInvariant {
    comptime {
        const typed = typed_options(options);
        check_function(@TypeOf(function));
        check_holds(@TypeOf(holds), typed.values.len);
        check_names("values", typed.values);
        check_names("modifies", typed.modifies);
        var invariant: LoopInvariant = .{
            .function = @ptrCast(&function),
            .holds = @ptrCast(&holds),
            .loop = typed.loop,
            .values = typed.values,
            .modifies = typed.modifies,
        };
        if (@hasField(@TypeOf(options), "decreases")) {
            const decreases = options.decreases;
            invariant.decreases_fields = check_decreases(@TypeOf(decreases), @TypeOf(holds));
            invariant.decreases = @ptrCast(&decreases);
        }
        return invariant;
    }
}

/// The options of `options` but `.decreases`. Refuses a field that names no option.
fn typed_options(comptime options: anytype) LoopInvariantOptions {
    var typed: LoopInvariantOptions = .{};
    for (@typeInfo(@TypeOf(options)).@"struct".fields) |field| {
        if (std.mem.eql(u8, field.name, "decreases")) continue;
        if (!@hasField(LoopInvariantOptions, field.name)) {
            @compileError("sapo: a loop invariant has no option ." ++ field.name ++ "; its options are .loop, .values, .modifies and .decreases");
        }
        @field(typed, field.name) = @field(options, field.name);
    }
    return typed;
}

/// Refuses a `.decreases` that does not take the values of `holds`, or that gives no unsigned
/// integer and no tuple of them. Returns the fields of its tuple, or 0 for an integer.
fn check_decreases(comptime Decreases: type, comptime Holds: type) u32 {
    const info = switch (@typeInfo(Decreases)) {
        .@"fn" => |known| known,
        else => @compileError("sapo: the decreases of a loop invariant is a function, not a " ++ @typeName(Decreases)),
    };
    if (info.is_generic or info.is_var_args) @compileError("sapo: the decreases of a loop invariant cannot be generic");
    const holds_params = @typeInfo(Holds).@"fn".params;
    if (info.params.len != holds_params.len) @compileError(std.fmt.comptimePrint(
        "sapo: the decreases of a loop invariant takes {d} values, and holds takes {d}",
        .{ info.params.len, holds_params.len },
    ));
    for (info.params, holds_params, 0..) |param, holds_param, index| {
        if (param.type != holds_param.type) @compileError(std.fmt.comptimePrint(
            "sapo: value {d} of the decreases of a loop invariant is a {s}, and holds takes a {s}",
            .{ index + 1, @typeName(param.type.?), @typeName(holds_param.type.?) },
        ));
    }
    return fields_of(info.return_type.?);
}

/// The fields of the tuple `Result`, or 0 for an unsigned integer. Refuses each other type: CBMC
/// checks only that the value falls on each pass, and an unsigned value cannot fall forever.
fn fields_of(comptime Result: type) u32 {
    if (is_unsigned(Result)) return 0;
    const refusal = "sapo: the decreases of a loop invariant gives an unsigned integer or a tuple of them, " ++
        "not a " ++ @typeName(Result) ++ "; CBMC checks only that the value falls, and a signed value can fall forever";
    const fields = switch (@typeInfo(Result)) {
        .@"struct" => |known| if (known.is_tuple) known.fields else @compileError(refusal),
        else => @compileError(refusal),
    };
    if (fields.len == 0) @compileError(refusal);
    if (fields.len > decreases_fields_max) @compileError(std.fmt.comptimePrint("sapo: the decreases of a loop invariant gives a tuple of at most {d} fields", .{decreases_fields_max}));
    for (fields) |field| {
        if (!is_unsigned(field.type)) @compileError(refusal);
    }
    return fields.len;
}

/// Whether `T` is an unsigned integer with bits. The C of a value of no bits is no value.
fn is_unsigned(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .int => |int| int.signedness == .unsigned and int.bits > 0,
        else => false,
    };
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

fn count_falls(index: u32, n: u32, total: u32) u32 {
    _ = total;
    return n - index;
}

fn count_falls_pair(index: u32, n: u32, total: u32) struct { u32, u8 } {
    _ = total;
    return .{ n - index, 0 };
}

test "loop_invariant keeps the decreases and the fields of its tuple" {
    const plain = comptime loop_invariant(count, count_holds, .{ .values = &.{ "index", "n", "total" }, .decreases = count_falls });
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count_falls)), plain.decreases.?);
    try std.testing.expectEqual(0, plain.decreases_fields);
    const pair = comptime loop_invariant(count, count_holds, .{ .values = &.{ "index", "n", "total" }, .decreases = count_falls_pair });
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count_falls_pair)), pair.decreases.?);
    try std.testing.expectEqual(2, pair.decreases_fields);
    const none = comptime loop_invariant(count, count_holds, .{ .values = &.{ "index", "n", "total" } });
    try std.testing.expectEqual(null, none.decreases);
}

test "is_unsigned takes an unsigned integer with bits alone" {
    try std.testing.expect(is_unsigned(u32));
    try std.testing.expect(is_unsigned(usize));
    try std.testing.expect(!is_unsigned(u0));
    try std.testing.expect(!is_unsigned(i32));
    try std.testing.expect(!is_unsigned(bool));
}

test "loop_invariant keeps the loop, the values and the memory that the loop writes" {
    const invariant = comptime loop_invariant(count, count_holds, .{ .loop = 1, .values = &.{ "index", "n", "total" }, .modifies = &.{"out"} });
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count)), invariant.function);
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count_holds)), invariant.holds);
    try std.testing.expectEqual(1, invariant.loop);
    try std.testing.expectEqualStrings("total", invariant.values[2]);
    try std.testing.expectEqualStrings("out", invariant.modifies[0]);
}
