//! The decreases clause of a loop contract, made from the `.decreases` of a loop invariant
//! (decision 47). The function `.decreases` takes the values of `holds` and gives the value that
//! falls on each pass. CBMC checks that the value after a pass is less than the value before it.
//! A tuple gives one expression for each field, and CBMC orders them field by field.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The prefix of the exported pointer to the `.decreases` of an invariant.
pub const prefix = "sapo_invariant_decreases_";

/// The decreases of one loop contract.
pub const Decreases = struct {
    /// The C function that gives the value. The driver inlines its calls, as it inlines those of
    /// `holds`.
    function: []const u8,
    /// The C expressions of the clause, joined by commas.
    expression: []const u8,
};

/// The C expressions of the clause: `<function>(<arguments>)` for an unsigned integer, and for a
/// tuple of `fields` fields, `<function>(<arguments>).f0` and each other field. The C backend
/// names the fields of a tuple `f0`, `f1` and so on.
pub fn expression(arena: Allocator, function: []const u8, arguments: []const u8, fields: u32) Allocator.Error![]const u8 {
    const call = try std.fmt.allocPrint(arena, "{s}({s})", .{ function, arguments });
    if (fields == 0) return call;
    var text: std.ArrayList(u8) = .empty;
    for (0..fields) |field| {
        if (field > 0) try text.appendSlice(arena, ", ");
        try text.print(arena, "{s}.f{d}", .{ call, field });
    }
    return text.items;
}

test "expression calls the function once for an integer, and once for each field of a tuple" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try std.testing.expectEqualStrings("p_falls__3(t1, a0)", try expression(arena, "p_falls__3", "t1, a0", 0));
    try std.testing.expectEqualStrings("p_pair__4(t1).f0", try expression(arena, "p_pair__4", "t1", 1));
    try std.testing.expectEqualStrings("p_pair__4(t1, a0).f0, p_pair__4(t1, a0).f1", try expression(arena, "p_pair__4", "t1, a0", 2));
}

const invariants = @import("invariants.zig");
const manifest = @import("manifest.zig");
const Locator = @import("locate.zig").Locator;

/// The C of a proof build with one loop invariant whose `.decreases` gives a tuple, and writes its
/// fields through a pointer, as the C backend writes a tuple (design §3).
const decreasing_c =
    \\#define root_Pointers_function__1 sapo_invariant_function_proof_a_0
    \\void const *const root_Pointers_function__1 = ((void const *)&p_count__341);
    \\#define root_Pointers_holds__2 sapo_invariant_holds_proof_a_0
    \\void const *const root_Pointers_holds__2 = ((void const *)&p_holds__345);
    \\#define root_Pointer_function__3 sapo_invariant_decreases_proof_a_0
    \\void const *const root_Pointer_function__3 = ((void const *)&p_falls__346);
    \\static uint32_t p_count__341(uint32_t const a0) {
    \\ uint32_t t1;
    \\ uint32_t t2;
    \\ t1 = UINT32_C(0);
    \\ /* dbg_var_ptr:index */
    \\ zig_loop_10:
    \\ t2 = t1;
    \\ t1 = t2 + UINT32_C(1);
    \\ goto zig_loop_10;
    \\ return t1;
    \\}
    \\static bool p_holds__345(uint32_t const a0, uint32_t const a1) {
    \\ bool t0;
    \\ t0 = a0 <= a1;
    \\ return t0;
    \\}
    \\static struct tuple_2_u32_u32_3 p_falls__346(uint32_t const a0, uint32_t const a1) {
    \\ uint32_t *t1;
    \\ struct tuple_2_u32_u32_3 t0;
    \\ t1 = (uint32_t *)&t0.f0;
    \\ (*t1) = a1 - a0;
    \\ t1 = (uint32_t *)&t0.f1;
    \\ (*t1) = UINT32_C(0);
    \\ return t0;
    \\}
;

test "of_proof calls the decreases with the values of holds, and refuses one that writes memory" {
    var arena_state: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, std.testing.io, &.{});
    var refusal: []const u8 = "";
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .loop_invariants = &.{
        .{ .loop = 0, .values = &.{ "index", "index" }, .modifies = &.{}, .decreases = 2 },
    } };
    const contracts = try invariants.of_proof(arena, decreasing_c, &locator, proof, &refusal);
    try std.testing.expectEqualStrings("p_falls__346", contracts[0].decreases.?.function);
    try std.testing.expectEqualStrings("p_falls__346(t1, t1).f0, p_falls__346(t1, t1).f1", contracts[0].decreases.?.expression);
    const impure = try std.mem.replaceOwned(u8, arena, decreasing_c, " (*t1) = UINT32_C(0);", " lib_count__12 = a0;");
    try std.testing.expectError(error.InvariantRefused, invariants.of_proof(arena, impure, &locator, proof, &refusal));
    try std.testing.expectEqualStrings("proof proof_a: loop invariant 0: decreases writes memory other than its own locals in p_falls__346: lib_count__12 = a0", refusal);
}
