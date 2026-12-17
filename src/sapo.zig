//! sapo: bounded model checks of Zig code under CBMC, as Kani gives them for Rust.
//!
//! A proof file imports this module and declares each proof as a public function whose name
//! starts with `proof_`. A proof takes no argument and returns `void`. An optional
//! `<proof>_options` declaration of type `Options` sits beside it.
//!
//! ```zig
//! const sapo = @import("sapo");
//!
//! pub fn proof_midpoint_stays_between() void {
//!     const low = sapo.any(u32);
//!     const high = sapo.any(u32);
//!     sapo.assume(low <= high);
//!     const middle = low + (high - low) / 2;
//!     sapo.assert(low <= middle and middle <= high, "the midpoint is between its ends");
//! }
//!
//! pub const proof_midpoint_stays_between_options: sapo.Options = .{ .unwind = 4 };
//! ```
//!
//! CBMC proves each proof for every value that `any` can give. A Zig safety check that can fail,
//! such as an integer overflow or an index out of bounds, makes the proof fail, and so does a
//! `std.debug.assert` or a `sapo.assert` that can be false. The driver (`src/driver/`) compiles
//! the proofs to C, gives each check site its own CBMC property, and runs CBMC once for each proof.

const std = @import("std");

/// The options of one proof, in a declaration named `<proof>_options` beside the proof.
pub const Options = struct {
    /// The times CBMC unwinds each loop. Null lets CBMC unwind each loop until it ends, which
    /// does not stop for a loop whose bound is not known.
    unwind: ?u32 = null,
    /// True when some input must make a check fail. The proof then passes when a check fails.
    should_fail: bool = false,
    /// The SAT solver CBMC runs on the proof. Null takes the driver's `--solver`, MiniSat by
    /// default. One solver can be much faster than another on one proof, so try each on a slow
    /// proof.
    solver: ?Solver = null,
};

/// The SAT solvers a proof can choose, as Kani's `#[kani::solver]` names them. CBMC knows Kissat
/// only when its build includes Kissat.
pub const Solver = enum { minisat, cadical, kissat };

/// The prefix of a public declaration that is a proof.
pub const proof_prefix = "proof_";
/// The suffix of the declaration that holds a proof's options.
pub const options_suffix = "_options";
/// The prefix of the C symbol that each proof is exported as.
pub const export_prefix = "sapo_";
/// The longest message that `assert` and `cover` take. The driver reads the message back from
/// the name of a C symbol, two hexadecimal digits for each byte.
pub const message_len_max = 200;

/// True in a proof build, whose root is sapo's proof root. In any other build, such as a test
/// that calls `replay`, `any` takes its values from the replay (decision 14).
const proof_build = @hasDecl(@import("root"), "sapo_proof_root");

extern fn sapo_nondet_bool() bool;
extern fn sapo_nondet_u8() u8;
extern fn sapo_nondet_u16() u16;
extern fn sapo_nondet_u32() u32;
extern fn sapo_nondet_u64() u64;
extern fn sapo_assume(condition: bool) void;
extern fn sapo_unrewritten() void;

/// Any value of type `T`: CBMC proves the proof for each value that `T` can hold. An enum gives
/// only its named values, and a struct gives any value in each field. A pointer has no storage
/// to point at, so a slice comes from `any_slice`.
pub inline fn any(comptime T: type) T {
    switch (@typeInfo(T)) {
        .void => return {},
        .bool => return nondet_bool(),
        .int => |int| {
            const Unsigned = @Int(.unsigned, int.bits);
            return @bitCast(any_unsigned(Unsigned));
        },
        .float => |float| {
            const Bits = @Int(.unsigned, float.bits);
            return @bitCast(any_unsigned(Bits));
        },
        .@"enum" => return any_enum(T),
        .@"struct" => |info| {
            if (info.backing_integer) |Backing| return @bitCast(any(Backing));
            var value: T = undefined;
            inline for (info.fields) |field| {
                if (!field.is_comptime) @field(value, field.name) = any(field.type);
            }
            return value;
        },
        .array => |array| {
            var value: T = undefined;
            for (&value) |*element| element.* = any(array.child);
            return value;
        },
        .vector => |vector| {
            const elements = any([vector.len]vector.child);
            return elements;
        },
        .optional => |optional| {
            if (nondet_bool()) return any(optional.child);
            return null;
        },
        .error_union => |error_union| {
            if (nondet_bool()) return any(error_union.payload);
            return any_error(error_union.error_set);
        },
        .@"union" => return any_union(T),
        else => @compileError("sapo.any: no value of type " ++ @typeName(T) ++
            "; a pointer has no storage, so take a slice from sapo.any_slice"),
    }
}

