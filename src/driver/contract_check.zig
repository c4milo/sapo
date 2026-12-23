//! The C contract of a proof that checks a `sapo.Contract` (decision 22). The proof root exports a
//! pointer to the function under the contract, `sapo_contract_function_<proof>`, and one to its
//! places, `sapo_contract_places_<proof>`. The driver writes a C contract with the parameters of
//! the function, whose assigns clause names each place:
//!
//! ```c
//! static void sapo_contract_proof_a(struct slice_u8_1 const a0, uint32_t *const a1)
//!  __CPROVER_assigns(__CPROVER_object_upto(p__7.array[0].ptr, p__7.array[0].bytes));
//! ```
//!
//! `goto-instrument --dfcc --enforce-contract <function>/sapo_contract_proof_a` then checks each
//! write of the function, and of each function it calls, against the places. A contract with no
//! places has no assigns clause, so the function may write only its own locals.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");
const manifest = @import("manifest.zig");
const stubs = @import("stubs.zig");
const rewrite_contract = @import("rewrite_contract.zig");

pub const function_prefix = "sapo_contract_function_";
pub const places_prefix = "sapo_contract_places_";
/// The prefix of the C name of the contract that the driver writes: `sapo_contract_<proof>`.
pub const contract_prefix = "sapo_contract_";
/// The clause of a contract with no places. A C contract needs one clause, and with no assigns
/// clause DFCC lets the function write only its own locals.
pub const no_places_clause = "__CPROVER_requires(1)";

/// The C contract that the proof checks its function against.
pub const FunctionContract = struct {
    /// The C name of the function under the contract.
    function: []const u8,
    /// The C name of the contract: `sapo_contract_<proof>`.
    contract: []const u8,
    /// The C declaration of the contract. The run adds it at the end of the preprocessed C, after
    /// the global that holds the places.
    declaration: []const u8,
    /// The count of the places.
    places_len: u32,
};

pub const Error = error{ContractRefused} || Allocator.Error;

/// Gives each proof that checks a contract its C contract, and the macro that sends each inner call
/// of its function to the contract's stand-in (decision 56). Names in `refusal` the first proof
/// whose contract the C does not hold.
pub fn resolve(arena: Allocator, text: []const u8, proofs: []manifest.Proof, refusal: *[]const u8) Error!void {
    for (proofs) |*proof| {
        const places_len = proof.contract_places orelse continue;
        const function = try function_of(arena, text, proof.*) orelse
            return refuse(arena, refusal, "proof {s}: the C holds no pointer to the function under its contract", .{proof.name});
        const contract = try of_proof(arena, text, proof.name, function, places_len, refusal);
        const inner_export = try std.mem.concat(arena, u8, &.{ rewrite_contract.inner_prefix, proof.name });
        const inner = stubs.pointee(text, inner_export) orelse
            return refuse(arena, refusal, "proof {s}: the C holds no pointer to the stand-in of the inner calls of its contract", .{proof.name});
        const define = try rewrite_contract.define(arena, contract.function, inner);
        proof.defines = try std.mem.concat(arena, []const u8, &.{ proof.defines, &.{define} });
        proof.function_contract = contract;
    }
}

/// The C name of the function under the contract of `proof`: the one that a path named, or the one
/// that the proof root points at.
pub fn function_of(arena: Allocator, text: []const u8, proof: manifest.Proof) Allocator.Error!?[]const u8 {
    if (proof.contract_function.len > 0) return proof.contract_function;
    return stubs.pointee(text, try std.mem.concat(arena, u8, &.{ function_prefix, proof.name }));
}

/// The C contract of the proof `name` for its `function`, with `places_len` places.
pub fn of_proof(arena: Allocator, text: []const u8, name: []const u8, function: []const u8, places_len: u32, refusal: *[]const u8) Error!FunctionContract {
    const definition = try c_text.find(arena, text, function) orelse
        return refuse(arena, refusal, "proof {s}: the C holds no definition of {s}", .{ name, function });
    const contract = try std.mem.concat(arena, u8, &.{ contract_prefix, name });
    var clause: []const u8 = no_places_clause;
    if (places_len > 0) {
        const places_export = try std.mem.concat(arena, u8, &.{ places_prefix, name });
        const places = stubs.pointee(text, places_export) orelse
            return refuse(arena, refusal, "proof {s}: the C holds no pointer to the places of its contract", .{name});
        clause = try assigns(arena, places, places_len);
    }
    return .{
        .function = function,
        .contract = contract,
        .declaration = try declaration_of(arena, definition.definition, function, contract, clause),
        .places_len = places_len,
    };
}

fn refuse(arena: Allocator, refusal: *[]const u8, comptime format: []const u8, arguments: anytype) Error {
    refusal.* = try std.fmt.allocPrint(arena, format, arguments);
    return error.ContractRefused;
}

/// The assigns clause of `len` places of the global `places`: the C backend wraps an array in a
/// struct, so the places are `places.array[i]`.
fn assigns(arena: Allocator, places: []const u8, len: u32) Allocator.Error![]const u8 {
    var clause: std.ArrayList(u8) = .empty;
    try clause.appendSlice(arena, "__CPROVER_assigns(");
    for (0..len) |index| {
        if (index > 0) try clause.appendSlice(arena, ", ");
        try clause.print(arena, "__CPROVER_object_upto({s}.array[{d}].ptr, {s}.array[{d}].bytes)", .{ places, index, places, index });
    }
    try clause.append(arena, ')');
    return clause.items;
}

