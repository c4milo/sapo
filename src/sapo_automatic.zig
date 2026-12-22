//! Automatic proofs (decision 31): a proof for each public function of a module, which calls the
//! function once with any value for each parameter. A proof file declares a set of them with
//! `pub const <set> = sapo.automatic(module, .{...});`, and the proof build makes one proof for
//! each function that it can call, named `automatic_<function>`.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_type = @import("sapo_type.zig");
const sapo_automatic_value = @import("sapo_automatic_value.zig");
const sapo_automatic_walk = @import("sapo_automatic_walk.zig");
const sapo_automatic_generic = @import("sapo_automatic_generic.zig");
const sapo_automatic_contract = @import("sapo_automatic_contract.zig");
const proof_build = @import("sapo_replay.zig").proof_build;

/// The prefix of the name of each automatic proof: `automatic_<function>`.
pub const proof_prefix = "automatic_";
/// The prefix of the C name of each function that marks an argument in a trace:
/// `sapo_argument_<index>`. The driver names each input after the argument that it follows, and
/// index 0 marks the call of the function (decision 31).
pub const argument_prefix = "sapo_argument_";
/// The most parameters of a function that takes an automatic proof.
pub const arguments_max = 16;
/// The bound of each loop of an automatic proof by default (decision 31, ruling 4).
pub const unwind_default = 8;
/// The most elements of a slice that an automatic proof gives by default (decision 31, ruling 4).
pub const slice_len_max_default = 4;

/// The options of a set of automatic proofs. Each proof of the set takes them.
pub const AutomaticOptions = struct {
    /// The times CBMC unwinds each loop. Null lets CBMC unwind each loop until it ends.
    unwind: ?u32 = unwind_default,
    /// The most elements of each slice that a proof gives a function.
    slice_len_max: usize = slice_len_max_default,
    /// The names of the functions that take no proof.
    exclude: []const []const u8 = &.{},
    /// The contracts of the functions of the set, each as `<contract>.checked`. The proof of such a
    /// function assumes its `requires` and checks the rest of it, as `check` does (decision 39).
    contracts: []const sapo.ContractCheck = &.{},
    /// The SAT solver of each proof, as `sapo.Options.solver` names it.
    solver: ?sapo.Solver = null,
    /// The MiB of memory that CBMC may hold on each proof, as `sapo.Options.memory_mib` sets it.
    memory_mib: ?u32 = null,
    /// The object bits of each proof, as `sapo.Options.object_bits` sets them.
    object_bits: ?u32 = null,
    /// Whether each proof fails as vacuous when no input reaches the call of its function, as
    /// `sapo.Options.reach_checks` sets it (decision 38).
    reach_checks: bool = true,
    /// Whether CBMC checks each path of each proof apart, as `sapo.Options.paths` sets it
    /// (decision 55).
    paths: bool = false,
    /// Whether a read of undefined memory fails each proof, as `sapo.Options.undefined_reads`
    /// sets it (decision 58).
    undefined_reads: ?bool = null,
    /// The most items of each copy of a slice in each proof, as `sapo.Options.copy_len_max` sets
    /// it (decision 65).
    copy_len_max: ?u32 = null,
    /// The types that each `comptime` type parameter and each `anytype` parameter of a generic
    /// function takes, one instance for each choice (decision 34).
    types: []const type = &.{u8},
    /// The types of the generic functions that take other types than `.types`, each the path of a
    /// function and its types.
    types_of: []const FunctionTypes = &.{},
};

/// The path of a generic function, such as `last` or `Box.put`, and the types that its
/// parameters take in place of `.types`.
pub const FunctionTypes = struct { []const u8, []const type };

/// The tables that the build writes for the automatic sets. Each table declares a struct for each
/// key, and a table with no declaration holds no entry.
pub const Tables = struct {
    /// The parameters of each generic function, as `sapo shapes` writes them (decision 34).
    shapes: type = struct {},
    /// The first error of each instance that Zig refuses, as `sapo refusals` writes it
    /// (decision 35).
    refusals: type = struct {},
};

/// A set of automatic proofs of the public functions of `Module`, and of each type that `Module`
/// declares and that states a rule (decision 33). `proof("<path>")` gives the proof of one
/// function, for `sapo.replay`. The build writes its tables into the imports `sapo_shapes` and
/// `sapo_refusals` (decisions 34 and 35).
pub fn Automatic(comptime Module: type, comptime options: AutomaticOptions) type {
    return AutomaticWith(Module, options, .{ .shapes = @import("sapo_shapes"), .refusals = @import("sapo_refusals") });
}

