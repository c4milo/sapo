//! Loop invariants (decision 21), as Kani's `#[kani::loop_invariant]` and `#[kani::loop_modifies]`
//! give them.
//!
//! A loop invariant is a fact that holds when a loop starts and after each pass of the loop. CBMC
//! checks the two, and then proves the code after the loop for every count of passes, with no
//! unwind bound. A proof names the invariant in its options, so the code under proof imports
//! nothing from Sapo. Its `.decreases` gives a value that falls on each pass, so CBMC also proves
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
const check_path = @import("sapo_contract_stub.zig").check_path;

/// The most loop invariants of one proof. The driver runs one step of CBMC's tools for each
/// function `holds`, so this bounds the steps of a run.
pub const loop_invariants_max = 16;
/// The most values that one invariant takes, and the most names of its `.modifies`.
pub const values_max = 16;
/// The name in `.values` of the passes that a `for` loop finished, which `holds` takes as a `usize`
/// (decision 72). It is 0 before the first pass. A `while` loop has none: its own variable counts.
pub const passes = "sapo.passes";
/// The longest name of a value, and the longest path of a `.modifies`.
pub const name_len_max = 64;
/// The most fields of the tuple that a `.decreases` gives. The driver calls the function once for
/// each field in the loop contract, so this bounds the calls of one contract.
pub const decreases_fields_max = 8;

/// One loop invariant of a proof, which `loop_invariant` makes.
pub const LoopInvariant = struct {
    /// The function that holds the loop, or null when `path` names it.
    function: ?*const anyopaque,
    /// The path of the function, or empty when `function` names it.
    path: []const u8 = "",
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
    /// The legal values of each of `values`, as `legal_values` writes them (decision 62).
    legal: []const []const u8,
};

/// The options of `loop_invariant` but `.decreases`. `.decreases` is a function, so the type of the
/// field is the type of that function, and no struct of fixed types can hold it. `loop_invariant`
/// takes the four options as one struct literal.
pub const LoopInvariantOptions = struct {
    /// The loop of the function, counted from 0 in the order of the source. A loop inside another
    /// counts after the outer loop. An `inline` loop does not count.
    loop: u32 = 0,
    /// The names of the values that `holds` takes, in its order: a parameter of the function, a
    /// `var` or `const` that the function declares before the loop, or `sapo.passes`.
    values: []const []const u8 = &.{},
    /// The names of the slices and pointers whose memory the loop writes. The loop may write the
    /// whole object that each one points into. A path such as `records.at` names a field of a `var`
    /// instead: the loop may write that field, and no field of the `var` that no path names
    /// (decision 73). A write to other memory fails the proof.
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
        check_function(@TypeOf(function));
        var invariant = invariant_of(holds, options);
        invariant.function = @ptrCast(&function);
        return invariant;
    }
}

/// The invariant `holds` of a loop of the function that `path` names, as `sapo.stub_private` names
/// one: the path of its file inside its module, then its containers and its name, as
/// `"scanner.Scanner.consume"` (decision 65). It names a private function of another file, or a
/// generic function, whose instances no Zig expression names. The driver finds the function in the
/// C, and refuses a generic function when the proof calls two instances of it. `holds` takes no
/// `comptime` parameter of the function. `options` holds the options of `loop_invariant`.
pub fn loop_invariant_private(comptime path: []const u8, comptime holds: anytype, comptime options: anytype) LoopInvariant {
    comptime {
        check_path("loop_invariant_private", "function", path);
        var invariant = invariant_of(holds, options);
        invariant.path = path;
        return invariant;
    }
}

/// The invariant `holds` with `options`, which names no function yet.
fn invariant_of(comptime holds: anytype, comptime options: anytype) LoopInvariant {
    comptime {
        const typed = typed_options(options);
        check_holds(@TypeOf(holds), typed.values.len);
        check_passes(@TypeOf(holds), typed.values);
        check_names("values", typed.values);
        check_names("modifies", typed.modifies);
        var invariant: LoopInvariant = .{
            .function = null,
            .holds = @ptrCast(&holds),
            .loop = typed.loop,
            .values = typed.values,
            .modifies = typed.modifies,
            .legal = legal_of(@TypeOf(holds)),
        };
        if (@hasField(@TypeOf(options), "decreases")) {
            const decreases = options.decreases;
            invariant.decreases_fields = check_decreases(@TypeOf(decreases), @TypeOf(holds));
            invariant.decreases = @ptrCast(&decreases);
        }
        return invariant;
    }
}

/// The legal values of each value that a function of type `Holds` takes.
fn legal_of(comptime Holds: type) []const []const u8 {
    var legal: []const []const u8 = &.{};
    for (@typeInfo(Holds).@"fn".params) |param| legal = legal ++ .{legal_values(param.type.?)};
    return legal;
}