/// The declaration of the contract: the definition line of the function with the contract's name,
/// and `clause` in place of the body.
fn declaration_of(arena: Allocator, definition: []const u8, function: []const u8, contract: []const u8, clause: []const u8) Allocator.Error![]const u8 {
    const call = try std.mem.concat(arena, u8, &.{ function, "(" });
    const at = std.mem.indexOf(u8, definition, call).?;
    const head = std.mem.trimEnd(u8, definition, " {");
    return std.fmt.allocPrint(arena, "{s}{s}{s} {s};\n", .{ head[0..at], contract, head[at + function.len ..], clause });
}

// Tests.

const testing = std.testing;

/// The C of a proof that checks the contract of `fill`, with two places.
const fill_c =
    \\#define root_Pointers_function__1 sapo_contract_function_proof_a
    \\void const *const root_Pointers_function__1 = ((void const *)&p_fill__213);
    \\#define root_Pointers_inner__3 sapo_contract_inner_proof_a
    \\void const *const root_Pointers_inner__3 = ((void const *)&p_call__216);
    \\#define root_Pointers_places__2 sapo_contract_places_proof_a
    \\void const *const root_Pointers_places__2 = ((void const *)((struct arr_2_Place_202 *)&p_places__287));
    \\static void p_fill__213(struct slice_u8_186 const a0, uint32_t *const a1) {
    \\ (*a1) = UINT32_C(1);
    \\ return;
    \\}
;

test "of_proof names each place of the contract in its assigns clause" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var refusal: []const u8 = "";
    const contract = try of_proof(arena_state.allocator(), fill_c, "proof_a", "p_fill__213", 2, &refusal);
    try testing.expectEqualStrings("p_fill__213", contract.function);
    try testing.expectEqualStrings("sapo_contract_proof_a", contract.contract);
    try testing.expectEqualStrings("static void sapo_contract_proof_a(struct slice_u8_186 const a0, uint32_t *const a1) " ++
        "__CPROVER_assigns(__CPROVER_object_upto(p_places__287.array[0].ptr, p_places__287.array[0].bytes), " ++
        "__CPROVER_object_upto(p_places__287.array[1].ptr, p_places__287.array[1].bytes));\n", contract.declaration);
}

test "of_proof gives a contract with no places no assigns clause" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var refusal: []const u8 = "";
    const contract = try of_proof(arena_state.allocator(), fill_c, "proof_a", "p_fill__213", 0, &refusal);
    try testing.expectEqualStrings("static void sapo_contract_proof_a(struct slice_u8_186 const a0, uint32_t *const a1) __CPROVER_requires(1);\n", contract.declaration);
}

test "of_proof refuses a contract whose function or places the C does not hold" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var refusal: []const u8 = "";
    var proofs = [_]manifest.Proof{.{ .name = "proof_b", .unwind = null, .should_fail = false, .contract_places = 0 }};
    try testing.expectError(error.ContractRefused, resolve(arena, fill_c, &proofs, &refusal));
    try testing.expectEqualStrings("proof proof_b: the C holds no pointer to the function under its contract", refusal);
    const without_places =
        \\#define root_Pointers_function__1 sapo_contract_function_proof_a
        \\void const *const root_Pointers_function__1 = ((void const *)&p_fill__213);
        \\static void p_fill__213(struct slice_u8_186 const a0, uint32_t *const a1) {
        \\}
    ;
    try testing.expectError(error.ContractRefused, of_proof(arena, without_places, "proof_a", "p_fill__213", 1, &refusal));
    try testing.expectEqualStrings("proof proof_a: the C holds no pointer to the places of its contract", refusal);
}

test "function_of gives the function of a path before the one that the proof root points at" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    try testing.expectEqualStrings("p_fill__213", (try function_of(arena, fill_c, proof)).?);
    proof.contract_function = "lines_read__7";
    try testing.expectEqualStrings("lines_read__7", (try function_of(arena, fill_c, proof)).?);
}

test "resolve gives a C contract only to each proof that checks one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var refusal: []const u8 = "";
    var proofs = [_]manifest.Proof{
        .{ .name = "proof_a", .unwind = null, .should_fail = false, .contract_places = 2 },
        .{ .name = "proof_b", .unwind = null, .should_fail = false },
    };
    try resolve(arena_state.allocator(), fill_c, &proofs, &refusal);
    try testing.expectEqual(2, proofs[0].function_contract.?.places_len);
    try testing.expectEqual(1, proofs[0].defines.len);
    try testing.expectEqualStrings("SAPO_CONTRACT_p_fill__213=p_call__216", proofs[0].defines[0]);
    try testing.expectEqual(null, proofs[1].function_contract);
    try testing.expectEqual(0, proofs[1].defines.len);
}

test "resolve refuses a contract whose stand-in of inner calls the C does not hold" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var refusal: []const u8 = "";
    var proofs = [_]manifest.Proof{.{ .name = "proof_a", .unwind = null, .should_fail = false, .contract_places = 2 }};
    const arena = arena_state.allocator();
    const inner_at = std.mem.indexOf(u8, fill_c, "#define root_Pointers_inner__3").?;
    const places_at = std.mem.indexOf(u8, fill_c, "#define root_Pointers_places__2").?;
    const without_inner = try std.mem.concat(arena, u8, &.{ fill_c[0..inner_at], fill_c[places_at..] });
    try testing.expectError(error.ContractRefused, resolve(arena, without_inner, &proofs, &refusal));
    try testing.expectEqualStrings("proof proof_a: the C holds no pointer to the stand-in of the inner calls of its contract", refusal);
}
