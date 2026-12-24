//! sapo: bounded model checks of Zig code under CBMC, as Kani gives them for Rust.
//!
//! A proof file imports this module and declares each proof as a public function whose name
//! starts with `proof_`. A proof takes no argument and returns `void`. An optional
//! `<proof>_options` declaration of type `Options` sits beside it.
//!
//! ```zig
//! const Sapo = @import("sapo");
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
    /// Whether the proof fails as vacuous when no input reaches one of its `sapo.assert` calls
    /// (decision 38). Set it to false for an assert that no input of this proof reaches on
    /// purpose, such as one in a helper that several proofs share.
    reach_checks: bool = true,
    /// Whether CBMC checks each path of the proof apart, with `--paths lifo`, in place of one
    /// formula of every path (decision 55). A proof whose formula runs out of memory can fit,
    /// such as one that formats a number through `std.Io.Writer`. A proof with many paths takes
    /// much longer, so leave it off unless a run stops at the memory limit.
    paths: bool = false,
    /// Whether a read of a scalar whose bytes are undefined fails as `[undefined]` (decision 58).
    /// A byte is undefined from the `undefined` that Zig writes as 0xaa until a store writes it,
    /// and a copy moves it. Null takes the `.undefined_reads` of `add_proofs`, false by default.
    /// A proof with loop invariants or a contract checks no reads.
    undefined_reads: ?bool = null,
    /// The most items that each `@memcpy` and `@memmove` of a slice copies, or null for CBMC's own
    /// `memcpy` (decision 65). CBMC's `memcpy` costs much for a length that the proof leaves free.
    /// With a limit, a loop copies the items, whatever `.unwind` says, and a longer copy fails as
    /// `[unwind]`. A copy whose length Zig knows when it compiles needs no limit.
    copy_len_max: ?u32 = null,
    /// The solver CBMC runs on the proof. Null takes the driver's `--solver`, MiniSat by default.
    /// One solver can be much faster than another on one proof, so try each on a slow proof. Z3
    /// proves that two forms of one product are equal, which can take the SAT solvers without end.
    solver: ?Solver = null,
    /// The MiB of memory CBMC may hold on the proof before the driver stops it. Null takes the
    /// driver's `--memory`, 4096 MiB by default. The report gives each proof's peak, so set it
    /// from that number (decision 19).
    memory_mib: ?u32 = null,
    /// The functions that the proof replaces: `sapo.stub(original, replacement)`, the `stub` of a
    /// contract (decision 15), or `sapo.stub_private(path, replacement)` (decision 49).
    stubs: []const Stub = &.{},
    /// The contract that the proof checks, as `<contract>.checked`: the body calls the contract's
    /// `check`, as Kani's `#[kani::proof_for_contract]` marks a proof. CBMC checks that the
    /// function writes only the places of `modifies` (decision 22). A proof may use a contract's
    /// stub only when a proof of the same file checks the contract.
    contract: ?ContractCheck = null,
    /// The loop invariants of the proof: `sapo.loop_invariant(function, holds, options)` for each
    /// loop that CBMC proves for every count of passes, with no unwind bound (decision 21).
    loop_invariants: []const LoopInvariant = &.{},
    /// The bits of a pointer that CBMC gives to the object number: a proof may hold 2^object_bits
    /// objects. Null takes the driver's `--object-bits`, or else 16. A proof with loop invariants
    /// or a contract takes 10, and then runs again at 12 and 16 when it runs out of objects
    /// (decision 57). Too few bits stop CBMC with "too many addressed objects".
    object_bits: ?u32 = null,
};

/// The largest `.copy_len_max`: the most passes of a fill of Sapo (decision 53).
pub const copy_len_limit = 4096;

/// The most object bits that CBMC takes on a 64-bit pointer.
pub const object_bits_max = 63;

/// The solvers a proof can choose, as Kani's `#[kani::solver]` names them. CBMC links MiniSat and
/// CaDiCaL, and runs Kissat as a program of its own (decision 13). These three are SAT solvers. Z3
/// is an SMT solver, and a program of its own too (decision 60).
pub const Solver = enum { minisat, cadical, kissat, z3 };

