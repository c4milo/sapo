//! `sapo.forall` and `sapo.exists`: a fact about each index below a length, or about some index
//! (decision 59). Each one calls a predicate for each index, so it holds in an assertion, in an
//! assumption, in a loop invariant and in a contract, and a replay runs it as it is. CBMC's own
//! quantifiers take no call of a function, and CBMC drops one whose range the proof sets.

const sapo_check = @import("sapo_check.zig");
const proof_build = @import("sapo_replay.zig").proof_build;

/// The most indexes that one quantifier takes. The C holds one call of the predicate for each, and
/// a fact about 1024 items took CBMC 60 s in the trials of decision 59.
pub const quantifier_len_max = 1024;

/// The backward branches that the compiler may take for each index of `each`.
const branches_per_index = 8;

const len_message = "the length of a quantifier is at most its len_max";

/// Whether `predicate` holds for `context` at each index below `len`. A `len` above `len_max`
/// fails the proof at this call.
pub inline fn forall(comptime len_max: usize, len: usize, context: anytype, comptime predicate: anytype) bool {
    return checked("sapo.forall", len_max, predicate, true, len, context);
}

/// Whether `predicate` holds for `context` at one index below `len` or more. A `len` above
/// `len_max` fails the proof at this call.
pub inline fn exists(comptime len_max: usize, len: usize, context: anytype, comptime predicate: anytype) bool {
    return !checked("sapo.exists", len_max, predicate, false, len, context);
}

/// `each`, after the checks of the arguments of the call `name`.
inline fn checked(comptime name: []const u8, comptime len_max: usize, comptime predicate: anytype, comptime wanted: bool, len: usize, context: anytype) bool {
    comptime check_arguments(name, len_max, @TypeOf(predicate));
    check(len <= len_max);
    return each(len_max, predicate, wanted, len, context);
}

/// Whether `predicate` gives `wanted` at each index below `len`. The compiler writes out each pass,
/// so the C holds no loop, and CBMC needs no bound for it, in a loop invariant too. No pass ends
/// the function: in a loop invariant of 256 items, a `return` there took CBMC past the time and
/// the memory that this form takes (decision 59).
fn each(comptime len_max: usize, comptime predicate: anytype, comptime wanted: bool, len: usize, context: Context(@TypeOf(predicate))) bool {
    @setEvalBranchQuota(branches_per_index * quantifier_len_max);
    var result = true;
    inline for (0..len_max) |index| {
        if (index < len and predicate(context, index) != wanted) result = false;
    }
    return result;
}

/// The type of the first parameter of a predicate.
fn Context(comptime Predicate: type) type {
    return @typeInfo(Predicate).@"fn".params[0].type.?;
}

/// An assert of Sapo's own code, which takes no reach check (decision 38). It stays inline, so the
/// report gives it the line of the call.
inline fn check(condition: bool) void {
    if (!proof_build) {
        if (!condition) @panic("sapo.assert: " ++ len_message);
        return;
    }
    const symbol = comptime sapo_check.symbol(sapo_check.library_assert_prefix, len_message);
    const assert_call = @extern(*const fn (bool) callconv(.c) void, .{ .name = symbol });
    assert_call(condition);
}

fn check_arguments(comptime name: []const u8, comptime len_max: usize, comptime Predicate: type) void {
    if (len_max > quantifier_len_max) @compileError(name ++ ": len_max is more than sapo.quantifier_len_max");
    if (!is_predicate(Predicate)) @compileError(name ++ ": the predicate must be a function of a context and a usize that gives a bool, not " ++ @typeName(Predicate));
}

fn is_predicate(comptime Predicate: type) bool {
    if (@typeInfo(Predicate) != .@"fn") return false;
    const function = @typeInfo(Predicate).@"fn";
    if (function.params.len != 2 or function.return_type != bool) return false;
    return function.params[0].type != null and function.params[1].type == usize;
}

const testing = @import("std").testing;

fn is_zero(items: []const u8, index: usize) bool {
    return items[index] == 0;
}

test "forall holds when each index below the length takes the predicate" {
    const items: []const u8 = &.{ 0, 0, 7 };
    try testing.expect(forall(8, 2, items, is_zero));
    try testing.expect(!forall(8, 3, items, is_zero));
    try testing.expect(forall(3, 0, items, is_zero));
    try testing.expect(forall(2, 2, items, is_zero));
    try testing.expect(forall(quantifier_len_max, 2, items, is_zero));
}

test "exists holds when one index below the length takes the predicate" {
    const items: []const u8 = &.{ 5, 7, 0 };
    try testing.expect(!exists(8, 2, items, is_zero));
    try testing.expect(exists(8, 3, items, is_zero));
    try testing.expect(exists(3, 3, items, is_zero));
    try testing.expect(!exists(8, 0, items, is_zero));
}

test "a predicate is a function of a context and a usize that gives a bool" {
    try testing.expect(is_predicate(@TypeOf(is_zero)));
    try testing.expect(!is_predicate(fn ([]const u8, u32) bool));
    try testing.expect(!is_predicate(fn ([]const u8, usize) u8));
    try testing.expect(!is_predicate(fn (usize) bool));
    try testing.expect(!is_predicate(fn (anytype, usize) bool));
    try testing.expect(!is_predicate(bool));
}
