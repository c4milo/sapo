//! What the proof root needs from the proof file: the list of the proofs and their options, and
//! the C function of each proof.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_automatic_manifest = @import("sapo_automatic_manifest.zig");

/// The name of the struct in a source file that holds proofs of the file's private functions
/// (decision 18). The manifest names it, so that the replay of such a proof calls
/// `proofs.proof_<name>`.
pub const namespace_name = "proofs";

/// The prefix of the C name of each exported pointer to a stubbed function:
/// `sapo_stub_original_<proof>_<index>`.
pub const stub_original_prefix = "sapo_stub_original_";
/// The prefix of the C name of each exported pointer to a function that stands in for another.
pub const stub_replacement_prefix = "sapo_stub_replacement_";
/// The prefix of the C name of each exported pointer to a function that holds a loop with an
/// invariant: `sapo_invariant_function_<proof>_<index>` (decision 21).
pub const invariant_function_prefix = "sapo_invariant_function_";
/// The prefix of the C name of each exported pointer to the `holds` of a loop invariant.
pub const invariant_holds_prefix = "sapo_invariant_holds_";
/// The prefix of the C name of the exported pointer to the function under the contract that a
/// proof checks: `sapo_contract_function_<proof>` (decision 22).
pub const contract_function_prefix = "sapo_contract_function_";
/// The prefix of the C name of the exported pointer to the places of that contract.
pub const contract_places_prefix = "sapo_contract_places_";

/// The proofs of `File`, one line each: the name, then `unwind=`, `should_fail=`, `reach_checks=`,
/// `solver=`, `memory_mib=`, `object_bits=`, `stubs=`, `invariants=`, `contract=` and
/// `namespace=`. The proof root exports it as `sapo_manifest`, and the driver reads it from the C.
/// `contract=` gives the count of the places of the contract that the proof checks, or null.
pub fn manifest(comptime File: type) []const u8 {
    comptime {
        const Proofs = Namespace(File);
        const namespace = if (Proofs == File) "" else namespace_name;
        var text: []const u8 = "";
        for (proof_names(Proofs)) |name| {
            const options = proof_options(Proofs, name);
            check_stubs(Proofs, name, options.stubs);
            check_limits(name, options);
            const solver = if (options.solver) |chosen| @tagName(chosen) else "null";
            const places_len: ?u32 = if (options.contract) |contract| contract.places_len else null;
            text = text ++ std.fmt.comptimePrint("{s} unwind={?d} should_fail={} reach_checks={} solver={s} memory_mib={?d} object_bits={?d} stubs={d} invariants={s} contract={?d} namespace={s}\n", .{
                name,
                options.unwind,
                options.should_fail,
                options.reach_checks,
                solver,
                options.memory_mib,
                options.object_bits,
                options.stubs.len,
                invariants_text(options.loop_invariants),
                places_len,
                namespace,
            });
        }
        return text ++ sapo_automatic_manifest.manifest(Proofs, namespace);
    }
}

/// Each function of an automatic set that takes no proof, with the reason (decision 31). The
/// proof root exports it as `sapo_skipped`.
pub fn skipped(comptime File: type) []const u8 {
    return sapo_automatic_manifest.skipped(Namespace(File));
}

/// Each instance of a generic function that each automatic set of `File` makes, which the root of
/// `sapo refusals` exports as `sapo_instances` (decision 35).
pub fn instances(comptime File: type) []const u8 {
    return sapo_automatic_manifest.instances(Namespace(File));
}

/// Exports the proof of the instance at `path` of the automatic set `set` of `File`, alone, for
/// a root of `sapo refusals` (decision 35).
pub fn export_instance(comptime File: type, comptime set: []const u8, comptime path: []const u8) void {
    sapo_automatic_manifest.export_instance(Namespace(File), set, path);
}

/// Refuses a limit of a proof's options that CBMC or the driver cannot take.
fn check_limits(comptime name: []const u8, comptime options: sapo.Options) void {
    if (options.memory_mib == 0) @compileError("sapo: proof " ++ name ++ " sets .memory_mib to 0; give it the MiB that CBMC may hold, or null");
    if (options.object_bits) |bits| {
        if (bits == 0 or bits > sapo.object_bits_max) {
            @compileError(std.fmt.comptimePrint("sapo: proof {s} sets .object_bits to {d}; CBMC takes 1 to {d}", .{ name, bits, sapo.object_bits_max }));
        }
    }
    if (options.loop_invariants.len > sapo.loop_invariants_max) {
        @compileError(std.fmt.comptimePrint("sapo: proof {s} has more than {d} loop invariants", .{ name, sapo.loop_invariants_max }));
    }
}