/// The prefix of a public declaration that is a proof.
pub const proof_prefix = "proof_";
/// The suffix of the declaration that holds a proof's options.
pub const options_suffix = "_options";
/// The prefix of the C symbol that each proof is exported as.
pub const export_prefix = "sapo_";
/// The longest message that `assert` and `cover` take. The driver reads the message back from
/// the name of a C symbol, two hexadecimal digits for each byte.
pub const message_len_max = 200;

const sapo_replay = @import("sapo_replay.zig");
const sapo_proofs = @import("sapo_proofs.zig");
const sapo_contract = @import("sapo_contract.zig");
const sapo_contract_stub = @import("sapo_contract_stub.zig");
const sapo_check = @import("sapo_check.zig");
const sapo_invariant = @import("sapo_invariant.zig");
const sapo_allocator = @import("sapo_allocator.zig");
const sapo_automatic = @import("sapo_automatic.zig");
const sapo_type = @import("sapo_type.zig");
const sapo_composite = @import("sapo_composite.zig");
const sapo_private = @import("sapo_private.zig");
const sapo_quantifier = @import("sapo_quantifier.zig");
const sapo_std_contracts = @import("sapo_std_contracts.zig");
const proof_build = sapo_replay.proof_build;
const replay_next = sapo_replay.replay_next;

pub const replay = sapo_replay.replay;
pub const Stub = sapo_contract_stub.Stub;
pub const stub = sapo_contract_stub.stub;
pub const stub_private = sapo_contract_stub.stub_private;
pub const private = sapo_private.private;
pub const Contract = sapo_contract.Contract;
pub const ContractCheck = sapo_contract.ContractCheck;
pub const Place = sapo_contract.Place;
pub const places_max = sapo_contract.places_max;
/// The contracts of functions of the standard library that Sapo holds (decision 65).
pub const std_contracts = sapo_std_contracts;
pub const LoopInvariant = sapo_invariant.LoopInvariant;
pub const LoopInvariantOptions = sapo_invariant.LoopInvariantOptions;
pub const loop_invariant = sapo_invariant.loop_invariant;
pub const loop_invariant_private = sapo_invariant.loop_invariant_private;
pub const passes = sapo_invariant.passes;
/// The most loop invariants of one proof.
pub const loop_invariants_max = sapo_invariant.loop_invariants_max;
pub const forall = sapo_quantifier.forall;
pub const exists = sapo_quantifier.exists;
/// The most indexes that one `forall` or `exists` takes.
pub const quantifier_len_max = sapo_quantifier.quantifier_len_max;
pub const manifest = sapo_proofs.manifest;
/// A `std.mem.Allocator` whose each allocation can fail, so a proof covers each path where an
/// allocation returns `error.OutOfMemory`. CBMC finds a use after free and a double free of its
/// memory. In a replay, its memory comes from `std.testing.allocator` (decision 26).
pub const allocator = sapo_allocator.allocator;
pub const export_proofs = sapo_proofs.export_proofs;
pub const skipped = sapo_proofs.skipped;
pub const instances = sapo_proofs.instances;
pub const export_instance = sapo_proofs.export_instance;
/// A set of automatic proofs: one proof for each public function of a module, which calls it with
/// any value for each parameter (decision 31).
pub const automatic = sapo_automatic.Automatic;
pub const AutomaticOptions = sapo_automatic.AutomaticOptions;
/// The path of a generic function and the types that its parameters take, an entry of
/// `AutomaticOptions.types_of` (decision 34).
pub const FunctionTypes = sapo_automatic.FunctionTypes;

extern fn sapo_nondet_bool() bool;
extern fn sapo_nondet_u8() u8;
extern fn sapo_nondet_u16() u16;
extern fn sapo_nondet_u32() u32;
extern fn sapo_nondet_u64() u64;
// Each float takes the bits of its width from a function of its own name, so the report of a
// failure knows the type of the input (decision 43). An `f128` takes two values of 64 bits.
extern fn sapo_nondet_f16() u16;
extern fn sapo_nondet_f32() u32;
extern fn sapo_nondet_f64() u64;
extern fn sapo_nondet_f128() u64;
extern fn sapo_assume(condition: bool) void;
extern fn sapo_unrewritten() void;
extern fn sapo_new_memory(len: usize) [*]u8;