/// The set of `Automatic`, with the tables of `tables`.
pub fn AutomaticWith(comptime Module: type, comptime options: AutomaticOptions, comptime tables: Tables) type {
    if (options.slice_len_max == 0) @compileError("sapo.automatic: .slice_len_max must be 1 or more");
    if (options.types.len == 0) @compileError("sapo.automatic: .types must hold one type or more");
    return struct {
        pub const sapo_automatic_module = Module;
        pub const sapo_automatic_options = options;
        pub const sapo_automatic_tables = tables;

        /// The proof of the function at `path`, such as `add`, `Counter.add` or `last(u8)`, which
        /// a replay test runs.
        pub fn proof(comptime path: []const u8) fn () void {
            const Call = sapo_automatic_generic.Call(Module, options, tables.shapes, path);
            const contract = sapo_automatic_contract.of(Module, options, path);
            return Entry(Call, options.slice_len_max, proof_prefix ++ path, contract).body;
        }
    };
}

/// How a proof makes one argument. A sentinel slice is a `[:s]T`, and a sentinel many is a
/// `[*:s]T` (decision 40). A slice whose elements hold slices is a value (decision 62).
const Kind = enum { value, one, slice, sentinel_slice, sentinel_many, allocator };

fn kind_of(comptime T: type) ?Kind {
    if (T == std.mem.Allocator) return .allocator;
    if (@typeInfo(T) == .pointer) return kind_of_pointer(T);
    return if (sapo_automatic_value.is_supported(T)) .value else null;
}

fn kind_of_pointer(comptime T: type) ?Kind {
    const pointer = @typeInfo(T).pointer;
    if (!sapo_automatic_value.is_supported(pointer.child) or !sapo_automatic_value.points_to_natural(T)) return null;
    if (!sapo_automatic_value.is_plain(pointer.child)) {
        if (pointer.size == .one) return .one;
        return if (sapo_automatic_value.is_supported(T)) .value else null;
    }
    // A `[*]T` has no length, and a `[*c]T` can be null, so they stay skipped.
    if (pointer.sentinel_ptr != null) return switch (pointer.size) {
        .slice => .sentinel_slice,
        .many => .sentinel_many,
        else => null,
    };
    return switch (pointer.size) {
        .one => .one,
        .slice => .slice,
        else => null,
    };
}

/// The reason of a generic function, whose instances the walk makes in its place (decision 34).
pub const generic_reason = "it is generic";

/// Why a function of type `F` takes no automatic proof, or null when it takes one.
pub fn refusal(comptime F: type) ?[]const u8 {
    const info = @typeInfo(F).@"fn";
    // Zig makes a function that returns a type generic, so the return type comes first.
    if (info.return_type) |Return| {
        if (Return == noreturn) return "it returns noreturn";
        if (@typeInfo(Return) == .type) return "it returns a type";
    }
    if (info.is_generic) return generic_reason;
    if (info.is_var_args) return "it takes a variable count of arguments";
    if (info.params.len > arguments_max) return std.fmt.comptimePrint("it has more than {d} parameters", .{arguments_max});
    for (info.params) |param| {
        const T = param.type orelse return generic_reason;
        if (kind_of(T) == null) return "sapo makes no argument of type " ++ @typeName(T);
    }
    return null;
}

/// The storage of each argument that a pointer or a slice points into.
fn Storage(comptime F: type, comptime slice_len_max: usize) type {
    const params = @typeInfo(F).@"fn".params;
    var types: [params.len]type = undefined;
    for (params, 0..) |param, index| {
        const T = param.type.?;
        types[index] = switch (kind_of(T).?) {
            .value, .allocator => void,
            .one => @typeInfo(T).pointer.child,
            .slice => [slice_len_max]@typeInfo(T).pointer.child,
            // One element more than a slice, for the sentinel after the elements.
            .sentinel_slice, .sentinel_many => [slice_len_max + 1]@typeInfo(T).pointer.child,
        };
    }
    return std.meta.Tuple(&types);
}

/// The arrays that the slices inside each argument point into. They stay apart from `Storage`, so an
/// argument of bytes shares no object with an array of pointers.
fn HeldStorage(comptime F: type, comptime slice_len_max: usize) type {
    const params = @typeInfo(F).@"fn".params;
    var types: [params.len]type = undefined;
    for (params, &types) |param, *Array| {
        const T = param.type.?;
        Array.* = switch (kind_of(T).?) {
            .value => sapo_automatic_value.Storage(T, slice_len_max),
            .one => sapo_automatic_value.Storage(@typeInfo(T).pointer.child, slice_len_max),
            else => void,
        };
    }
    return std.meta.Tuple(&types);
}

