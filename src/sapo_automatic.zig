//! Automatic proofs (decision 31): a proof for each public function of a module, which calls the
//! function once with any value for each parameter. A proof file declares a set of them with
//! `pub const <set> = sapo.automatic(module, .{...});`, and the proof build makes one proof for
//! each function that it can call, named `automatic_<function>`.

const std = @import("std");
const sapo = @import("sapo.zig");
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
    /// The names of the functions that take no proof, such as a function with a precondition.
    exclude: []const []const u8 = &.{},
    /// The SAT solver of each proof, as `sapo.Options.solver` names it.
    solver: ?sapo.Solver = null,
    /// The MiB of memory that CBMC may hold on each proof, as `sapo.Options.memory_mib` sets it.
    memory_mib: ?u32 = null,
    /// The object bits of each proof, as `sapo.Options.object_bits` sets them.
    object_bits: ?u32 = null,
};

/// A set of automatic proofs of the public functions of `Module`. `proof("<function>")` gives the
/// proof of one function, for `sapo.replay`.
pub fn Automatic(comptime Module: type, comptime options: AutomaticOptions) type {
    if (options.slice_len_max == 0) @compileError("sapo.automatic: .slice_len_max must be 1 or more");
    return struct {
        pub const sapo_automatic_module = Module;
        pub const sapo_automatic_options = options;

        /// The proof of the function `name`, which a replay test runs.
        pub fn proof(comptime name: []const u8) fn () void {
            return Entry(@field(Module, name), options.slice_len_max, proof_prefix ++ name).body;
        }
    };
}

/// How a proof makes one argument.
const Kind = enum { value, one, slice, allocator };

fn kind_of(comptime T: type) ?Kind {
    if (T == std.mem.Allocator) return .allocator;
    if (@typeInfo(T) != .pointer) return if (value_supported(T)) .value else null;
    const pointer = @typeInfo(T).pointer;
    if (pointer.sentinel_ptr != null or !value_supported(pointer.child)) return null;
    return switch (pointer.size) {
        .one => .one,
        .slice => .slice,
        else => null,
    };
}

/// Whether `sapo.any` gives a value of `T`.
fn value_supported(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .void, .bool, .int, .float, .@"enum" => true,
        .@"struct" => |info| info.backing_integer != null or fields_supported(info.fields),
        .array => |array| value_supported(array.child),
        .vector => |vector| value_supported(vector.child),
        .optional => |optional| value_supported(optional.child),
        .error_union => |error_union| @typeInfo(error_union.error_set).error_set != null and value_supported(error_union.payload),
        .@"union" => |info| info.tag_type != null and fields_supported(info.fields),
        else => false,
    };
}

fn fields_supported(comptime fields: anytype) bool {
    for (fields) |field| {
        const is_comptime = @hasField(@TypeOf(field), "is_comptime") and field.is_comptime;
        if (!is_comptime and !value_supported(field.type)) return false;
    }
    return true;
}

/// Why a function of type `F` takes no automatic proof, or null when it takes one.
pub fn refusal(comptime F: type) ?[]const u8 {
    const info = @typeInfo(F).@"fn";
    // Zig makes a function that returns a type generic, so the return type comes first.
    if (info.return_type) |Return| {
        if (Return == noreturn) return "it returns noreturn";
        if (@typeInfo(Return) == .type) return "it returns a type";
    }
    if (info.is_generic) return "it is generic";
    if (info.is_var_args) return "it takes a variable count of arguments";
    if (info.params.len > arguments_max) return std.fmt.comptimePrint("it has more than {d} parameters", .{arguments_max});
    for (info.params) |param| {
        const T = param.type orelse return "it is generic";
        if (kind_of(T) == null) return "sapo makes no argument of type " ++ @typeName(T);
    }
    return null;
}

/// A public function of a module, and why it takes no proof, or null.
pub const Function = struct {
    name: []const u8,
    refused: ?[]const u8,
};

/// Each public function of `Module` that `options` does not exclude, once: a name that holds the
/// function of an earlier name, such as a deprecated alias, is left out, and so is each alias of
/// an excluded name.
pub fn functions(comptime Module: type, comptime options: AutomaticOptions) []const Function {
    comptime {
        // The walk of a module of a few dozen functions passes Zig's default quota.
        @setEvalBranchQuota(1_000_000);
        check_exclude(Module, options);
        var found: []const Function = &.{};
        var walked: []const []const u8 = &.{};
        for (@typeInfo(Module).@"struct".decls) |decl| {
            // The type first: a module's `pub var` has no value at comptime.
            if (@typeInfo(@TypeOf(@field(Module, decl.name))) != .@"fn") continue;
            const value = @field(Module, decl.name);
            if (is_alias(Module, walked, value)) continue;
            walked = walked ++ .{decl.name};
            if (excluded(decl.name, options)) continue;
            found = found ++ .{Function{ .name = decl.name, .refused = refusal(@TypeOf(value)) }};
        }
        return found;
    }
}