/// The width of `f80`, and of `c_longdouble` on x86-64. CBMC 6.11.0 computes a float of this width
/// as an IEEE binary128 on x86-64, and has no model of its arithmetic on aarch64. So `sapo.any`
/// makes no value of it (decision 42).
pub const x87_float_bits = 80;

/// Any value of type `T`: CBMC proves the proof for each value that `T` can hold. An enum gives
/// only its named values, and a struct gives any value in each field. A pointer has no storage
/// to point at, so a slice comes from `any_slice`. A struct, an enum or a union that declares
/// `pub fn sapo_any() T` makes its own values, and one that declares `pub fn sapo_invariant(value:
/// T) bool` keeps only the values that the function takes (decision 32).
pub inline fn any(comptime T: type) T {
    if (comptime sapo_type.has_any(T)) return sapo_composite.any_custom(T);
    switch (@typeInfo(T)) {
        .void => return {},
        .bool => return nondet_bool(),
        .int => return @bitCast(any_int_bits(T)),
        .float => |float| {
            if (float.bits == x87_float_bits) @compileError("sapo.any: no value of type " ++ @typeName(T) ++
                ": CBMC computes an 80-bit float as a binary128 on x86-64, and has no model of it on aarch64");
            return @bitCast(any_float_bits(@Int(.unsigned, float.bits)));
        },
        .@"enum" => return sapo_composite.any_enum(T),
        .@"struct" => return sapo_composite.any_struct(T),
        .array => return sapo_composite.any_array(T),
        .vector => return sapo_composite.any_vector(T),
        .optional => return sapo_composite.any_optional(T),
        .error_union => return sapo_composite.any_error_union(T),
        .@"union" => return sapo_composite.any_union(T),
        else => @compileError("sapo.any: no value of type " ++ @typeName(T) ++
            "; a pointer has no storage, so take a slice from sapo.any_slice"),
    }
}

/// A slice of `storage` with any length up to `storage.len`, and any value in each element.
/// The caller owns the storage, so the slice stays valid while the storage does.
pub inline fn any_slice(comptime T: type, storage: []T) []T {
    sapo_composite.begin(sapo_composite.slice_kind(T), []T);
    defer sapo_composite.end();
    return any_elements(T, storage);
}

/// The elements of `any_slice`, which marks the slice for the report (decision 46).
inline fn any_elements(comptime T: type, storage: []T) []T {
    sapo_composite.fill(T, storage);
    const len = any(usize);
    assume(len <= storage.len);
    return storage[0..len];
}

/// A slice of new memory, of any length up to `len_max`, with any value in each element. No
/// other value shares its memory, so two slices from two calls can hold different values. A
/// type's `sapo_any` takes the memory of a slice that it holds from here (decision 32). CBMC's
/// check of leaks does not count the memory, and a replay takes it from a buffer of its own.
pub inline fn any_new_slice(comptime T: type, comptime len_max: usize) []T {
    if (@sizeOf(T) == 0) @compileError("sapo.any_new_slice: " ++ @typeName(T) ++ " has no bits, so it needs no memory");
    const memory: [*]T = if (proof_build)
        @ptrCast(@alignCast(sapo_new_memory(len_max * @sizeOf(T))))
    else
        sapo_replay.replay_memory(T, len_max);
    return any_slice(T, memory[0..len_max]);
}

/// A slice of `storage` that ends with `sentinel` (decision 40). It holds any count of elements
/// up to `storage.len - 1`, with any value in each of them, the value of `sentinel` included. The
/// element after them holds `sentinel`, so the storage holds one element more than the slice.
/// The caller owns the storage, so the slice stays valid while the storage does.
pub inline fn any_sentinel_slice(comptime T: type, comptime sentinel: T, storage: []T) [:sentinel]T {
    sapo_composite.begin(sapo_composite.slice_kind(T), [:sentinel]T);
    defer sapo_composite.end();
    const items = any_elements(T, storage[0 .. storage.len - 1]);
    storage[items.len] = sentinel;
    return storage[0..items.len :sentinel];
}

