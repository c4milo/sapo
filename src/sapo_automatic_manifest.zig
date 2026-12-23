//! The walk of the automatic sets of a proof file (decision 31): the lines of the manifest, the
//! functions that a set skips, and the export of each proof and of each marker of an argument.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_automatic = @import("sapo_automatic.zig");
const proof_prefix = sapo_automatic.proof_prefix;
const argument_prefix = sapo_automatic.argument_prefix;
const arguments_max = sapo_automatic.arguments_max;
const sapo_automatic_walk = @import("sapo_automatic_walk.zig");
const functions = sapo_automatic_walk.functions;
const Call = @import("sapo_automatic_generic.zig").Call;
const Entry = sapo_automatic.Entry;
const Marker = sapo_automatic.Marker;
const sapo_automatic_contract = @import("sapo_automatic_contract.zig");
const sapo_options = @import("sapo_options.zig");
const contract_of = sapo_automatic_contract.of;
const sapo_proofs = @import("sapo_proofs.zig");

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
            const Module = Set.sapo_automatic_module;
            const options = Set.sapo_automatic_options;
            sapo_automatic_contract.check_contracts(Module, options, Set.sapo_automatic_tables);
            sapo_options.check_copy_len("the set " ++ set, options.copy_len_max);
            const solver = if (options.solver) |chosen| @tagName(chosen) else "null";
            for (functions(Module, options, Set.sapo_automatic_tables)) |function| {
                if (function.refused != null) continue;
                const places_len: ?u32 = if (contract_of(Module, options, function.path)) |checked| checked.places_len else null;
                text = text ++ std.fmt.comptimePrint("{s}{s} unwind={?d} should_fail=false reach_checks={} paths={} undefined_reads={?} {s}solver={s} memory_mib={?d} object_bits={?d} stubs=0 invariants= contract={?d} namespace={s} automatic={s}/{s}\n", .{
                    proof_prefix, function.name, options.unwind, options.reach_checks, options.paths, options.undefined_reads, sapo_options.copy_text(options.copy_len_max), solver, options.memory_mib, options.object_bits, places_len, namespace, set, function.path,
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
            for (functions(Set.sapo_automatic_module, Set.sapo_automatic_options, Set.sapo_automatic_tables)) |function| {
                const reason = function.refused orelse continue;
                text = text ++ proof_prefix ++ function.name ++ "\t" ++ reason ++ "\n";
            }
        }
        return text;
    }
}

/// Each instance of a generic function that each set of `Proofs` makes, one line each: the name
/// of the set, a tab, the `@typeName` of its module, a tab, and the path of the instance. The list
/// makes no instance, so it compiles where an instance does not (decision 35).
pub fn instances(comptime Proofs: type) []const u8 {
    comptime {
        var text: []const u8 = "";
        for (sets(Proofs)) |set| {
            const Set = @field(Proofs, set);
            const Module = Set.sapo_automatic_module;
            for (sapo_automatic_walk.listed(Module, Set.sapo_automatic_options, Set.sapo_automatic_tables)) |function| {
                // Only an instance has its types in its path, and the list gives it no reason.
                if (std.mem.indexOfScalar(u8, function.path, '(') == null) continue;
                text = text ++ set ++ "\t" ++ @typeName(Module) ++ "\t" ++ function.path ++ "\n";
            }
        }
        return text;
    }
}

/// Exports the proof of the instance at `path` of the set `set` of `Proofs`, as `export_proofs`
/// does. `sapo refusals` compiles it on its own to learn whether Zig refuses it (decision 35).
pub fn export_instance(comptime Proofs: type, comptime set: []const u8, comptime path: []const u8) void {
    comptime {
        const Set = @field(Proofs, set);
        const options = Set.sapo_automatic_options;
        const Proof = Entry(Call(Set.sapo_automatic_module, options, Set.sapo_automatic_tables.shapes, path), options.slice_len_max, proof_prefix ++ path, null);
        @export(&Proof.run, .{ .name = sapo.export_prefix ++ proof_prefix ++ sapo_automatic_walk.symbol(path) });
    }
}

/// Refuses two automatic proofs of one name, from two sets.
fn check_names(comptime Proofs: type) void {
    var names: []const []const u8 = &.{};
    for (sets(Proofs)) |set| {
        const Set = @field(Proofs, set);
        for (functions(Set.sapo_automatic_module, Set.sapo_automatic_options, Set.sapo_automatic_tables)) |function| {
            if (function.refused != null) continue;
            for (names) |other| {
                if (std.mem.eql(u8, other, function.name)) @compileError("sapo.automatic: two sets prove a function named " ++
                    function.path ++ "; exclude it from one of them");
            }
            names = names ++ .{function.name};
        }
    }
}

/// Exports each automatic proof of `Proofs` as `sapo_automatic_<name>`, and the markers of
/// the arguments when the file holds a set.
pub fn export_proofs(comptime Proofs: type) void {
    comptime {
        if (sets(Proofs).len == 0) return;
        for (0..arguments_max + 1) |index| {
            @export(&Marker(index).call, .{ .name = std.fmt.comptimePrint("{s}{d}", .{ argument_prefix, index }) });
        }
        for (sets(Proofs)) |set| {
            const Set = @field(Proofs, set);
            const Module = Set.sapo_automatic_module;
            const options = Set.sapo_automatic_options;
            for (functions(Module, options, Set.sapo_automatic_tables)) |function| {
                if (function.refused != null) continue;
                const contract = contract_of(Module, options, function.path);
                const Proof = Entry(Call(Module, options, Set.sapo_automatic_tables.shapes, function.path), options.slice_len_max, proof_prefix ++ function.path, contract);
                @export(&Proof.run, .{ .name = sapo.export_prefix ++ proof_prefix ++ function.name });
                if (contract) |checked| sapo_proofs.export_contract(proof_prefix ++ function.name, checked);
            }
        }
    }
}