/// The proof of the call `Call`: `body` runs it in a test, and `run` is the C entry of a proof
/// build. `Call.F` is the type of a function of the arguments that the proof makes, and
/// `Call.positions` holds the place of each of them among the parameters of the function.
/// `name` is the prefix and the path of the function, as `automatic_Counter.add`. It makes the
/// type of each proof its own, so that two names of one function get two exports, which the C
/// backend writes with a `#define` each. A proof with `contract` assumes its `requires` before it
/// calls the marker of the call, so a `requires` that no input meets makes the proof vacuous.
pub fn Entry(comptime Call: type, comptime slice_len_max: usize, comptime name: []const u8, comptime contract: ?sapo.ContractCheck) type {
    return struct {
        const proof_name = name;
        pub fn run() callconv(.c) void {
            body();
        }

        pub fn body() void {
            @setEvalBranchQuota(sapo_automatic_value.branches_max);
            const F = Call.F;
            var storage: Storage(F, slice_len_max) = undefined;
            var held: HeldStorage(F, slice_len_max) = undefined;
            var arguments: std.meta.ArgsTuple(F) = undefined;
            inline for (@typeInfo(F).@"fn".params, 0..) |param, index| {
                mark(argument_number(Call, index));
                const T = param.type.?;
                switch (comptime kind_of(T).?) {
                    .value => arguments[index] = sapo_automatic_value.any(T, slice_len_max, &held[index]),
                    .allocator => arguments[index] = sapo.allocator,
                    .one => {
                        storage[index] = sapo_automatic_value.any(@typeInfo(T).pointer.child, slice_len_max, &held[index]);
                        arguments[index] = &storage[index];
                    },
                    .slice => arguments[index] = sapo.any_slice(@typeInfo(T).pointer.child, &storage[index]),
                    .sentinel_slice => arguments[index] = any_sentinel(T, &storage[index]),
                    .sentinel_many => arguments[index] = any_sentinel(T, &storage[index]).ptr,
                }
            }
            if (comptime contract) |checked| sapo_automatic_contract.assume_requires(checked, F, arguments);
            mark(0);
            const result = if (comptime contract) |checked| sapo_automatic_contract.call(checked, Call, arguments) else Call.call(arguments);
            check_rules(Call, name[proof_prefix.len..], &storage, result);
            release(F, result, arguments);
        }
    };
}

/// The slice with a sentinel that an argument of the pointer type `T` takes, in `storage`.
inline fn any_sentinel(comptime T: type, storage: []@typeInfo(T).pointer.child) [:@typeInfo(T).pointer.sentinel().?]@typeInfo(T).pointer.child {
    const pointer = @typeInfo(T).pointer;
    return sapo.any_sentinel_slice(pointer.child, comptime pointer.sentinel().?, storage);
}

/// The number of the argument `index` of the proof of `Call`, from 1, among the parameters of the
/// function: the `items` of `last(comptime T: type, items: []const T)` is argument 2.
fn argument_number(comptime Call: type, comptime index: usize) usize {
    return Call.positions[index] + 1;
}

/// Checks the rule of each value that the call of `function` can change: the value at each
/// pointer argument that is not `const`, and the result (decision 32).
inline fn check_rules(comptime Call: type, comptime function: []const u8, storage: anytype, result: anytype) void {
    inline for (@typeInfo(Call.F).@"fn".params, 0..) |param, index| {
        const T = param.type.?;
        if (comptime kind_of(T).? == .one and !@typeInfo(T).pointer.is_const) {
            sapo_type.check_argument(function, argument_number(Call, index), storage[index]);
        }
    }
    sapo_type.check_result(function, result);
}

/// Frees a slice that `function` returns when it took an allocator: the caller owns that slice.
/// Drops each other result, and an error.
fn release(comptime F: type, result: @typeInfo(F).@"fn".return_type.?, arguments: std.meta.ArgsTuple(F)) void {
    if (comptime allocator_index(F) == null) return;
    const index = comptime allocator_index(F).?;
    const Result = @TypeOf(result);
    if (@typeInfo(Result) == .error_union) {
        const value = result catch return;
        return free_slice(arguments[index], value);
    }
    free_slice(arguments[index], result);
}

fn free_slice(allocator: std.mem.Allocator, value: anytype) void {
    const T = @TypeOf(value);
    if (@typeInfo(T) == .optional) {
        if (value) |held| free_slice(allocator, held);
        return;
    }
    if (@typeInfo(T) == .pointer and @typeInfo(T).pointer.size == .slice) allocator.free(value);
}

