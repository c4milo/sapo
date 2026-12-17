//! What the proof root needs from the proof file: the list of the proofs and their options, and
//! the C function of each proof.

const std = @import("std");
const sapo = @import("sapo.zig");

/// The name of the struct in a source file that holds proofs of the file's private functions
/// (decision 18). The manifest names it, so that the replay of such a proof calls
/// `proofs.proof_<name>`.
pub const namespace_name = "proofs";

/// The prefix of the C name of each exported pointer to a stubbed function:
/// `sapo_stub_original_<proof>_<index>`.
pub const stub_original_prefix = "sapo_stub_original_";
/// The prefix of the C name of each exported pointer to a function that stands in for another.
pub const stub_replacement_prefix = "sapo_stub_replacement_";

/// The proofs of `File`, one line each: the name, then `unwind=`, `should_fail=`, `solver=`,
/// `memory_mib=`, `stubs=` and `namespace=`. The proof root exports it as `sapo_manifest`, and the driver reads it
/// from the C.
pub fn manifest(comptime File: type) []const u8 {
    comptime {
        const Proofs = Namespace(File);
        const namespace = if (Proofs == File) "" else namespace_name;
        var text: []const u8 = "";
        for (proof_names(Proofs)) |name| {
            const options = proof_options(Proofs, name);
            check_stubs(Proofs, name, options.stubs);
            if (options.memory_mib == 0) @compileError("sapo: proof " ++ name ++ " sets .memory_mib to 0; give it the MiB that CBMC may hold, or null");
            const solver = if (options.solver) |chosen| @tagName(chosen) else "null";
            text = text ++ std.fmt.comptimePrint("{s} unwind={?d} should_fail={} solver={s} memory_mib={?d} stubs={d} namespace={s}\n", .{
                name,
                options.unwind,
                options.should_fail,
                solver,
                options.memory_mib,
                options.stubs.len,
                namespace,
            });
        }
        return text;
    }
}

/// Refuses two stubs of one function in one proof, and the stub of a contract that no proof of
/// the file checks: Kani's `stub_verified` refuses it too (decision 15).
fn check_stubs(comptime Proofs: type, comptime name: []const u8, comptime stubs: []const sapo.Stub) void {
    for (stubs, 0..) |stub, index| {
        for (stubs[0..index]) |earlier| {
            if (earlier.original == stub.original) @compileError("sapo: proof " ++ name ++ " stubs one function twice");
        }
        const check = stub.contract orelse continue;
        var checked = false;
        for (proof_names(Proofs)) |other| checked = checked or proof_options(Proofs, other).contract == check;
        if (!checked) @compileError("sapo: proof " ++ name ++ " stubs a contract that no proof of the file " ++
            "checks; give the proof that calls its check the option .contract");
    }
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
        }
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
        pub const proof_b_options: sapo.Options = .{ .should_fail = true, .solver = .cadical, .memory_mib = 512 };
        pub fn helper() void {}
    };
    try std.testing.expectEqualStrings(
        "proof_a unwind=9 should_fail=false solver=null memory_mib=null stubs=0 namespace=\nproof_b unwind=null should_fail=true solver=cadical memory_mib=512 stubs=0 namespace=\n",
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
        "proof_secret unwind=2 should_fail=false solver=null memory_mib=null stubs=0 namespace=proofs\n",
        comptime manifest(File),
    );
}