/// A slice of `storage` with any length up to `storage.len`, and any value in each element.
/// The caller owns the storage, so the slice stays valid while the storage does.
pub inline fn any_slice(comptime T: type, storage: []T) []T {
    for (storage) |*element| element.* = any(T);
    const len = any(usize);
    assume(len <= storage.len);
    return storage[0..len];
}

/// Keeps only the inputs for which `condition` holds. A check after it is proved for those
/// inputs alone.
pub inline fn assume(condition: bool) void {
    if (!proof_build) {
        if (!condition) @panic("sapo.replay: an input breaks a sapo.assume, so the replay does not match the proof");
        return;
    }
    sapo_assume(condition);
}

/// A check that `condition` holds for each input. The proof fails at this call when an input
/// makes `condition` false, and the report names `message`.
pub inline fn assert(condition: bool, comptime message: []const u8) void {
    if (!proof_build) {
        if (!condition) @panic("sapo.assert: " ++ message);
        return;
    }
    const check = @extern(*const fn (bool) callconv(.c) void, .{ .name = check_symbol("sapo_assert_", message) });
    check(condition);
}

/// A check that some input makes `condition` true. The report says whether one does; a
/// condition that no input makes true does not fail the proof.
pub inline fn cover(condition: bool, comptime message: []const u8) void {
    if (!proof_build) return;
    const check = @extern(*const fn (bool) callconv(.c) void, .{ .name = check_symbol("sapo_cover_", message) });
    check(condition);
}

/// The C symbol of a check: `prefix`, then `message` in hexadecimal. The driver turns each call
/// to it into one CBMC property at the call site, and reads the message back from the name.
fn check_symbol(comptime prefix: []const u8, comptime message: []const u8) [:0]const u8 {
    comptime {
        if (message.len == 0) @compileError("sapo: a check needs a message");
        if (message.len > message_len_max) @compileError("sapo: a check message is longer than message_len_max");
        const digits = "0123456789abcdef";
        var hex: [message.len * 2]u8 = undefined;
        for (message, 0..) |byte, index| {
            hex[index * 2] = digits[byte >> 4];
            hex[index * 2 + 1] = digits[byte & 0x0f];
        }
        const symbol = prefix ++ hex ++ "";
        return symbol;
    }
}

inline fn any_unsigned(comptime Unsigned: type) Unsigned {
    const bits = @typeInfo(Unsigned).int.bits;
    if (bits == 0) return 0;
    if (bits <= 8) return @truncate(nondet(u8));
    if (bits <= 16) return @truncate(nondet(u16));
    if (bits <= 32) return @truncate(nondet(u32));
    if (bits <= 64) return @truncate(nondet(u64));
    const Wide = @Int(.unsigned, (bits + 63) / 64 * 64);
    var value: Wide = 0;
    inline for (0..@bitSizeOf(Wide) / 64) |_| value = (value << 64) | nondet(u64);
    return @truncate(value);
}

/// Any value of `Unsigned`, one of the four widths that the C prelude gives: from CBMC in a proof
/// build, and from the replay elsewhere.
inline fn nondet(comptime Unsigned: type) Unsigned {
    if (!proof_build) return replay_next(Unsigned);
    return switch (Unsigned) {
        u8 => sapo_nondet_u8(),
        u16 => sapo_nondet_u16(),
        u32 => sapo_nondet_u32(),
        u64 => sapo_nondet_u64(),
        else => @compileError("sapo: no nondet function gives " ++ @typeName(Unsigned)),
    };
}

inline fn nondet_bool() bool {
    if (!proof_build) return replay_next(u1) == 1;
    return sapo_nondet_bool();
}

/// The values of a replay, and how many the proof took.
const Replay = struct {
    values: []const u64 = &.{},
    taken: usize = 0,
};

/// The replay that runs now. Only `replay` sets it, and a test runs one proof at a time.
var replay_state: Replay = .{};

