//! Writes the C that CBMC reads: the stubs of each proof, then the rewrite, then the loop
//! contracts and the function contracts. A refusal of a stub, a loop invariant or a contract
//! stops the run before CBMC runs.

const std = @import("std");
const Io = std.Io;
const main = @import("main.zig");
const manifest = @import("manifest.zig");
const rewrite = @import("rewrite.zig");
const rewrite_contract = @import("rewrite_contract.zig");
const stubs = @import("stubs.zig");
const stubs_extern = @import("stubs_extern.zig");
const invariants = @import("invariants.zig");
const contract_check = @import("contract_check.zig");
const undefined_program = @import("undefined.zig");
const Locator = @import("locate.zig").Locator;

/// Writes the C that CBMC reads, and returns its path, or null when the driver refuses a stub, a
/// loop invariant or a contract.
pub fn write_rewritten(
    context: *const main.Context,
    arguments: main.Arguments,
    locator: *Locator,
    c_text: []const u8,
    proofs: []manifest.Proof,
) !?[]const u8 {
    const arena = context.arena;
    const work = main.work_of(arguments);
    const rewritten_path = try std.fs.path.join(arena, &.{ work, "proofs.sapo.c" });
    var finder: stubs.Finder = .{ .locator = locator, .cwd = try std.process.currentPathAlloc(context.io, arena) };
    const stubbed = stubs.resolve(arena, c_text, &finder, proofs) catch |failure| switch (failure) {
        error.StubMissing, error.StubRefused => return refuse(context, finder.refusal),
        error.OutOfMemory => return error.OutOfMemory,
    };
    const contracted = try rewrite_contract.resolve(arena, c_text, proofs);
    const undefined_reads = resolve_undefined_reads(arguments, proofs);
    var output = try rewrite.rewrite(arena, locator, c_text, rewritten_path, .{ .stubbed = stubbed, .contracted = contracted, .undefined_reads = undefined_reads });
    // An extern original has no body for the jump, so it takes a definition (decision 52).
    output.text = try std.mem.concat(arena, u8, &.{ output.text, try stubs_extern.definitions(arena, c_text, stubbed) });
    var refusal: []const u8 = "";
    invariants.resolve(arena, output.text, locator, proofs, &refusal) catch |failure| switch (failure) {
        error.InvariantRefused => return refuse(context, refusal),
        error.OutOfMemory => return error.OutOfMemory,
    };
    contract_check.resolve(arena, output.text, proofs, &refusal) catch |failure| switch (failure) {
        error.ContractRefused => return refuse(context, refusal),
        error.OutOfMemory => return error.OutOfMemory,
    };
    for (proofs) |*proof| {
        if (proof.undefined_reads == true) proof.defines = try std.mem.concat(arena, []const u8, &.{ proof.defines, &.{undefined_program.define} });
    }
    try Io.Dir.cwd().createDirPath(context.io, work);
    try Io.Dir.cwd().writeFile(context.io, .{ .sub_path = rewritten_path, .data = output.text });
    return rewritten_path;
}

/// Gives each proof's `.undefined_reads` its value: its own, else the arguments' for a proof
/// with no loop invariants and no contract, which CBMC's contracts check with no marks (decision
/// 58). Returns whether a proof checks reads of undefined memory.
fn resolve_undefined_reads(arguments: main.Arguments, proofs: []manifest.Proof) bool {
    var any = false;
    for (proofs) |*proof| {
        const contracted = proof.loop_invariants.len > 0 or proof.contract_places != null;
        const checked = proof.undefined_reads orelse (arguments.undefined_reads and !contracted);
        proof.undefined_reads = checked;
        any = any or checked;
    }
    return any;
}

/// Prints `refusal`, and gives no path of the C that CBMC reads.
fn refuse(context: *const main.Context, refusal: []const u8) !?[]const u8 {
    try context.errors.print("sapo: {s}\n", .{refusal});
    return null;
}

// Tests.

const testing = std.testing;

test "write_rewritten prints the refusal of a stub of a private function, and writes no C" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const c_text =
        \\#define p_Pointers_replacement__2 sapo_stub_replacement_proof_a_0
        \\void const *const p_Pointers_replacement__2 = ((void const *)&p_fake__11);
        \\static uint8_t lines_count__10(uint8_t const a0) {
        \\}
        \\static uint8_t p_fake__11(uint8_t const a0) {
        \\}
    ;
    const paths = [_]manifest.StubPath{.{ .index = 0, .path = "lines.width" }};
    var proofs = [_]manifest.Proof{.{ .name = "proof_a", .unwind = null, .should_fail = false, .stubs = 1, .stub_paths = &paths }};
    var locator: Locator = try .init(arena, testing.io, &.{});
    var errors_buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&.{});
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: main.Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const arguments: main.Arguments = .{ .c_path = "proofs.c", .work = work };
    try testing.expectEqual(null, try write_rewritten(&context, arguments, &locator, c_text, &proofs));
    try testing.expectEqualStrings("sapo: proof proof_a stubs lines.width, and the C has no function of that path, nor one named width. " ++
        "The C holds only the functions that a proof calls, and no inline function.\n", errors.buffered());
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "proofs.sapo.c", .{}));
}

test "resolve_undefined_reads takes the arguments' choice, less for a proof with a contract" {
    const base: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    var refuses = base;
    refuses.undefined_reads = false;
    var contracted = base;
    contracted.contract_places = 0;
    var proofs = [_]manifest.Proof{ base, refuses, contracted };
    try testing.expect(resolve_undefined_reads(.{ .c_path = "proofs.c", .work = "work", .undefined_reads = true }, &proofs));
    try testing.expectEqual(true, proofs[0].undefined_reads);
    try testing.expectEqual(false, proofs[1].undefined_reads);
    try testing.expectEqual(false, proofs[2].undefined_reads);
    proofs[0] = base;
    try testing.expect(!resolve_undefined_reads(.{ .c_path = "proofs.c", .work = "work" }, &proofs));
    try testing.expectEqual(false, proofs[0].undefined_reads);
}