/// The index of the first parameter of type `std.mem.Allocator`, or null.
fn allocator_index(comptime F: type) ?usize {
    for (@typeInfo(F).@"fn".params, 0..) |param, index| {
        if (param.type.? == std.mem.Allocator) return index;
    }
    return null;
}

/// Calls the marker of the argument `index` in a proof build, so that the driver names each
/// input after its argument.
inline fn mark(comptime index: usize) void {
    if (!proof_build) return;
    Marker(index).call();
}

pub fn Marker(comptime index: usize) type {
    return struct {
        const marker_index = index;
        pub fn call() callconv(.c) void {}
    };
}

const testing = std.testing;
const replay_taken = @import("sapo_replay.zig").replay_taken;

/// A module of the tests: a function of each kind that a set proves or skips.
const Sample = struct {
    pub var seen: [3]u64 = .{ 0, 0, 0 };

    pub fn add(a: u8, b: *const u16, c: []const u8) void {
        seen = .{ a, b.*, c.len };
    }
    pub const add_again = add;

    pub fn copy(allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error![]u8 {
        return allocator.dupe(u8, bytes);
    }

    pub fn identity(comptime T: type, value: T) T {
        return value;
    }

    pub fn stop() noreturn {
        @panic("stop");
    }

    pub fn kind() type {
        return u8;
    }

    pub fn call(callback: *const fn () void) void {
        callback();
    }

    pub fn zeros(comptime len: u8) [len]u8 {
        return @splat(0);
    }

    pub fn length(text: [*c]const u8) usize {
        return text[0];
    }

    pub fn first(raw: extern union { byte: u8, word: u16 }) u8 {
        return raw.byte;
    }

    pub fn wide(_: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8, _: u8) void {}

    pub fn maybe_copy(allocator: std.mem.Allocator, bytes: []const u8) ?[]u8 {
        return allocator.dupe(u8, bytes) catch null;
    }
};

/// The functions of `Sample` that take no proof: each one shows a reason of `refusal`.
const sample_refused = [_][]const u8{ "identity", "stop", "kind", "call", "zeros", "length", "first", "wide" };

test "functions gives each public function once, and the reason of each that takes no proof" {
    const found = comptime sapo_automatic_walk.functions(Sample, .{ .exclude = &.{ "copy", "maybe_copy" } }, .{});
    const names = [_][]const u8{"add"} ++ sample_refused;
    try testing.expectEqual(names.len, found.len);
    for (names, found) |name, function| try testing.expectEqualStrings(name, function.name);
    try testing.expectEqual(null, found[0].refused);
    const no_shapes_reason = @import("sapo_automatic_instance.zig").no_shapes_reason;
    const reasons = [_][]const u8{
        no_shapes_reason,
        "it returns noreturn",
        "it returns a type",
        "sapo makes no argument of type *const fn () void",
        no_shapes_reason,
        "sapo makes no argument of type [*c]const u8",
        "sapo makes no argument of type " ++ @typeName(@typeInfo(@TypeOf(Sample.first)).@"fn".params[0].type.?),
        std.fmt.comptimePrint("it has more than {d} parameters", .{arguments_max}),
    };
    for (reasons, found[1..]) |reason, function| try testing.expectEqualStrings(reason, function.refused.?);
    // A declaration of a C function with a variable count of arguments needs its symbol.
    try testing.expectEqualStrings("it takes a variable count of arguments", comptime refusal(fn (c_int, ...) callconv(.c) c_int).?);
}

test "a proof gives each argument its inputs, a pointer one value and a slice its storage" {
    const Set = AutomaticWith(Sample, .{}, .{});
    try testing.expectEqual(7, replay_taken(Set.proof("add"), &.{ 7, 300, 1, 2, 3, 4, 2 }));
    try testing.expectEqual([3]u64{ 7, 300, 2 }, Sample.seen);
    const Narrow = AutomaticWith(Sample, .{ .slice_len_max = 1 }, .{});
    try testing.expectEqual(4, replay_taken(Narrow.proof("add"), &.{ 9, 8, 1, 1 }));
    try testing.expectEqual([3]u64{ 9, 8, 1 }, Sample.seen);
}

test "a proof frees the slice that a function returns from the allocator that it took" {
    const Set = AutomaticWith(Sample, .{}, .{});
    // The allocation does not fail, and std.testing.allocator finds a leak if the proof keeps it.
    try testing.expectEqual(6, replay_taken(Set.proof("copy"), &.{ 1, 2, 3, 4, 3, 0 }));
    try testing.expectEqual(6, replay_taken(Set.proof("maybe_copy"), &.{ 1, 2, 3, 4, 3, 0 }));
    // The allocation fails, and the function gives null.
    try testing.expectEqual(6, replay_taken(Set.proof("maybe_copy"), &.{ 1, 2, 3, 4, 3, 1 }));
}

/// A module of the tests whose type makes its values on new memory and keeps a rule.
const Held = struct {
    pub const Bytes = struct {
        items: []const u8,

        pub fn sapo_any() Bytes {
            return .{ .items = sapo.any_new_slice(u8, 2) };
        }

        pub fn sapo_invariant(bytes: Bytes) bool {
            return bytes.items.len > 0;
        }
    };
    pub var seen: usize = 0;

    pub fn count(bytes: *Bytes) void {
        seen = bytes.items.len;
    }
};

/// A module of the tests whose rule counts its calls.
const Watched = struct {
    pub const Mark = struct {
        value: u8,
        pub var calls: u32 = 0;

        pub fn sapo_invariant(_: Mark) bool {
            calls += 1;
            return true;
        }
    };

    pub fn touch(changed: *Mark, kept: *const Mark) Mark {
        changed.value +%= kept.value;
        return changed.*;
    }
};

/// A module of the tests whose function takes two pointers with a sentinel (decision 40).
const Terminated = struct {
    pub var seen: [3]usize = .{ 0, 0, 0 };

    pub fn measure(text: [:0]const u8, wide: [*:0xffff]u16) void {
        var count: usize = 0;
        while (wide[count] != 0xffff) count += 1;
        seen = .{ text.len, text[text.len], count };
    }
};

test "the walk makes an argument of a pointer with a sentinel, and of no other many pointer" {
    // Each reason is compared at run time, so a walk that refuses a type fails here.
    try testing.expectEqualStrings("", comptime refusal(@TypeOf(Terminated.measure)) orelse "");
    try testing.expectEqualStrings("sapo makes no argument of type [*]const u8", comptime refusal(fn ([*]const u8) void) orelse "");
    // A sentinel of an element type that `sapo.any` does not make takes no argument either.
    try testing.expectEqualStrings("sapo makes no argument of type [:null]const ?*const u8", comptime refusal(fn ([:null]const ?*const u8) void) orelse "");
    // The proof compiles only for a function that the walk takes.
    if (comptime refusal(@TypeOf(Terminated.measure)) == null) try replay_measure();
}

/// Replays the proof of `Terminated.measure`. The text holds a 0 before its sentinel, and the
/// wide text stops at its first 0xffff.
fn replay_measure() !void {
    const Set = AutomaticWith(Terminated, .{}, .{});
    const inputs = [_]u64{ 'a', 'b', 0, 'd', 3, 1, 0xffff, 3, 4, 4 };
    try testing.expectEqual(inputs.len, replay_taken(Set.proof("measure"), &inputs));
    try testing.expectEqual([3]usize{ 3, 0, 1 }, Terminated.seen);
}

test "the walk makes an argument of each float type but the 80-bit one" {
    // CBMC computes an 80-bit float as another type, so a set skips its function (decision 42).
    try testing.expectEqualStrings("sapo makes no argument of type f80", comptime refusal(fn (f80) void) orelse "");
    try testing.expectEqualStrings("", comptime refusal(fn (f16, f32, f64, f128) void) orelse "");
}

test "a proof checks the rule of a mutable argument and of the result after the call" {
    const Set = AutomaticWith(Watched, .{}, .{});
    Watched.Mark.calls = 0;
    try testing.expectEqual(2, replay_taken(Set.proof("touch"), &.{ 1, 2 }));
    // Two values that sapo.any makes, the mutable argument after the call, and the result.
    try testing.expectEqual(4, Watched.Mark.calls);
}

test "a proof makes an argument of a type that makes its own values, and keeps its rule" {
    try testing.expectEqual(null, comptime refusal(fn (Held.Bytes) void));
    const Set = AutomaticWith(Held, .{}, .{});
    try testing.expectEqual(3, replay_taken(Set.proof("count"), &.{ 4, 5, 1 }));
    try testing.expectEqual(1, Held.seen);
}

test {
    _ = sapo_automatic_contract;
}

test "argument_number counts each parameter of the function, a comptime one too" {
    const Instance = @import("sapo_automatic_instance.zig").Instance;
    const Identity = Instance(Sample.identity, &.{ .{ .type_value = u16 }, .{ .runtime = u16 } });
    try testing.expectEqual(2, comptime argument_number(Identity, 0));
    const Add = @import("sapo_automatic_instance.zig").Plain(Sample.add);
    try testing.expectEqual(1, comptime argument_number(Add, 0));
    try testing.expectEqual(3, comptime argument_number(Add, 2));
}
