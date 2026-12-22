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
/// The prefix of the C name of each exported pointer to the `.decreases` of a loop invariant
/// (decision 47).
pub const invariant_decreases_prefix = "sapo_invariant_decreases_";
/// The prefix of the C name of the exported pointer to the function under the contract that a
/// proof checks: `sapo_contract_function_<proof>` (decision 22).
pub const contract_function_prefix = "sapo_contract_function_";
/// The prefix of the C name of the exported pointer to the places of that contract.
pub const contract_places_prefix = "sapo_contract_places_";
/// The prefix of the C name of the exported pointer to the stand-in of the inner calls of the
/// function under that contract (decision 56).
pub const contract_inner_prefix = "sapo_contract_inner_";

/// Zig's quota of comptime branches for each declaration of the proof file, and for each stub of
/// its proofs, in the code that reads its proofs. The line of a proof in the manifest took 1500 to
/// 2000 branches, most of them to format it, and a stub took fewer than 400. Zig's default quota
/// of 1000 stopped a file of 56 proofs.
pub const branches_per_declaration = 8000;

/// Zig's quota of comptime branches for each pair of a stub and another stub of its proof, or of a
/// stub and a contract that a proof of the file checks. `check_stubs` compares each stub of a
/// proof with the stubs before it, and a stub of a contract with each such contract. A file of 2
/// proofs that each stub 500 functions took at most 1 branch for each pair.
pub const branches_per_stub_pair = 4;