/// The loop invariants of a proof as the manifest writes them: for each one, its loop, its values
/// and the memory it modifies, joined by `/`, and the invariants joined by `;`.
fn invariants_text(comptime invariants: []const sapo.LoopInvariant) []const u8 {
    var text: []const u8 = "";
    for (invariants, 0..) |invariant, index| {
        const separator = if (index == 0) "" else ";";
        text = text ++ std.fmt.comptimePrint("{s}{d}/{s}/{s}", .{ separator, invariant.loop, joined(invariant.values), joined(invariant.modifies) });
    }
    return text;
}

fn joined(comptime names: []const []const u8) []const u8 {
    var text: []const u8 = "";
    for (names, 0..) |name, index| text = text ++ (if (index == 0) "" else ",") ++ name;
    return text;
}

/// Refuses two stubs of one function in one proof, and the stub of a contract that no proof of
/// the file checks: Kani's `stub_verified` refuses it too (decision 15).
fn check_stubs(comptime Proofs: type, comptime name: []const u8, comptime stubs: []const sapo.Stub) void {
    for (stubs, 0..) |stub, index| {
        for (stubs[0..index]) |earlier| {
            if (earlier.original == stub.original) @compileError("sapo: proof " ++ name ++ " stubs one function twice");
        }
        const check = stub.contract orelse continue;
        if (!checks_contract(Proofs, check)) @compileError("sapo: proof " ++ name ++ " stubs a contract that no proof of the file " ++
            "checks; give the proof that calls its check the option .contract");
    }
}

/// Whether a proof of `Proofs` checks the contract whose `check` is `check`: a proof with the
/// option `.contract`, or the automatic set that lists it in `.contracts` (decision 39).
fn checks_contract(comptime Proofs: type, comptime check: *const anyopaque) bool {
    for (proof_names(Proofs)) |other| {
        const contract = proof_options(Proofs, other).contract orelse continue;
        if (contract.check == check) return true;
    }
    for (sapo_automatic_manifest.sets(Proofs)) |set| {
        for (@field(Proofs, set).sapo_automatic_options.contracts) |contract| {
            if (contract.check == check) return true;
        }
    }
    return false;
}

/// Exports each proof of `File` as a C function named `sapo_<proof>`, the entry CBMC starts at.
pub fn export_proofs(comptime File: type) void {
    comptime {
        const Proofs = Namespace(File);
        for (proof_names(Proofs)) |name| {
            const Entry = struct {
                fn run() callconv(.c) void {
                    @field(Proofs, name)();
                }
            };
            @export(&Entry.run, .{ .name = sapo.export_prefix ++ name });
            export_stubs(name, proof_options(Proofs, name).stubs);
            export_invariants(name, proof_options(Proofs, name).loop_invariants);
            if (proof_options(Proofs, name).contract) |contract| export_contract(name, contract);
        }
        sapo_automatic_manifest.export_proofs(Proofs);
    }
}

/// Exports a pointer to each function of each stub, so that the driver finds their C names.
fn export_stubs(comptime name: []const u8, comptime stubs: []const sapo.Stub) void {
    for (stubs, 0..) |stub, index| {
        const suffix = std.fmt.comptimePrint("{s}_{d}", .{ name, index });
        // The struct names `suffix`, so each stub of each proof gets a struct of its own. Two
        // proofs with one stub would share one struct, and the C backend would write the second
        // export as an alias with no `#define`.
        const Pointers = struct {
            const export_suffix = suffix;
            const original: *const anyopaque = stub.original;
            const replacement: *const anyopaque = stub.replacement;
        };
        @export(&Pointers.original, .{ .name = stub_original_prefix ++ Pointers.export_suffix });
        @export(&Pointers.replacement, .{ .name = stub_replacement_prefix ++ Pointers.export_suffix });
    }
}

/// Exports a pointer to the function under the contract that the proof checks, and to its places
/// when it has some, so that the driver finds their C names. An automatic proof with a contract
/// exports them too (decision 39).
pub fn export_contract(comptime name: []const u8, comptime contract: sapo.ContractCheck) void {
    // A struct of its own for each proof, as `export_stubs` makes for each stub.
    const Pointers = struct {
        const export_suffix = name;
        const function: *const anyopaque = contract.function;
        const places: *const anyopaque = contract.places;
    };
    @export(&Pointers.function, .{ .name = contract_function_prefix ++ Pointers.export_suffix });
    if (contract.places_len > 0) @export(&Pointers.places, .{ .name = contract_places_prefix ++ Pointers.export_suffix });
}