const testing = std.testing;

/// A module of the tests: two functions that a set proves, and two that it skips.
const Sample = struct {
    pub var count: u32 = 0;

    pub fn add(a: u8, b: u8) u8 {
        return a +% b;
    }

    pub fn copy(allocator: std.mem.Allocator, bytes: []const u8) std.mem.Allocator.Error![]u8 {
        return allocator.dupe(u8, bytes);
    }

    pub fn call(callback: *const fn () void) void {
        callback();
    }

    pub fn zeros(comptime len: u8) [len]u8 {
        return @splat(0);
    }
};

test "manifest writes a line for each proof of each set, and skipped one for each skip" {
    const Proofs = struct {
        pub var count: u32 = 0;
        pub const sample = sapo_automatic.AutomaticWith(Sample, .{ .unwind = 4, .memory_mib = 512, .reach_checks = false, .paths = true, .copy_len_max = 8 }, .{});
        // A second set skips a function of the first: a skip proves no name twice.
        pub const again = sapo_automatic.AutomaticWith(Sample, .{ .exclude = &.{ "add", "copy" } }, .{});
    };
    try testing.expectEqualStrings(
        "automatic_add unwind=4 should_fail=false reach_checks=false paths=true undefined_reads=null copy_len_max=8 solver=null memory_mib=512 object_bits=null stubs=0 invariants= contract=null namespace=proofs automatic=sample/add\n" ++
            "automatic_copy unwind=4 should_fail=false reach_checks=false paths=true undefined_reads=null copy_len_max=8 solver=null memory_mib=512 object_bits=null stubs=0 invariants= contract=null namespace=proofs automatic=sample/copy\n",
        comptime manifest(Proofs, "proofs"),
    );
    const no_shapes_reason = @import("sapo_automatic_instance.zig").no_shapes_reason;
    const skips = "automatic_call\tSapo makes no argument of type *const fn () void\nautomatic_zeros\t" ++ no_shapes_reason ++ "\n";
    try testing.expectEqualStrings(skips ++ skips, comptime skipped(Proofs));
    try testing.expectEqual(2, (comptime sets(Proofs)).len);
}

/// A module of the tests whose type states a rule.
const Methods = struct {
    pub const Counter = struct {
        count: u8,
        pub fn sapo_invariant(_: Counter) bool {
            return true;
        }
        pub fn add(counter: *Counter) void {
            counter.count +%= 1;
        }
    };
};

const counter_contract = sapo.Contract(Methods.Counter.add, struct {
    pub fn modifies(counter: *Methods.Counter) struct { *Methods.Counter } {
        return .{counter};
    }
});

test "manifest gives the count of the places of the contract of each function that a set checks" {
    const Proofs = struct {
        pub const typed = sapo_automatic.AutomaticWith(Methods, .{ .contracts = &.{counter_contract.checked} }, .{});
    };
    const text = comptime manifest(Proofs, "");
    try testing.expect(std.mem.indexOf(u8, text, " contract=1 namespace= automatic=typed/Counter.add\n") != null);
}

test "manifest names the proof of a method after its path" {
    const Proofs = struct {
        pub const typed = sapo_automatic.AutomaticWith(Methods, .{}, .{});
    };
    try testing.expectEqualStrings(
        "automatic_Counter_add unwind=8 should_fail=false reach_checks=true paths=false undefined_reads=null solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=proofs automatic=typed/Counter.add\n",
        comptime manifest(Proofs, "proofs"),
    );
}

/// A module of the tests with generic functions: `half` takes no `bool`, and `zeros` has no
/// shapes.
const Halves = struct {
    pub fn half(value: anytype) @TypeOf(value) {
        return value / 2;
    }
    pub fn pick(comptime T: type, value: T) T {
        return value;
    }
    pub fn zeros(comptime len: u8) [len]u8 {
        return @splat(0);
    }
    pub fn plain(value: u8) u8 {
        return value;
    }
};

const halves_shapes = struct {
    pub const @"sapo_automatic_manifest.Halves" = struct {
        pub const half = .{.{.{ .kind = .any, .of = 0 }}};
        pub const pick = .{.{ .{ .kind = .comptime_type, .of = 0 }, .{ .kind = .value, .of = 0 } }};
    };
};

test "instances lists each instance of each set with its module, makes none, and leaves out an excluded one" {
    const Proofs = struct {
        pub const halves = sapo_automatic.AutomaticWith(Halves, .{ .types = &.{ u8, bool }, .exclude = &.{"pick(bool)"} }, .{ .shapes = halves_shapes });
        pub const sample = sapo_automatic.AutomaticWith(Sample, .{}, .{});
    };
    // half(bool) does not compile, and the list makes no instance.
    try testing.expectEqualStrings(
        "halves\tsapo_automatic_manifest.Halves\thalf(u8)\n" ++
            "halves\tsapo_automatic_manifest.Halves\thalf(bool)\n" ++
            "halves\tsapo_automatic_manifest.Halves\tpick(u8)\n",
        comptime instances(Proofs),
    );
}