/// The proofs of `File`, one line each: the name, then `unwind=`, `should_fail=`, `reach_checks=`,
/// `paths=`, `solver=`, `memory_mib=`, `object_bits=`, `stubs=`, `stub_paths=`, `invariants=`,
/// `contract=` and `namespace=`. The proof root exports it as `sapo_manifest`, and the driver reads
/// it from the C. `stub_paths=` gives `<index>:<path>` for each stub of a private function, joined by
/// commas (decision 49). `contract=` gives the count of the places of the contract that the proof
/// checks, or null.
pub fn manifest(comptime File: type) []const u8 {
    comptime {
        @setEvalBranchQuota(capped(declaration_branches(File)));
        const Proofs = Namespace(File);
        const checked = checked_contracts(Proofs);
        @setEvalBranchQuota(capped(declaration_branches(File) + stub_branches(Proofs, checked.len)));
        const namespace = if (Proofs == File) "" else namespace_name;
        var text: []const u8 = "";
        for (proof_names(Proofs)) |name| {
            const options = proof_options(Proofs, name);
            check_stubs(checked, name, options.stubs);
            check_limits(name, options);
            const solver = if (options.solver) |chosen| @tagName(chosen) else "null";
            const places_len: ?u32 = if (options.contract) |contract| contract.places_len else null;
            text = text ++ std.fmt.comptimePrint("{s} unwind={?d} should_fail={} reach_checks={} paths={} undefined_reads={?} solver={s} memory_mib={?d} object_bits={?d} stubs={d} stub_paths={s} invariants={s} contract={?d} namespace={s}\n", .{
                name,
                options.unwind,
                options.should_fail,
                options.reach_checks,
                options.paths,
                options.undefined_reads,
                solver,
                options.memory_mib,
                options.object_bits,
                options.stubs.len,
                stub_paths_text(options.stubs),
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
    @setEvalBranchQuota(capped(declaration_branches(File)));
    return sapo_automatic_manifest.skipped(Namespace(File));
}

/// Each instance of a generic function that each automatic set of `File` makes, which the root of
/// `sapo refusals` exports as `sapo_instances` (decision 35).
pub fn instances(comptime File: type) []const u8 {
    @setEvalBranchQuota(capped(declaration_branches(File)));
    return sapo_automatic_manifest.instances(Namespace(File));
}

/// Exports the proof of the instance at `path` of the automatic set `set` of `File`, alone, for
/// a root of `sapo refusals` (decision 35).
pub fn export_instance(comptime File: type, comptime set: []const u8, comptime path: []const u8) void {
    @setEvalBranchQuota(capped(declaration_branches(File)));
    sapo_automatic_manifest.export_instance(Namespace(File), set, path);
}

/// The largest quota of comptime branches that Zig takes, or `branches` when it is smaller.
fn capped(comptime branches: comptime_int) u32 {
    return @min(std.math.maxInt(u32), branches);
}

/// The comptime branches of the code that reads the declarations of `File` and of its `pub const
/// proofs`. The count reads no loop, so it takes no branch of the default quota.
fn declaration_branches(comptime File: type) comptime_int {
    return branches_per_declaration * (declarations_count(File) + 1);
}

/// The comptime branches of the stubs of the proofs of `Proofs`, when the file checks
/// `contracts_count` contracts. The count reads each proof, so the code raises the quota for the
/// declarations first.
fn stub_branches(comptime Proofs: type, comptime contracts_count: usize) comptime_int {
    var stubs = 0;
    var pairs = 0;
    for (proof_names(Proofs)) |name| {
        const proof_stubs = proof_options(Proofs, name).stubs.len;
        stubs += proof_stubs;
        pairs += proof_stubs * (proof_stubs + contracts_count);
    }
    return branches_per_declaration * stubs + branches_per_stub_pair * pairs;
}

/// The public declarations of `File`, and those of its `pub const proofs` when it is a struct.
fn declarations_count(comptime File: type) usize {
    const own = @typeInfo(File).@"struct".decls.len;
    if (!@hasDecl(File, namespace_name)) return own;
    const Proofs = @field(File, namespace_name);
    if (@TypeOf(Proofs) != type) return own;
    if (@typeInfo(Proofs) != .@"struct") return own;
    return own + @typeInfo(Proofs).@"struct".decls.len;
}

/// Refuses a limit of a proof's options that CBMC or the driver cannot take.
fn check_limits(comptime name: []const u8, comptime options: sapo.Options) void {
    if (options.memory_mib == 0) @compileError("sapo: proof " ++ name ++ " sets .memory_mib to 0; give it the MiB that CBMC may hold, or null");
    if (options.object_bits) |bits| {
        if (bits == 0 or bits > sapo.object_bits_max) {
            @compileError(std.fmt.comptimePrint("sapo: proof {s} sets .object_bits to {d}; CBMC takes 1 to {d}", .{ name, bits, sapo.object_bits_max }));
        }
    }
    if (options.undefined_reads == true and (options.loop_invariants.len > 0 or options.contract != null)) @compileError("sapo: proof " ++ name ++ " sets .undefined_reads and has loop invariants or a contract; CBMC's contracts keep no marks of undefined bytes");
    if (options.loop_invariants.len > sapo.loop_invariants_max) {
        @compileError(std.fmt.comptimePrint("sapo: proof {s} has more than {d} loop invariants", .{ name, sapo.loop_invariants_max }));
    }
}

/// The loop invariants of a proof as the manifest writes them: for each one, its loop, its values,
/// the memory it modifies, its decreases and the legal values of its values, joined by `/`, and the
/// invariants by `;`. The decreases is empty for none, 0 for an integer, and else a tuple's fields.
fn invariants_text(comptime invariants: []const sapo.LoopInvariant) []const u8 {
    var text: []const u8 = "";
    for (invariants, 0..) |invariant, index| {
        const separator = if (index == 0) "" else ";";
        const decreases = if (invariant.decreases == null) "" else std.fmt.comptimePrint("{d}", .{invariant.decreases_fields});
        text = text ++ std.fmt.comptimePrint("{s}{d}/{s}/{s}/{s}/{s}", .{ separator, invariant.loop, joined(invariant.values), joined(invariant.modifies), decreases, joined(invariant.legal) });
    }
    return text;
}

/// `<index>:<path>` for each stub of a private function, joined by commas (decision 49).
fn stub_paths_text(comptime stubs: []const sapo.Stub) []const u8 {
    var text: []const u8 = "";
    for (stubs, 0..) |stub, index| {
        if (stub.original != null) continue;
        const separator = if (text.len == 0) "" else ",";
        text = text ++ std.fmt.comptimePrint("{s}{d}:{s}", .{ separator, index, stub.path });
    }
    return text;
}

fn joined(comptime names: []const []const u8) []const u8 {
    var text: []const u8 = "";
    for (names, 0..) |name, index| text = text ++ (if (index == 0) "" else ",") ++ name;
    return text;
}

/// Refuses two stubs of one function in one proof, and the stub of a contract that no proof of
/// the file checks, of those in `checked`: Kani's `stub_verified` refuses it too (decision 15).
fn check_stubs(comptime checked: []const *const anyopaque, comptime name: []const u8, comptime stubs: []const sapo.Stub) void {
    for (stubs, 0..) |stub, index| {
        for (stubs[0..index]) |earlier| {
            if (same_function(earlier, stub)) @compileError("sapo: proof " ++ name ++ " stubs one function twice");
        }
        const check = stub.contract orelse continue;
        if (!contains(checked, check)) @compileError("sapo: proof " ++ name ++ " stubs a contract that no proof of the file " ++
            "checks; give the proof that calls its check the option .contract");
    }
}

/// Whether two stubs name one function: one original, or one path of a private function. The
/// driver refuses a private stub and a stub of the same function by its name, since only the C
/// shows that they are one (decision 49).
fn same_function(comptime one: sapo.Stub, comptime other: sapo.Stub) bool {
    if (one.original != null and other.original != null) return one.original == other.original;
    if (one.original == null and other.original == null) return std.mem.eql(u8, one.path, other.path);
    return false;
}

/// Whether `checked` holds the `check` of a contract.
fn contains(comptime checked: []const *const anyopaque, comptime check: *const anyopaque) bool {
    for (checked) |each| {
        if (each == check) return true;
    }
    return false;
}

/// The `check` of each contract that a proof of `Proofs` checks: a proof with the option
/// `.contract`, or the automatic set that lists it in `.contracts` (decision 39). `manifest`
/// reads the list once, and each stub of a contract compares its check with each one.
fn checked_contracts(comptime Proofs: type) []const *const anyopaque {
    comptime {
        var checks: []const *const anyopaque = &.{};
        for (proof_names(Proofs)) |name| {
            const contract = proof_options(Proofs, name).contract orelse continue;
            checks = checks ++ .{contract.check};
        }
        for (sapo_automatic_manifest.sets(Proofs)) |set| {
            for (@field(Proofs, set).sapo_automatic_options.contracts) |contract| checks = checks ++ .{contract.check};
        }
        return checks;
    }
}

/// Exports each proof of `File` as a C function named `sapo_<proof>`, the entry CBMC starts at.
pub fn export_proofs(comptime File: type) void {
    comptime {
        @setEvalBranchQuota(capped(declaration_branches(File)));
        const Proofs = Namespace(File);
        @setEvalBranchQuota(capped(declaration_branches(File) + stub_branches(Proofs, 0)));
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
            const original: ?*const anyopaque = stub.original;
            const replacement: *const anyopaque = stub.replacement;
        };
        // A stub of a private function names no original: the driver finds it by its path.
        if (stub.original != null) @export(&Pointers.original, .{ .name = stub_original_prefix ++ Pointers.export_suffix });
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
        const inner: *const anyopaque = contract.inner;
    };
    @export(&Pointers.function, .{ .name = contract_function_prefix ++ Pointers.export_suffix });
    @export(&Pointers.inner, .{ .name = contract_inner_prefix ++ Pointers.export_suffix });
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
        if (invariant.decreases) |decreases| export_decreases(suffix, decreases);
    }
}

/// Exports a pointer to the `.decreases` of a loop invariant. The struct holds the suffix, so that
/// two proofs with one `.decreases` get a struct each: Zig makes one struct of the two otherwise,
/// and exports its pointer under both names as one symbol.
fn export_decreases(comptime suffix: []const u8, comptime decreases: *const anyopaque) void {
    const Pointer = struct {
        const export_suffix = suffix;
        const function: *const anyopaque = decreases;
    };
    @export(&Pointer.function, .{ .name = invariant_decreases_prefix ++ Pointer.export_suffix });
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

test "the quota counts each declaration of the file and of its struct proofs" {
    const File = struct {
        pub const other = 1;
        pub const proofs = struct {
            pub fn proof_a() void {}
            pub const proof_a_options: sapo.Options = .{};
            pub fn helper() void {}
        };
    };
    // 2 declarations of the file, 3 of the struct, and 1 more.
    try std.testing.expectEqual(@as(u64, branches_per_declaration * 6), declaration_branches(File));
}

fn first() void {}
fn second() void {}
fn stand_in() void {}

test "the quota counts each stub, and each pair of a stub with a stub of its proof or a contract" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{ sapo.stub(first, stand_in), sapo.stub(second, stand_in) } };
        pub fn proof_b() void {}
        pub const proof_b_options: sapo.Options = .{ .stubs = &.{sapo.stub(first, stand_in)} };
    };
    // 3 stubs. With 3 contracts, proof_a has 2 * (2 + 3) pairs, and proof_b 1 * (1 + 3).
    try std.testing.expectEqual(@as(u64, branches_per_declaration * 3 + branches_per_stub_pair * 14), stub_branches(Proofs, 3));
}