/// The values of `T` as ranges `<low>:<high>` joined by `+`, or nothing when each pattern of the
/// bits that C keeps for `T` is a value of it. C keeps a `bool`, an enum and an integer of an odd
/// width in more bits than Zig's type has, and a loop frees each of them (decision 62). A type of
/// more than 64 bits gives nothing, since C has no literal for its values.
fn legal_values(comptime T: type) []const u8 {
    switch (@typeInfo(T)) {
        .bool => return "0:1",
        .int => |int| {
            if (int.bits > 64 or (int.bits >= 8 and std.math.isPowerOfTwo(int.bits))) return "";
            return std.fmt.comptimePrint("{d}:{d}", .{ std.math.minInt(T), std.math.maxInt(T) });
        },
        .@"enum" => |info| {
            if (!info.is_exhaustive) return legal_values(info.tag_type);
            if (@typeInfo(info.tag_type).int.bits > 64) return "";
            return enum_values(info.fields);
        },
        else => return "",
    }
}

/// The values of an enum's fields. Fields that follow each other with values one apart make one
/// range.
fn enum_values(comptime fields: []const std.builtin.Type.EnumField) []const u8 {
    if (fields.len == 0) return "";
    @setEvalBranchQuota(1000 + 100 * fields.len);
    var text: []const u8 = "";
    var low = fields[0].value;
    for (fields, 1..) |field, next| {
        if (next < fields.len and fields[next].value == field.value + 1) continue;
        text = text ++ (if (text.len == 0) "" else "+") ++ std.fmt.comptimePrint("{d}:{d}", .{ low, field.value });
        if (next < fields.len) low = fields[next].value;
    }
    return text;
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
    if (info.is_generic) @compileError("sapo: a loop invariant cannot name a generic function; name it by its path with sapo.loop_invariant_private");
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

/// Refuses a `holds` that takes the passes of the loop as another type than `usize`.
fn check_passes(comptime Holds: type, comptime values: []const []const u8) void {
    for (values, @typeInfo(Holds).@"fn".params, 1..) |name, param, number| {
        if (!std.mem.eql(u8, name, passes) or param.type == usize) continue;
        @compileError(std.fmt.comptimePrint("sapo: value {d} of the holds of a loop invariant is sapo.passes, which is a usize, not a {s}", .{ number, @typeName(param.type.?) }));
    }
}

/// Refuses a name that is not a Zig identifier, and a name that the list holds twice. `.values` also
/// takes `passes`, and `.modifies` a path of fields. The manifest joins the names with commas, so a name holds none.
fn check_names(comptime field: []const u8, comptime names: []const []const u8) void {
    if (names.len > values_max) @compileError(std.fmt.comptimePrint("sapo: .{s} of a loop invariant names more than {d} values", .{ field, values_max }));
    for (names, 0..) |name, index| {
        if (refusal_of(field, name)) |refusal| @compileError("sapo: ." ++ field ++ " of a loop invariant names '" ++ name ++ "', which is " ++ refusal);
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

/// Why the list `field` cannot hold `name`, or null when it can.
fn refusal_of(comptime field: []const u8, comptime name: []const u8) ?[]const u8 {
    const is_passes = std.mem.eql(u8, name, passes);
    if (std.mem.eql(u8, field, "values")) return if (is_passes or is_identifier(name)) null else "not a Zig identifier";
    return if (is_path(name) and !is_passes) null else "not a Zig identifier and no path of fields";
}

/// Whether `name` is a Zig identifier, or identifiers joined by dots.
fn is_path(name: []const u8) bool {
    if (name.len > name_len_max) return false;
    var parts = std.mem.splitScalar(u8, name, '.');
    while (parts.next()) |part| {
        if (!is_identifier(part)) return false;
    }
    return true;
}

test "is_path takes identifiers joined by dots and refuses other text" {
    try std.testing.expect(is_path("records"));
    try std.testing.expect(is_path("parser.records.at"));
    for ([_][]const u8{ "", ".", "records.", ".at", "records..at", "records.0", "records.at,b", "a." ** name_len_max ++ "b" }) |name| {
        try std.testing.expect(!is_path(name));
    }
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

test "legal_values gives the values of a type that C keeps in more bits" {
    const Sparse = enum(i8) { low = -3, next = -2, zero = 0, high = 100 };
    const Open = enum(u5) { first, _ };
    const expect = std.testing.expectEqualStrings;
    try expect("0:1", comptime legal_values(bool));
    try expect("0:31", comptime legal_values(u5));
    try expect("-64:63", comptime legal_values(i7));
    try expect("0:1099511627775", comptime legal_values(u40));
    try expect("-3:-2+0:0+100:100", comptime legal_values(Sparse));
    try expect("0:31", comptime legal_values(Open));
    try expect("0:2", comptime legal_values(enum { a, b, c }));
    inline for (.{ u8, i16, u32, i64, u100, f32, ?bool, []const u8, enum(u8) { first, _ }, enum(u80) { first, second } }) |T| {
        try expect("", comptime legal_values(T));
    }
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

test "loop_invariant_private keeps the path, and names no function" {
    const invariant = comptime loop_invariant_private("lines.count", count_holds, .{ .loop = 1, .values = &.{ "index", "n", "total" } });
    try std.testing.expectEqual(null, invariant.function);
    try std.testing.expectEqualStrings("lines.count", invariant.path);
    try std.testing.expectEqual(1, invariant.loop);
    try std.testing.expectEqual(@as(*const anyopaque, @ptrCast(&count_holds)), invariant.holds);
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