/// Exports a pointer to the function and to the `holds` of each loop invariant, so that the driver
/// finds their C names.
fn export_invariants(comptime name: []const u8, comptime invariants: []const sapo.LoopInvariant) void {
    for (invariants, 0..) |invariant, index| {
        const suffix = std.fmt.comptimePrint("{s}_{d}", .{ name, index });
        // A struct of its own for each invariant, as `export_stubs` makes for each stub.
        const Pointers = struct {
            const export_suffix = suffix;
            const function: *const anyopaque = invariant.function;
            const holds: *const anyopaque = invariant.holds;
        };
        @export(&Pointers.function, .{ .name = invariant_function_prefix ++ Pointers.export_suffix });
        @export(&Pointers.holds, .{ .name = invariant_holds_prefix ++ Pointers.export_suffix });
    }
}

/// The container whose `proof_` functions are the proofs of `File`: its `pub const proofs` when
/// it declares one, else the file itself. A struct in the file can call the file's private
/// functions, and a file outside it cannot.
pub fn Namespace(comptime File: type) type {
    if (!@hasDecl(File, namespace_name)) return File;
    const Proofs = @field(File, namespace_name);
    if (@TypeOf(Proofs) != type) @compileError("sapo: pub const " ++ namespace_name ++ " of the proof file must be a struct of proofs");
    if (@typeInfo(Proofs) != .@"struct") @compileError("sapo: pub const " ++ namespace_name ++ " of the proof file must be a struct of proofs");
    for (@typeInfo(File).@"struct".decls) |decl| {
        if (!std.mem.startsWith(u8, decl.name, sapo.proof_prefix)) continue;
        @compileError("sapo: the proof file declares " ++ decl.name ++ " outside pub const " ++ namespace_name ++
            "; keep each proof of the file in the struct");
    }
    for (sapo_automatic_manifest.sets(File)) |set| {
        @compileError("sapo: the proof file declares the automatic set " ++ set ++ " outside pub const " ++
            namespace_name ++ "; keep each proof of the file in the struct");
    }
    return Proofs;
}

fn proof_names(comptime Proofs: type) []const []const u8 {
    comptime {
        var names: []const []const u8 = &.{};
        for (@typeInfo(Proofs).@"struct".decls) |decl| {
            if (!std.mem.startsWith(u8, decl.name, sapo.proof_prefix)) continue;
            if (std.mem.endsWith(u8, decl.name, sapo.options_suffix)) {
                const proof = decl.name[0 .. decl.name.len - sapo.options_suffix.len];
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

fn proof_options(comptime Proofs: type, comptime name: []const u8) sapo.Options {
    const options_name = name ++ sapo.options_suffix;
    if (!@hasDecl(Proofs, options_name)) return .{};
    return @field(Proofs, options_name);
}

test "manifest lists each proof with its options" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .unwind = 9 };
        pub fn proof_b() void {}
        pub const proof_b_options: sapo.Options = .{ .should_fail = true, .reach_checks = false, .solver = .cadical, .memory_mib = 512, .object_bits = 10 };
        pub fn helper() void {}
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=9 should_fail=false reach_checks=true solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\nproof_b unwind=null should_fail=true reach_checks=false solver=cadical memory_mib=512 object_bits=10 stubs=0 invariants= contract=null namespace=\n",
        comptime manifest(Proofs),
    );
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

test "manifest writes the loop, the values and the memory of each loop invariant" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, count_holds, .{ .values = &.{ "index", "n", "total" } }),
            sapo.loop_invariant(count, count_holds, .{ .loop = 2, .values = &.{ "a", "b", "c" }, .modifies = &.{ "out", "rest" } }),
        } };
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=null should_fail=false reach_checks=true solver=null memory_mib=null object_bits=null stubs=0 invariants=0/index,n,total/;2/a,b,c/out,rest contract=null namespace=\n",
        comptime manifest(Proofs),
    );
}

test "manifest lists the proofs of the struct proofs, and names it" {
    const File = struct {
        fn secret() void {}
        pub const proofs = struct {
            pub fn proof_secret() void {
                secret();
            }
            pub const proof_secret_options: sapo.Options = .{ .unwind = 2 };
        };
    };
    try std.testing.expect(Namespace(File) == File.proofs);
    try std.testing.expectEqualStrings(
        "proof_secret unwind=2 should_fail=false reach_checks=true solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=proofs\n",
        comptime manifest(File),
    );
}

fn clear(bytes: []u8, last: *u8) void {
    @memset(bytes, 0);
    last.* = 0;
}

const clear_contract = sapo.Contract(clear, struct {
    pub fn modifies(bytes: []u8, last: *u8) struct { []u8, *u8 } {
        return .{ bytes, last };
    }
});

test "manifest gives the count of the places of the contract that a proof checks" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .contract = clear_contract.checked };
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=null should_fail=false reach_checks=true solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=2 namespace=\n",
        comptime manifest(Proofs),
    );
}