fn replay_next(comptime Unsigned: type) Unsigned {
    if (replay_state.taken == replay_state.values.len) {
        @panic("sapo.replay: the proof takes more inputs than the replay holds, so the replay does not match the proof");
    }
    const value = replay_state.values[replay_state.taken];
    replay_state.taken += 1;
    return std.math.cast(Unsigned, value) orelse
        @panic("sapo.replay: an input does not fit the type that the proof takes, so the replay does not match the proof");
}

/// Runs `proof` with `values`: the inputs of a failure, in the order the proof took them. The
/// report of a failed proof prints a test that calls it, so that `zig test` runs the failure
/// again with Zig's own checks, where a debugger can stop at it. The run must fail: a proof
/// that ends is a panic too, since the replay did not give the failure (decision 14).
pub fn replay(comptime proof: fn () void, values: []const u64) void {
    const taken = replay_taken(proof, values);
    std.debug.panic("sapo.replay: the proof took {d} of {d} inputs and ended with no failure", .{ taken, values.len });
}

/// Runs `proof` with `values`, and returns how many values it took.
fn replay_taken(comptime proof: fn () void, values: []const u64) usize {
    if (proof_build) @compileError("sapo.replay: a proof build cannot replay; call it from a test");
    replay_state = .{ .values = values };
    defer replay_state = .{};
    proof();
    return replay_state.taken;
}

inline fn any_enum(comptime T: type) T {
    const info = @typeInfo(T).@"enum";
    const tag = any(info.tag_type);
    if (info.is_exhaustive) {
        var named = false;
        inline for (info.fields) |field| named = named or tag == field.value;
        assume(named);
    }
    return @enumFromInt(tag);
}

inline fn any_union(comptime T: type) T {
    const info = @typeInfo(T).@"union";
    const Tag = info.tag_type orelse @compileError("sapo.any: an untagged union has no tag to choose " ++
        "a field by: " ++ @typeName(T));
    const tag = any(Tag);
    inline for (info.fields) |field| {
        if (tag == @field(Tag, field.name)) return @unionInit(T, field.name, any(field.type));
    }
    unreachable;
}

inline fn any_error(comptime Set: type) Set {
    const errors = @typeInfo(Set).error_set orelse @compileError("sapo.any: anyerror has no list " ++
        "of errors to choose from");
    if (errors.len == 0) @compileError("sapo.any: an empty error set has no value");
    const index = any(usize);
    assume(index < errors.len);
    inline for (errors, 0..) |error_value, at| {
        if (index == at) return @field(Set, error_value.name);
    }
    unreachable;
}

/// The panic handler of a proof. The proof root exports it as `panic`, so each Zig safety check
/// calls one of these functions. The driver turns each such call into a CBMC property at the
/// call site, so these bodies run only for a call that the driver did not turn, and then fail
/// with a message that says so.
pub const panic = struct {
    pub fn call(_: []const u8, _: ?usize) noreturn {
        stop();
    }
    pub fn sentinelMismatch(_: anytype, _: anytype) noreturn {
        stop();
    }
    pub fn unwrapError(_: anyerror) noreturn {
        stop();
    }
    pub fn outOfBounds(_: usize, _: usize) noreturn {
        stop();
    }
    pub fn startGreaterThanEnd(_: usize, _: usize) noreturn {
        stop();
    }
    pub fn inactiveUnionField(_: anytype, _: anytype) noreturn {
        stop();
    }
    pub fn sliceCastLenRemainder(_: usize) noreturn {
        stop();
    }
    pub fn reachedUnreachable() noreturn {
        stop();
    }
    pub fn unwrapNull() noreturn {
        stop();
    }
    pub fn castToNull() noreturn {
        stop();
    }
    pub fn incorrectAlignment() noreturn {
        stop();
    }
    pub fn invalidErrorCode() noreturn {
        stop();
    }
    pub fn integerOutOfBounds() noreturn {
        stop();
    }
    pub fn integerOverflow() noreturn {
        stop();
    }
    pub fn shlOverflow() noreturn {
        stop();
    }
    pub fn shrOverflow() noreturn {
        stop();
    }
    pub fn divideByZero() noreturn {
        stop();
    }
    pub fn exactDivisionRemainder() noreturn {
        stop();
    }
    pub fn integerPartOutOfBounds() noreturn {
        stop();
    }
    pub fn corruptSwitch() noreturn {
        stop();
    }
    pub fn shiftRhsTooBig() noreturn {
        stop();
    }
    pub fn invalidEnumValue() noreturn {
        stop();
    }
    pub fn forLenMismatch() noreturn {
        stop();
    }
    pub fn copyLenMismatch() noreturn {
        stop();
    }
    pub fn memcpyAlias() noreturn {
        stop();
    }
    pub fn noreturnReturned() noreturn {
        stop();
    }

    fn stop() noreturn {
        @setRuntimeSafety(false);
        sapo_unrewritten();
        unreachable;
    }
};