test "manifest gives the index and the path of each stub of a private function" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{
            sapo.stub(first, stand_in),
            sapo.stub_private("lines.count", stand_in),
            sapo.stub_private("lines.Scanner.step", stand_in),
        } };
    };
    const line = comptime manifest(Proofs);
    try std.testing.expect(std.mem.indexOf(u8, line, " stubs=3 stub_paths=1:lines.count,2:lines.Scanner.step ") != null);
}

test "manifest lists each proof with its options" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .unwind = 9 };
        pub fn proof_b() void {}
        pub const proof_b_options: sapo.Options = .{ .should_fail = true, .reach_checks = false, .paths = true, .solver = .cadical, .memory_mib = 512, .object_bits = 10 };
        pub fn helper() void {}
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=9 should_fail=false reach_checks=true paths=false undefined_reads=null solver=null memory_mib=null object_bits=null stubs=0 stub_paths= invariants= contract=null namespace=\nproof_b unwind=null should_fail=true reach_checks=false paths=true undefined_reads=null solver=cadical memory_mib=512 object_bits=10 stubs=0 stub_paths= invariants= contract=null namespace=\n",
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

fn count_falls(index: u32, n: u32, total: u32) u32 {
    _ = total;
    return n - index;
}

fn count_falls_pair(index: u32, n: u32, total: u32) struct { u32, u32 } {
    return .{ n - index, total };
}