/// A slice that ends with `sentinel`, on new memory of `len_max + 1` elements: any count of
/// elements up to `len_max`, with any value in each, and `sentinel` after them (decision 40). No
/// other value shares its memory, as with `any_new_slice`.
pub inline fn any_new_sentinel_slice(comptime T: type, comptime sentinel: T, comptime len_max: usize) [:sentinel]T {
    if (@sizeOf(T) == 0) @compileError("sapo.any_new_sentinel_slice: " ++ @typeName(T) ++ " has no bits, so it needs no memory");
    const memory: [*]T = if (proof_build)
        @ptrCast(@alignCast(sapo_new_memory((len_max + 1) * @sizeOf(T))))
    else
        sapo_replay.replay_memory(T, len_max + 1);
    return any_sentinel_slice(T, sentinel, memory[0 .. len_max + 1]);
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
    // The call stays in this file: the driver maps an inline function of `sapo.` to its caller's
    // line, so the property gets the line of the proof's call.
    const check = @extern(*const fn (bool) callconv(.c) void, .{ .name = sapo_check.symbol(sapo_check.assert_prefix, message) });
    check(condition);
}

/// A check that some input makes `condition` true. The report says whether one does; a
/// condition that no input makes true does not fail the proof.
pub inline fn cover(condition: bool, comptime message: []const u8) void {
    if (!proof_build) return;
    const check = @extern(*const fn (bool) callconv(.c) void, .{ .name = sapo_check.symbol(sapo_check.cover_prefix, message) });
    check(condition);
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

/// The bits of any value of the integer type `Int`. In a proof build they come from the nondet
/// function named for its signedness and width, as `sapo_nondet_i7`, whose body the driver writes,
/// so the report gives the type and the value of the input (decision 44). Each call gives at most
/// 64 bits, as `any_unsigned` takes them, so the replay reads the same values.
inline fn any_int_bits(comptime Int: type) @Int(.unsigned, @typeInfo(Int).int.bits) {
    const info = @typeInfo(Int).int;
    const Unsigned = @Int(.unsigned, info.bits);
    const storage = info.bits == 8 or info.bits == 16 or info.bits == 32 or info.bits == 64;
    if (!proof_build or info.bits == 0 or (storage and info.signedness == .unsigned)) return any_unsigned(Unsigned);
    const Storage = if (info.bits <= 8) u8 else if (info.bits <= 16) u16 else if (info.bits <= 32) u32 else u64;
    const name = "sapo_nondet_" ++ @typeName(@Int(info.signedness, info.bits));
    const call = @extern(*const fn () callconv(.c) Storage, .{ .name = name });
    if (info.bits <= 64) return @truncate(call());
    const Wide = @Int(.unsigned, (info.bits + 63) / 64 * 64);
    var value: Wide = 0;
    inline for (0..@bitSizeOf(Wide) / 64) |_| value = value << 64 | call();
    return @truncate(value);
}

/// The bits of any float whose width is that of `Bits`: from the `sapo_nondet_f<bits>` function in
/// a proof build, and from the replay elsewhere. An `f128` takes its high 64 bits first, as
/// `any_unsigned` takes those of a `u128`, so its replay reads the same values.
inline fn any_float_bits(comptime Bits: type) Bits {
    if (!proof_build) return any_unsigned(Bits);
    switch (Bits) {
        u16 => return sapo_nondet_f16(),
        u32 => return sapo_nondet_f32(),
        u64 => return sapo_nondet_f64(),
        u128 => {
            const high: u128 = sapo_nondet_f128();
            const low: u128 = sapo_nondet_f128();
            return high << 64 | low;
        },
        else => @compileError("sapo: no nondet function gives the bits of a float of " ++ @typeName(Bits)),
    }
}

inline fn nondet_bool() bool {
    if (!proof_build) return replay_next(u1) == 1;
    return sapo_nondet_bool();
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

test {
    _ = sapo_replay;
    _ = sapo_proofs;
    _ = sapo_contract;
    _ = sapo_contract_stub;
    _ = sapo_private;
    _ = sapo_check;
    _ = sapo_invariant;
    _ = sapo_allocator;
    _ = sapo_automatic;
    _ = @import("sapo_automatic_manifest.zig");
    _ = @import("sapo_options.zig");
    _ = @import("sapo_automatic_walk.zig");
    _ = @import("sapo_automatic_generic.zig");
    _ = @import("sapo_automatic_instance.zig");
    _ = sapo_type;
    _ = sapo_quantifier;
}