/// The proofs of `Proofs`, one line each: the name, then `unwind=`, `should_fail=` and
/// `solver=`. The proof root exports it as `sapo_manifest`, and the driver reads it from the C.
pub fn manifest(comptime Proofs: type) []const u8 {
    comptime {
        var text: []const u8 = "";
        for (proof_names(Proofs)) |name| {
            const options = proof_options(Proofs, name);
            const solver = if (options.solver) |chosen| @tagName(chosen) else "null";
            text = text ++ std.fmt.comptimePrint("{s} unwind={?d} should_fail={} solver={s}\n", .{ name, options.unwind, options.should_fail, solver });
        }
        return text;
    }
}

/// Exports each proof of `Proofs` as a C function named `sapo_<proof>`, the entry CBMC starts at.
pub fn export_proofs(comptime Proofs: type) void {
    comptime {
        for (proof_names(Proofs)) |name| {
            const Entry = struct {
                fn run() callconv(.c) void {
                    @field(Proofs, name)();
                }
            };
            @export(&Entry.run, .{ .name = export_prefix ++ name });
        }
    }
}

fn proof_names(comptime Proofs: type) []const []const u8 {
    comptime {
        var names: []const []const u8 = &.{};
        for (@typeInfo(Proofs).@"struct".decls) |decl| {
            if (!std.mem.startsWith(u8, decl.name, proof_prefix)) continue;
            if (std.mem.endsWith(u8, decl.name, options_suffix)) {
                const proof = decl.name[0 .. decl.name.len - options_suffix.len];
                if (!@hasDecl(Proofs, proof)) @compileError("sapo: " ++ decl.name ++ " names no proof " ++ proof);
                continue;
            }
            const Proof = @TypeOf(@field(Proofs, decl.name));
            if (Proof != fn () void) @compileError("sapo: proof " ++ decl.name ++ " must be fn () void, not " ++ @typeName(Proof));
            names = names ++ .{decl.name};
        }
        return names;
    }
}

fn proof_options(comptime Proofs: type, comptime name: []const u8) Options {
    const options_name = name ++ options_suffix;
    if (!@hasDecl(Proofs, options_name)) return .{};
    return @field(Proofs, options_name);
}

test "check_symbol writes the message in hexadecimal after the prefix" {
    try std.testing.expectEqualStrings("sapo_assert_6869", comptime check_symbol("sapo_assert_", "hi"));
}

test "manifest lists each proof with its options" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: Options = .{ .unwind = 9 };
        pub fn proof_b() void {}
        pub const proof_b_options: Options = .{ .should_fail = true, .solver = .cadical };
        pub fn helper() void {}
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=9 should_fail=false solver=null\nproof_b unwind=null should_fail=true solver=cadical\n",
        comptime manifest(Proofs),
    );
}

test "replay gives any its values in the order the proof takes them" {
    const Proof = struct {
        var seen: [4]u64 = undefined;
        fn run() void {
            seen[0] = any(u8);
            seen[1] = @intFromBool(any(bool));
            seen[2] = any(u32);
            seen[3] = @truncate(any(u128) >> 64);
        }
    };
    try std.testing.expectEqual(5, replay_taken(Proof.run, &.{ 7, 1, 70000, 9, 3 }));
    try std.testing.expectEqual([4]u64{ 7, 1, 70000, 9 }, Proof.seen);
}

test "replay gives a slice its elements, then its length" {
    const Proof = struct {
        var total: u32 = 0;
        var len: usize = 0;
        fn run() void {
            var storage: [3]u8 = undefined;
            const values = any_slice(u8, &storage);
            len = values.len;
            total = 0;
            for (values) |value| total += value;
        }
    };
    try std.testing.expectEqual(4, replay_taken(Proof.run, &.{ 5, 6, 7, 2 }));
    try std.testing.expectEqual(2, Proof.len);
    try std.testing.expectEqual(11, Proof.total);
}
