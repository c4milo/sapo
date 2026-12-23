//! Writes the C that CBMC reads: the stubs of each proof, then the rewrite, then the loop
//! contracts and the function contracts. A refusal of a stub, a loop invariant or a contract
//! stops the run before CBMC runs.

const std = @import("std");
const Io = std.Io;
const main = @import("main.zig");
const llvm_ir = @import("llvm_ir.zig");
const manifest = @import("manifest.zig");
const missing_checks = @import("missing_checks.zig");
const rewrite = @import("rewrite.zig");
const rewrite_contract = @import("rewrite_contract.zig");
const stubs = @import("stubs.zig");
const stubs_extern = @import("stubs_extern.zig");
const invariants = @import("invariants.zig");
const lanes = @import("lanes.zig");
const by_path = @import("by_path.zig");
const contract_check = @import("contract_check.zig");
const contract_path = @import("contract_path.zig");
const copies = @import("copies.zig");
const undefined_program = @import("undefined.zig");
const Locator = @import("locate.zig").Locator;

/// Writes the C that CBMC reads, and returns its path, or null when the driver refuses a stub, a
/// loop invariant or a contract.
pub fn write_rewritten(
    context: *const main.Context,
    arguments: main.Arguments,
    locator: *Locator,
    c_text: []const u8,
    found: llvm_ir.Checks,
    proofs: []manifest.Proof,
) !?[]const u8 {
    const arena = context.arena;
    const work = main.work_of(arguments);
    const rewritten_path = try std.fs.path.join(arena, &.{ work, "proofs.sapo.c" });
    var finder: stubs.Finder = .{ .locator = locator, .cwd = try std.process.currentPathAlloc(context.io, arena) };
    const jumped = try resolve_jumps(context, c_text, &finder, found, proofs) orelse return null;
    const contracted = try rewrite_contract.resolve(arena, c_text, proofs);
    const undefined_reads = resolve_undefined_reads(arguments, proofs);
    const bounded = try resolve_copies(arena, c_text, proofs);
    const missing = try missing_checks.place(arena, c_text, found);
    var output = try rewrite.rewrite(arena, locator, c_text, rewritten_path, .{ .stubbed = jumped, .contracted = contracted, .undefined_reads = undefined_reads, .copies = bounded, .missing = missing });
    // An extern original has no body for the jump, so it takes a definition (decision 52).
    output.text = try std.mem.concat(arena, u8, &.{ output.text, try stubs_extern.definitions(arena, c_text, jumped) });
    var refusal: []const u8 = "";
    const search: by_path.Search = .{ .text = output.text, .defined = try by_path.definitions(arena, output.text), .locator = locator, .cwd = finder.cwd };
    for (proofs) |*proof| {
        proof.loop_invariants = try by_path.invariants_of(arena, search, proof.*, &refusal) orelse return refuse(context, refusal);
    }
    output.text = lanes.written(arena, output.text, proofs) catch |failure| switch (failure) {
        error.LoopShape => return refuse(context, "a vector operation in a function with a loop invariant has a shape in the C that Sapo does not read"),
        error.OutOfMemory => return error.OutOfMemory,
    };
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

/// The functions whose body takes a jump: each one that a proof stubs, and the placeholder of each
/// contract that names its function by a path (decisions 15 and 65). Gives each proof the macros of
/// its jumps. Null after a refusal.
fn resolve_jumps(context: *const main.Context, c_text: []const u8, finder: *stubs.Finder, found: llvm_ir.Checks, proofs: []manifest.Proof) !?[]const []const u8 {
    const arena = context.arena;
    const stubbed = stubs.resolve(arena, c_text, finder, proofs) catch |failure| switch (failure) {
        error.StubMissing, error.StubRefused => return refuse_jumps(context, finder.refusal),
        error.OutOfMemory => return error.OutOfMemory,
    };
    var refusal: []const u8 = "";
    const search: by_path.Search = .{ .text = c_text, .defined = try by_path.definitions(arena, c_text), .locator = finder.locator, .cwd = finder.cwd };
    const placeholders = contract_path.resolve(arena, search, &found.types, proofs, &refusal) catch |failure| switch (failure) {
        error.IrMalformed => return refuse_jumps(context, "the LLVM IR of the proofs holds a type that Sapo cannot read"),
        error.OutOfMemory => return error.OutOfMemory,
    } orelse return refuse_jumps(context, refusal);
    return try std.mem.concat(arena, []const u8, &.{ stubbed, placeholders });
}

fn refuse_jumps(context: *const main.Context, refusal: []const u8) !?[]const []const u8 {
    _ = try refuse(context, refusal);
    return null;
}

/// What the driver takes from the LLVM IR of the same proofs: the safety checks that the C leaves out
/// (decision 63), and the names of the functions. Null when the driver cannot read it.
pub fn read_ir(context: *const main.Context, arguments: main.Arguments) !?llvm_ir.Checks {
    const text = Io.Dir.cwd().readFileAlloc(context.io, arguments.ir_path, context.arena, .limited(main.c_len_max)) catch |failure| {
        try context.errors.print("sapo: cannot read {s}: {s}\n", .{ arguments.ir_path, @errorName(failure) });
        return null;
    };
    return llvm_ir.read(context.arena, text) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        error.IrMalformed => {
            try context.errors.print("sapo: {s} is no LLVM IR that Zig 0.16.0 writes, so Sapo cannot read the safety checks that the C leaves out\n", .{arguments.ir_path});
            return null;
        },
    };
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

/// Gives each proof with a `.copy_len_max` its macros. Returns the types of the copies of `c_text`,
/// or null when no proof bounds its copies (decision 65).
fn resolve_copies(arena: std.mem.Allocator, c_text: []const u8, proofs: []manifest.Proof) !?copies.Types {
    var found: ?copies.Types = null;
    for (proofs) |*proof| {
        const len_max = proof.copy_len_max orelse continue;
        if (found == null) found = try copies.Types.read(arena, c_text);
        proof.defines = try std.mem.concat(arena, []const u8, &.{ proof.defines, try copies.defines(arena, len_max, proof.paths) });
    }
    return found;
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
    try testing.expectEqual(null, try write_rewritten(&context, arguments, &locator, c_text, .{ .enums = &.{}, .errors = &.{} }, &proofs));
    try testing.expectEqualStrings("sapo: proof proof_a stubs lines.width, and the C has no function of that path, nor one named width. " ++
        "The C holds only the functions that a proof calls, and no inline function.\n", errors.buffered());
    try testing.expectError(error.FileNotFound, tmp.dir.access(testing.io, "proofs.sapo.c", .{}));
}

test "resolve_copies gives a proof with a .copy_len_max its macros, and leaves the others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c_text = " if (t1.len != 0) memcpy(t1.ptr, t2, t1.len * sizeof(uint8_t));";
    var proofs = [_]manifest.Proof{
        .{ .name = "proof_a", .unwind = 3, .should_fail = false, .defines = &.{"SAPO_STUB_g=h"} },
        .{ .name = "proof_b", .unwind = 3, .should_fail = false, .copy_len_max = 8, .defines = &.{"SAPO_STUB_g=h"} },
        .{ .name = "proof_c", .unwind = null, .should_fail = false, .copy_len_max = 9, .paths = true },
    };
    try testing.expectEqual(null, try resolve_copies(arena, c_text, proofs[0..1]));
    const types = (try resolve_copies(arena, c_text, &proofs)).?;
    try testing.expectEqual(1, types.names.items.len);
    try testing.expectEqual(1, proofs[0].defines.len);
    try testing.expectEqualStrings("SAPO_STUB_g=h SAPO_COPY_LEN_MAX=8", try std.mem.join(arena, " ", proofs[1].defines));
    try testing.expectEqualStrings("SAPO_COPY_LEN_MAX=9 SAPO_COPY_PATHS=1", try std.mem.join(arena, " ", proofs[2].defines));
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

test "write_rewritten writes the checks that only the LLVM IR holds, and read_ir refuses an IR that it cannot read" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const work = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const c_text =
        \\typedef uint8_t enum__p_Day_5; /* p.Day */
        \\static uint8_t p_day__10(uint8_t const a0) {
        \\ enum__p_Day_5 t0;
        \\ /* file:1:9 */
        \\ t0 = a0;
        \\ /* file:2:7 */
        \\ switch (t0) {
        \\ }
        \\ /* file:3:5 */
        \\ return t0;
        \\}
        \\static void p_dropped__11(void) {
        \\}
    ;
    const ir =
        \\define internal fastcc i8 @p.day(i8 %0) !dbg !1 {
        \\  %1 = call fastcc i1 @__zig_is_named_enum_value_p.Day(i8 %0), !dbg !2
        \\  %2 = call fastcc i1 @__zig_is_named_enum_value_p.Day(i8 %0), !dbg !3
        \\  %3 = call fastcc i1 @__zig_is_named_enum_value_p.Day(i8 %0), !dbg !4
        \\}
        \\define internal fastcc i1 @__zig_is_named_enum_value_p.Day(i8 %0) {
        \\  switch i8 %0, label %3 [
        \\    i8 4, label %2
        \\  ]
        \\}
        \\!1 = distinct !DISubprogram(name: "day", linkageName: "p.day", scope: !0, file: !0, line: 20)
        \\!2 = !DILocation(line: 20, column: 9, scope: !1)
        \\!3 = !DILocation(line: 21, column: 7, scope: !1)
        \\!4 = !DILocation(line: 22, column: 5, scope: !1)
    ;
    const ir_path = try std.fs.path.join(arena, &.{ work, "p.ll" });
    var locator: Locator = try .init(arena, testing.io, &.{});
    var errors_buffer: [512]u8 = undefined;
    var out: Io.Writer = .fixed(&.{});
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: main.Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const arguments: main.Arguments = .{ .c_path = "proofs.c", .ir_path = ir_path, .work = work };
    try testing.expectEqual(null, try read_ir(&context, arguments));
    try testing.expectStringEndsWith(errors.buffered(), "p.ll: FileNotFound\n");
    errors.end = 0;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "p.ll", .data = "int main(void);\n" });
    try testing.expectEqual(null, try read_ir(&context, arguments));
    try testing.expectStringEndsWith(errors.buffered(), "p.ll is no LLVM IR that Zig 0.16.0 writes, so Sapo cannot read the safety checks that the C leaves out\n");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "p.ll", .data = ir });
    const path = (try write_rewritten(&context, arguments, &locator, c_text, (try read_ir(&context, arguments)).?, &.{})).?;
    const text = try Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 20));
    const legal = "((t0 >= 4LL && t0 <= 4LL))";
    for ([_][]const u8{
        " t0 = a0; __CPROVER_assert(" ++ legal ++ ", \"invalid_enum_value|0|invalid enum value\"); __CPROVER_assume(" ++ legal ++ ");\n",
        " __CPROVER_assert(" ++ legal ++ ", \"corrupt_switch|0|switch on corrupt value\"); __CPROVER_assume(" ++ legal ++ "); switch (t0) {\n",
        " /* file:3:5 */\n __CPROVER_assert(0, \"invalid_enum_value|0|Sapo cannot check that a value here is one that the enum names\"); __CPROVER_assume(0);\n return t0;\n",
        "static void p_dropped__11(void) {\n __CPROVER_assert(0, \"missing_checks|0|Sapo cannot read the safety checks of this function\"); __CPROVER_assume(0);\n}\n",
    }) |expected| try testing.expect(std.mem.indexOf(u8, text, expected) != null);
}