fn is_alias(comptime Module: type, comptime earlier: []const []const u8, comptime value: anytype) bool {
    for (earlier) |name| {
        const other = @field(Module, name);
        if (@TypeOf(other) == @TypeOf(value) and &other == &value) return true;
    }
    return false;
}

fn excluded(comptime name: []const u8, comptime options: AutomaticOptions) bool {
    for (options.exclude) |other| {
        if (std.mem.eql(u8, other, name)) return true;
    }
    return false;
}

/// Refuses a name of `.exclude` that names no public function of `Module`.
fn check_exclude(comptime Module: type, comptime options: AutomaticOptions) void {
    for (options.exclude) |name| {
        if (!@hasDecl(Module, name)) @compileError("sapo.automatic: .exclude names " ++ name ++ ", which the module does not declare");
    }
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
        };
    }
    return std.meta.Tuple(&types);
}

/// The proof of `function`: `body` runs it in a test, and `run` is the C entry of a proof build.
/// `name` makes the type of each proof its own, so that two names of one function get two
/// exports, which the C backend writes with a `#define` each.
fn Entry(comptime function: anytype, comptime slice_len_max: usize, comptime name: []const u8) type {
    return struct {
        const proof_name = name;
        pub fn run() callconv(.c) void {
            body();
        }

        pub fn body() void {
            const F = @TypeOf(function);
            var storage: Storage(F, slice_len_max) = undefined;
            var arguments: std.meta.ArgsTuple(F) = undefined;
            inline for (@typeInfo(F).@"fn".params, 0..) |param, index| {
                mark(index + 1);
                const T = param.type.?;
                switch (comptime kind_of(T).?) {
                    .value => arguments[index] = sapo.any(T),
                    .allocator => arguments[index] = sapo.allocator,
                    .one => {
                        storage[index] = sapo.any(@typeInfo(T).pointer.child);
                        arguments[index] = &storage[index];
                    },
                    .slice => arguments[index] = sapo.any_slice(@typeInfo(T).pointer.child, &storage[index]),
                }
            }
            mark(0);
            release(F, @call(.auto, function, arguments), arguments);
        }
    };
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

fn Marker(comptime index: usize) type {
    return struct {
        const marker_index = index;
        pub fn call() callconv(.c) void {}
    };
}

/// Each automatic set of `Proofs`: its public declarations whose type holds
/// `sapo_automatic_module`, with their names.
pub fn sets(comptime Proofs: type) []const []const u8 {
    comptime {
        var found: []const []const u8 = &.{};
        for (@typeInfo(Proofs).@"struct".decls) |decl| {
            if (@TypeOf(@field(Proofs, decl.name)) != type) continue;
            const value = @field(Proofs, decl.name);
            if (@typeInfo(value) != .@"struct") continue;
            if (@hasDecl(value, "sapo_automatic_module")) found = found ++ .{decl.name};
        }
        return found;
    }
}

/// The manifest lines of each automatic proof of `Proofs`, as `sapo.manifest` writes a proof's,
/// with `automatic=<set>/<function>`. `namespace` is the struct of the proof file that holds them.
pub fn manifest(comptime Proofs: type, comptime namespace: []const u8) []const u8 {
    comptime {
        check_names(Proofs);
        var text: []const u8 = "";
        for (sets(Proofs)) |set| {
            const Set = @field(Proofs, set);
            const options = Set.sapo_automatic_options;
            const solver = if (options.solver) |chosen| @tagName(chosen) else "null";
            for (functions(Set.sapo_automatic_module, options)) |function| {
                if (function.refused != null) continue;
                text = text ++ std.fmt.comptimePrint("{s}{s} unwind={?d} should_fail=false solver={s} memory_mib={?d} object_bits={?d} stubs=0 invariants= contract=null namespace={s} automatic={s}/{s}\n", .{
                    proof_prefix, function.name, options.unwind, solver, options.memory_mib, options.object_bits, namespace, set, function.name,
                });
            }
        }
        return text;
    }
}

/// Each function of each set of `Proofs` that takes no proof, one line each: the proof's name,
/// a tab, and the reason.
pub fn skipped(comptime Proofs: type) []const u8 {
    comptime {
        var text: []const u8 = "";
        for (sets(Proofs)) |set| {
            const Set = @field(Proofs, set);
            for (functions(Set.sapo_automatic_module, Set.sapo_automatic_options)) |function| {
                const reason = function.refused orelse continue;
                text = text ++ proof_prefix ++ function.name ++ "\t" ++ reason ++ "\n";
            }
        }
        return text;
    }
}

/// Refuses two automatic proofs of one name, from two sets.
fn check_names(comptime Proofs: type) void {
    var names: []const []const u8 = &.{};
    for (sets(Proofs)) |set| {
        const Set = @field(Proofs, set);
        for (functions(Set.sapo_automatic_module, Set.sapo_automatic_options)) |function| {
            if (function.refused != null) continue;
            for (names) |other| {
                if (std.mem.eql(u8, other, function.name)) @compileError("sapo.automatic: two sets prove a function named " ++
                    function.name ++ "; exclude it from one of them");
            }
            names = names ++ .{function.name};
        }
    }
}

/// Exports each automatic proof of `Proofs` as `sapo_automatic_<function>`, and the markers of
/// the arguments when the file holds a set.
pub fn export_proofs(comptime Proofs: type) void {
    comptime {
        if (sets(Proofs).len == 0) return;
        for (0..arguments_max + 1) |index| {
            @export(&Marker(index).call, .{ .name = std.fmt.comptimePrint("{s}{d}", .{ argument_prefix, index }) });
        }
        for (sets(Proofs)) |set| {
            const Set = @field(Proofs, set);
            const options = Set.sapo_automatic_options;
            for (functions(Set.sapo_automatic_module, options)) |function| {
                if (function.refused != null) continue;
                const name = proof_prefix ++ function.name;
                const Proof = Entry(@field(Set.sapo_automatic_module, function.name), options.slice_len_max, name);
                @export(&Proof.run, .{ .name = sapo.export_prefix ++ name });
            }
        }
    }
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

    pub fn length(text: [:0]const u8) usize {
        return text.len;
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
    const found = comptime functions(Sample, .{ .exclude = &.{ "copy", "maybe_copy" } });
    const names = [_][]const u8{"add"} ++ sample_refused;
    try testing.expectEqual(names.len, found.len);
    for (names, found) |name, function| try testing.expectEqualStrings(name, function.name);
    try testing.expectEqual(null, found[0].refused);
    const reasons = [_][]const u8{
        "it is generic",
        "it returns noreturn",
        "it returns a type",
        "sapo makes no argument of type *const fn () void",
        "it is generic",
        "sapo makes no argument of type [:0]const u8",
        "sapo makes no argument of type " ++ @typeName(@typeInfo(@TypeOf(Sample.first)).@"fn".params[0].type.?),
        std.fmt.comptimePrint("it has more than {d} parameters", .{arguments_max}),
    };
    for (reasons, found[1..]) |reason, function| try testing.expectEqualStrings(reason, function.refused.?);
    // A declaration of a C function with a variable count of arguments needs its symbol.
    try testing.expectEqualStrings("it takes a variable count of arguments", comptime refusal(fn (c_int, ...) callconv(.c) c_int).?);
}

test "manifest writes a line for each proof of each set, and skipped one for each skip" {
    const Proofs = struct {
        pub var count: u32 = 0;
        pub const sample = Automatic(Sample, .{ .unwind = 4, .memory_mib = 512, .exclude = &(.{"maybe_copy"} ++ sample_refused[0..3].*) });
        // A second set skips a function of the first: a skip proves no name twice.
        pub const again = Automatic(Sample, .{ .exclude = &(.{ "add", "copy", "maybe_copy" } ++ sample_refused[0..3].* ++ sample_refused[4..].*) });
    };
    try testing.expectEqualStrings(
        "automatic_add unwind=4 should_fail=false solver=null memory_mib=512 object_bits=null stubs=0 invariants= contract=null namespace=proofs automatic=sample/add\n" ++
            "automatic_copy unwind=4 should_fail=false solver=null memory_mib=512 object_bits=null stubs=0 invariants= contract=null namespace=proofs automatic=sample/copy\n",
        comptime manifest(Proofs, "proofs"),
    );
    const call = "automatic_call\tsapo makes no argument of type *const fn () void\n";
    try testing.expectEqualStrings(call ++ "automatic_zeros\tit is generic\n", (comptime skipped(Proofs))[0 .. call.len + "automatic_zeros\tit is generic\n".len]);
    try testing.expect(std.mem.endsWith(u8, comptime skipped(Proofs), "\n" ++ call));
}

test "a proof gives each argument its inputs, a pointer one value and a slice its storage" {
    const Set = Automatic(Sample, .{});
    try testing.expectEqual(7, replay_taken(Set.proof("add"), &.{ 7, 300, 1, 2, 3, 4, 2 }));
    try testing.expectEqual([3]u64{ 7, 300, 2 }, Sample.seen);
    const Narrow = Automatic(Sample, .{ .slice_len_max = 1 });
    try testing.expectEqual(4, replay_taken(Narrow.proof("add"), &.{ 9, 8, 1, 1 }));
    try testing.expectEqual([3]u64{ 9, 8, 1 }, Sample.seen);
}

test "a proof frees the slice that a function returns from the allocator that it took" {
    const Set = Automatic(Sample, .{});
    // The allocation does not fail, and std.testing.allocator finds a leak if the proof keeps it.
    try testing.expectEqual(6, replay_taken(Set.proof("copy"), &.{ 1, 2, 3, 4, 3, 0 }));
    try testing.expectEqual(6, replay_taken(Set.proof("maybe_copy"), &.{ 1, 2, 3, 4, 3, 0 }));
    // The allocation fails, and the function gives null.
    try testing.expectEqual(6, replay_taken(Set.proof("maybe_copy"), &.{ 1, 2, 3, 4, 3, 1 }));
}