test "manifest writes the loop, the values, the memory and the decreases of each loop invariant" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{
            sapo.loop_invariant(count, count_holds, .{ .values = &.{ "index", "n", "total" } }),
            sapo.loop_invariant(count, count_holds, .{ .loop = 2, .values = &.{ "a", "b", "c" }, .modifies = &.{ "out", "rest" } }),
            sapo.loop_invariant(count, count_holds, .{ .loop = 1, .values = &.{ "a", "b", "c" }, .decreases = count_falls }),
            sapo.loop_invariant(count, count_holds, .{ .loop = 3, .values = &.{ "a", "b", "c" }, .decreases = count_falls_pair }),
        } };
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=null should_fail=false reach_checks=true paths=false undefined_reads=null solver=null memory_mib=null object_bits=null stubs=0 stub_paths= invariants=0/index,n,total///,,;2/a,b,c/out,rest//,,;1/a,b,c//0/,,;3/a,b,c//2/,, contract=null namespace=\n",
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
        "proof_secret unwind=2 should_fail=false reach_checks=true paths=false undefined_reads=null solver=null memory_mib=null object_bits=null stubs=0 stub_paths= invariants= contract=null namespace=proofs\n",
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
        "proof_a unwind=null should_fail=false reach_checks=true paths=false undefined_reads=null solver=null memory_mib=null object_bits=null stubs=0 stub_paths= invariants= contract=2 namespace=\n",
        comptime manifest(Proofs),
    );
}

test "the checked contracts are the contract of each proof that checks one" {
    const Proofs = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .contract = clear_contract.checked };
        pub fn proof_b() void {}
    };
    const expected = [_]*const anyopaque{clear_contract.checked.check};
    try std.testing.expectEqualSlices(*const anyopaque, &expected, comptime checked_contracts(Proofs));
}
