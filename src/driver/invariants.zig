//! The loop contracts that CBMC's `goto-instrument` reads, made from the loop invariants of a
//! proof (decision 21). For each invariant, the driver finds the loop in the C, the C names of
//! the values that `holds` takes, the locals that the loop writes, and the memory of `.modifies`.
//! It checks that `holds` writes only its own locals. It refuses an invariant that it cannot
//! make into a contract, with a message, and Sapo then stops with exit status 2.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");
const loops = @import("loops.zig");
const loops_counter = @import("loops_counter.zig");
const purity = @import("purity.zig");
const invariants_decreases = @import("invariants_decreases.zig");
const invariants_symbols = @import("invariants_symbols.zig");
const legal = @import("legal.zig");
const stubs = @import("stubs.zig");
const manifest = @import("manifest.zig");
const Locator = @import("locate.zig").Locator;
const Place = invariants_symbols.Place;
const Symbols = invariants_symbols.Symbols;
const contains = invariants_symbols.contains;

/// The prefix of the exported pointer to the function that holds a loop with an invariant.
pub const function_prefix = "sapo_invariant_function_";
/// The prefix of the exported pointer to the `holds` of an invariant.
pub const holds_prefix = "sapo_invariant_holds_";
/// The name in `.values` of the passes that the loop finished: the library's `sapo.passes`.
pub const passes = "sapo.passes";

/// One loop contract, in the terms of `goto-instrument --loop-contracts-file`.
pub const Contract = struct {
    /// The C function that holds the loop.
    function: []const u8,
    /// The C function `holds` that the invariant calls.
    holds: []const u8,
    /// The loop's number in CBMC's goto program.
    goto_id: u32,
    /// The C expression of the invariant: `<holds>(t1, a0, t0) != 0`, then the legal values of each
    /// value that C keeps in more bits than its Zig type has (decision 62).
    invariant: []const u8,
    /// The places that the loop may write, joined by commas: the locals it writes, and the
    /// memory of `.modifies`.
    assigns: []const u8,
    /// The symbol of each C name in `invariant` and `assigns`, as `t1, <function>::1::t1`,
    /// joined by `; `.
    symbol_map: []const u8,
    /// The count of places in `assigns`.
    targets: u32,
    /// The decreases clause of the loop, or null when the proof does not check that the loop ends.
    decreases: ?invariants_decreases.Decreases = null,
};

pub const Error = error{InvariantRefused} || Allocator.Error;

/// The contracts of the loop invariants of `proof`. On error.InvariantRefused, `refusal` holds
/// the message.
pub fn of_proof(
    arena: Allocator,
    text: []const u8,
    locator: *Locator,
    proof: manifest.Proof,
    refusal: *[]const u8,
) Error![]const Contract {
    const contracts = try arena.alloc(Contract, proof.loop_invariants.len);
    for (proof.loop_invariants, contracts, 0..) |invariant, *contract, index| {
        var builder: Builder = .{
            .arena = arena,
            .text = text,
            .locator = locator,
            .proof = proof.name,
            .invariants = proof.loop_invariants,
            .index = index,
            .refusal = refusal,
        };
        contract.* = try builder.build(invariant);
        for (contracts[0..index]) |earlier| {
            if (std.mem.eql(u8, earlier.function, contract.function) and earlier.goto_id == contract.goto_id) {
                return builder.refuse("two loop invariants name one loop of {s}", .{contract.function});
            }
        }
    }
    return contracts;
}

/// Makes the contracts of each proof's loop invariants. On error.InvariantRefused, `refusal` holds
/// the message.
pub fn resolve(arena: Allocator, text: []const u8, locator: *Locator, proofs: []manifest.Proof, refusal: *[]const u8) Error!void {
    for (proofs) |*proof| proof.contracts = try of_proof(arena, text, locator, proof.*, refusal);
}

const Builder = struct {
    arena: Allocator,
    text: []const u8,
    locator: *Locator,
    proof: []const u8,
    /// Each loop invariant of the proof, and the one that the builder makes a contract of.
    invariants: []const manifest.LoopInvariant,
    index: usize,
    refusal: *[]const u8,
    /// What the builder knows of the function, once it found it.
    function: c_text.Function = undefined,
    display_name: []const u8 = "",
    loops: []const loops.Loop = &.{},
    loop: loops.Loop = undefined,
    written: []const []const u8 = &.{},
    locals: []const c_text.Variable = &.{},
    c_parameters: []const c_text.Variable = &.{},
    zig_parameters: []const []const u8 = &.{},

    fn refuse(builder: *const Builder, comptime format: []const u8, arguments: anytype) Error {
        const message = try std.fmt.allocPrint(builder.arena, format, arguments);
        builder.refusal.* = try std.fmt.allocPrint(builder.arena, "proof {s}: loop invariant {d}: {s}", .{ builder.proof, builder.index, message });
        return error.InvariantRefused;
    }

    fn build(builder: *Builder, invariant: manifest.LoopInvariant) Error!Contract {
        const function_name = try builder.holder(builder.index);
        const holds_name = try builder.pointee(holds_prefix, builder.index);
        try builder.find_loop(function_name, invariant.loop);
        try builder.check_inner(function_name, invariant.loop);
        const holds_parameters = try builder.check_holds(holds_name, invariant.values.len);
        var symbols: Symbols = .{ .arena = builder.arena, .function = function_name };
        var arguments: std.ArrayList(u8) = .empty;
        var values_are_legal: []const u8 = "";
        for (invariant.values, holds_parameters, 0..) |name, parameter, position| {
            const place = try builder.lookup(name);
            if (!std.mem.eql(u8, place.type_name, parameter.type_name)) {
                return builder.refuse("{s} is {s} in the C, and holds takes {s} there", .{ name, place.type_name, parameter.type_name });
            }
            if (place.kind == .constant and contains(builder.written, place.c_name)) {
                return builder.refuse("the loop reuses the C local of the const {s}; make it a parameter, or copy it to a var", .{name});
            }
            if (position > 0) try arguments.appendSlice(builder.arena, ", ");
            try arguments.appendSlice(builder.arena, place.c_name);
            try symbols.add(place);
            if (position >= invariant.legal.len) continue;
            const clause = try legal.clause(builder.arena, place.c_name, invariant.legal[position]);
            values_are_legal = try std.mem.concat(builder.arena, u8, &.{ values_are_legal, clause });
        }
        const assigns = try builder.assigns_of(invariant.modifies, &symbols);
        const decreases = if (invariant.decreases) |fields| try builder.decreases_of(fields, arguments.items) else null;
        return .{
            .function = function_name,
            .holds = holds_name,
            .goto_id = builder.loop.goto_id,
            .invariant = try std.fmt.allocPrint(builder.arena, "{s}({s}) != 0{s}", .{ holds_name, arguments.items, values_are_legal }),
            .assigns = assigns,
            .symbol_map = symbols.text.items,
            .targets = @intCast(builder.written.len + invariant.modifies.len),
            .decreases = decreases,
        };
    }

    /// The decreases clause of the invariant, which calls its `.decreases` with `arguments`.
    /// Refuses a `.decreases` that writes memory, as `check_holds` refuses a `holds` that does.
    fn decreases_of(builder: *const Builder, fields: u32, arguments: []const u8) Error!invariants_decreases.Decreases {
        const name = try builder.pointee(invariants_decreases.prefix, builder.index);
        if (try purity.check(builder.arena, builder.text, name)) |impurity| {
            return builder.refuse("decreases {s} in {s}: {s}", .{ impurity.reason, impurity.function, impurity.statement });
        }
        return .{ .function = name, .expression = try invariants_decreases.expression(builder.arena, name, arguments, fields) };
    }

    /// The C function that holds the loop of invariant `index`, by its path or by its pointer.
    fn holder(builder: *const Builder, index: usize) Error![]const u8 {
        const found = builder.invariants[index].function;
        return if (found.len > 0) found else builder.pointee(function_prefix, index);
    }

    /// The C name of the function that the exported pointer `<prefix><proof>_<index>` points at.
    fn pointee(builder: *const Builder, prefix: []const u8, index: usize) Error![]const u8 {
        const export_name = try std.fmt.allocPrint(builder.arena, "{s}{s}_{d}", .{ prefix, builder.proof, index });
        return stubs.pointee(builder.text, export_name) orelse builder.refuse("the C has no pointer {s}", .{export_name});
    }

    /// Refuses a loop with an invariant that holds a loop with none: DFCC cannot unwind a loop
    /// inside a loop contract.
    fn check_inner(builder: *const Builder, function_name: []const u8, loop_index: u32) Error!void {
        const outer = builder.loops[loop_index];
        for (builder.loops, 0..) |inner, inner_index| {
            if (inner.head <= outer.head or inner.back_edge >= outer.back_edge) continue;
            if (try builder.has_invariant(function_name, @intCast(inner_index))) continue;
            return builder.refuse(".loop {d} of {s} holds .loop {d}, which has no invariant; give it one, since CBMC cannot unwind a loop inside a loop with an invariant", .{ loop_index, builder.display_name, inner_index });
        }
    }

    /// Whether an invariant of the proof names loop `loop_index` of the C function `function_name`.
    fn has_invariant(builder: *const Builder, function_name: []const u8, loop_index: u32) Error!bool {
        for (builder.invariants, 0..) |invariant, index| {
            if (invariant.loop != loop_index) continue;
            if (std.mem.eql(u8, try builder.holder(index), function_name)) return true;
        }
        return false;
    }

    fn find_loop(builder: *Builder, function_name: []const u8, loop_index: u32) Error!void {
        builder.function = try c_text.find(builder.arena, builder.text, function_name) orelse
            return builder.refuse("the C has no definition of {s}", .{function_name});
        const zig_function = builder.locator.of_c_name(function_name) catch null;
        builder.display_name = if (zig_function) |known| known.name else function_name;
        if (zig_function) |known| builder.zig_parameters = try known.parameter_names(builder.arena);
        const all = loops.of_function(builder.arena, builder.function) catch |failure| switch (failure) {
            error.LoopShape => return builder.refuse("the loops of {s} have a shape in the C that Sapo does not read", .{builder.display_name}),
            error.OutOfMemory => return error.OutOfMemory,
        };
        if (loop_index >= all.len) {
            return builder.refuse(".loop is {d}, and {s} has {d} loops in the C", .{ loop_index, builder.display_name, all.len });
        }
        builder.loops = all;
        builder.loop = all[loop_index];
        builder.written = try loops.written(builder.arena, builder.function, builder.loop);
        builder.locals = try c_text.locals(builder.arena, builder.function);
        builder.c_parameters = try c_text.parameters(builder.arena, builder.function);
    }

    /// Refuses a `holds` that writes memory, and returns its C parameters.
    fn check_holds(builder: *const Builder, holds_name: []const u8, values_len: usize) Error![]const c_text.Variable {
        if (try purity.check(builder.arena, builder.text, holds_name)) |impurity| {
            return builder.refuse("holds {s} in {s}: {s}", .{ impurity.reason, impurity.function, impurity.statement });
        }
        const holds = (try c_text.find(builder.arena, builder.text, holds_name)).?;
        const parameters = try c_text.parameters(builder.arena, holds);
        if (parameters.len != values_len) {
            return builder.refuse("holds takes {d} values in the C, and .values names {d}; the C drops a value of a type with no bits", .{ parameters.len, values_len });
        }
        return parameters;
    }

    /// The C name and type of the value `name`: the passes of the loop, a parameter of the function,
    /// or a `var` or a `const` that the function declares before the loop.
    fn lookup(builder: *const Builder, name: []const u8) Error!Place {
        if (std.mem.eql(u8, name, passes)) return builder.passes_of_loop();
        for (builder.zig_parameters, 0..) |parameter, position| {
            if (!std.mem.eql(u8, parameter, name)) continue;
            if (builder.zig_parameters.len != builder.c_parameters.len) {
                return builder.refuse("the C of {s} drops a parameter of a type with no bits, so Sapo cannot find {s}", .{ builder.display_name, name });
            }
            const c_parameter = builder.c_parameters[position];
            return .{ .c_name = c_parameter.name, .type_name = c_parameter.type_name, .kind = .parameter };
        }
        const storage = loops.storage_of(builder.function, builder.loop.head, name);
        const place: Place = switch (storage) {
            .variable => |local| .{ .c_name = local, .type_name = "", .kind = .variable },
            .constant => |local| .{ .c_name = local, .type_name = "", .kind = .constant },
            .missing => return builder.refuse("{s} is no parameter of {s}, and no var or const that it declares before the loop", .{ name, builder.display_name }),
            .ambiguous => return builder.refuse("{s} declares two values named {s} before the loop", .{ builder.display_name, name }),
            .unsupported => return builder.refuse("Sapo cannot read the C that keeps {s}", .{name}),
        };
        const variable = c_text.variable_named(builder.locals, place.c_name) orelse
            return builder.refuse("the C keeps {s} in {s}, which it does not declare", .{ name, place.c_name });
        return .{ .c_name = place.c_name, .type_name = variable.type_name, .kind = place.kind };
    }

    /// The counter of the loop, which only a `for` loop has (decision 72).
    fn passes_of_loop(builder: *const Builder) Error!Place {
        const local = loops_counter.counter_of(builder.function, builder.loop) orelse
            return builder.refuse("{s} counts the passes of a for loop, and the C of .loop {d} of {s} has no such counter; for a while loop, name the variable that it counts with", .{ passes, builder.invariants[builder.index].loop, builder.display_name });
        return .{ .c_name = local, .type_name = "uintptr_t", .kind = .variable };
    }

    /// The places that the loop may write: its locals, and the object behind each slice or
    /// pointer of `modifies`.
    fn assigns_of(builder: *const Builder, modifies: []const []const u8, symbols: *Symbols) Error![]const u8 {
        var assigns: std.ArrayList(u8) = .empty;
        for (builder.written) |local| {
            if (assigns.items.len > 0) try assigns.appendSlice(builder.arena, ", ");
            try assigns.appendSlice(builder.arena, local);
            try symbols.add(.{ .c_name = local, .type_name = "", .kind = .variable });
        }
        for (modifies) |name| {
            const place = try builder.lookup(name);
            const pointer = if (std.mem.startsWith(u8, place.type_name, "struct slice_"))
                try std.fmt.allocPrint(builder.arena, "{s}.ptr", .{place.c_name})
            else if (std.mem.indexOfScalar(u8, place.type_name, '*') != null)
                place.c_name
            else
                return builder.refuse(".modifies names {s}, which is no slice and no pointer", .{name});
            if (assigns.items.len > 0) try assigns.appendSlice(builder.arena, ", ");
            try assigns.print(builder.arena, "__CPROVER_object_whole({s})", .{pointer});
            try symbols.add(place);
        }
        return assigns.items;
    }
};

// Tests.

const testing = std.testing;

/// The C of a proof build with one loop invariant: `count` and its `holds`, and the pointers that
/// the proof root exports.
const count_c =
    \\#define root_Pointers_function__1 sapo_invariant_function_proof_a_0
    \\void const *const root_Pointers_function__1 = ((void const *)&p_count__341);
    \\#define root_Pointers_holds__2 sapo_invariant_holds_proof_a_0
    \\void const *const root_Pointers_holds__2 = ((void const *)&p_holds__345);
    \\static uint64_t p_count__341(uint32_t const a0, struct slice_u8_1 const a1) {
    \\ uint64_t t0;
    \\ uint32_t t1;
    \\ uint32_t t2;
    \\ struct tuple_2_u64_u1_2 t6;
    \\ uint8_t *t7;
    \\ struct slice_u8_1 t10;
    \\ uint64_t *t11;
    \\ t0 = UINT64_C(0);
    \\ /* dbg_var_ptr:total */
    \\ t10 = a1;
    \\ /* dbg_var_ptr:bytes */
    \\ t11 = &t0;
    \\ /* dbg_var_ptr:cursor */
    \\ t1 = UINT32_C(0);
    \\ /* dbg_var_ptr:index */
    \\ zig_loop_10:
    \\ t2 = t1;
    \\ t6.f1 = zig_addo_u64(&t6.f0, t0, UINT64_C(1), UINT8_C(64));
    \\ t0 = t6.f0;
    \\ t7 = &a1.ptr[t2];
    \\ (*t7) = UINT8_C(0);
    \\ t1 = t2 + UINT32_C(1);
    \\ goto zig_loop_10;
    \\ return t0;
    \\}
    \\static bool p_holds__345(uint32_t const a0, uint32_t const a1, uint64_t const a2) {
    \\ bool t0;
    \\ t0 = a0 <= a1;
    \\ return t0;
    \\}
;

/// The contracts of `text` for one invariant of proof_a.
fn contracts_of(arena: Allocator, text: []const u8, invariant: manifest.LoopInvariant, refusal: *[]const u8) ![]const Contract {
    var locator: Locator = try .init(arena, testing.io, &.{});
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .loop_invariants = &.{invariant} };
    return of_proof(arena, text, &locator, proof, refusal);
}

test "of_proof adds the legal values of each value, in a function that a path names" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var refusal: []const u8 = "";
    const values_are_legal: []const []const legal.Range = &.{ &.{}, &.{.{ .low = 0, .high = 1 }}, &.{.{ .low = -1, .high = 4 }} };
    const no_pointer = try std.mem.replaceOwned(u8, arena, count_c, "((void const *)&p_count__341)", "0");
    const contracts = try contracts_of(arena, no_pointer, .{ .loop = 0, .values = &.{ "index", "index", "total" }, .modifies = &.{}, .legal = values_are_legal, .function = "p_count__341" }, &refusal);
    try testing.expectEqualStrings("p_holds__345(t1, t1, t0) != 0 && ((t1 >= 0LL && t1 <= 1LL)) && ((t0 >= -1LL && t0 <= 4LL))", contracts[0].invariant);
}

test "of_proof makes the contract of a loop from its invariant" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var refusal: []const u8 = "";
    const contracts = try contracts_of(arena, count_c, .{ .loop = 0, .values = &.{ "index", "index", "total" }, .modifies = &.{} }, &refusal);
    try testing.expectEqual(1, contracts.len);
    const contract = contracts[0];
    try testing.expectEqualStrings("p_count__341 p_holds__345", try std.mem.concat(arena, u8, &.{ contract.function, " ", contract.holds }));
    try testing.expectEqual(0, contract.goto_id);
    try testing.expectEqualStrings("p_holds__345(t1, t1, t0) != 0", contract.invariant);
    try testing.expectEqualStrings("t2, t6, t0, t7, t1", contract.assigns);
    try testing.expectEqual(5, contract.targets);
    try testing.expectEqualStrings(
        "t1, p_count__341::1::t1; t0, p_count__341::1::t0; t2, p_count__341::1::t2; t6, p_count__341::1::t6; t7, p_count__341::1::t7",
        contract.symbol_map,
    );
}

test "of_proof adds the whole object of each slice and pointer of .modifies" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var refusal: []const u8 = "";
    const contracts = try contracts_of(arena_state.allocator(), count_c, .{ .loop = 0, .values = &.{ "index", "index", "total" }, .modifies = &.{ "bytes", "cursor" } }, &refusal);
    try testing.expectEqualStrings("t2, t6, t0, t7, t1, __CPROVER_object_whole(t10.ptr), __CPROVER_object_whole(t11)", contracts[0].assigns);
    try testing.expectEqual(7, contracts[0].targets);
}

test "of_proof gives the passes of a for loop, and refuses them for a while loop" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var refusal: []const u8 = "";
    const invariant: manifest.LoopInvariant = .{ .loop = 0, .values = &.{ passes, passes, "total" }, .modifies = &.{} };
    try testing.expectError(error.InvariantRefused, contracts_of(arena, count_c, invariant, &refusal));
    try testing.expectEqualStrings("proof proof_a: loop invariant 0: sapo.passes counts the passes of a for loop, and the C of .loop 0 of p_count__341 has no such counter; for a while loop, name the variable that it counts with", refusal);
    const start = try std.mem.replaceOwned(u8, arena, count_c, " t1 = UINT32_C(0);\n /* dbg_var_ptr:index */", " t1 = (uintptr_t)0ul;");
    const step = try std.mem.replaceOwned(u8, arena, start, "t1 = t2 + UINT32_C(1);", "t2 = t2 + (uintptr_t)1ul;\n t1 = t2;");
    const counted = try std.mem.replaceOwned(u8, arena, step, "uint32_t const a0, uint32_t const a1,", "uintptr_t const a0, uintptr_t const a1,");
    try testing.expectEqualStrings("p_holds__345(t1, t1, t0) != 0", (try contracts_of(arena, counted, invariant, &refusal))[0].invariant);
}

/// The C of a function whose loop writes the local of a `const`: the C backend reuses `t1` once
/// the code no longer reads `start`.
const reused_c =
    \\#define root_Pointers_function__1 sapo_invariant_function_proof_a_0
    \\void const *const root_Pointers_function__1 = ((void const *)&p_scan__50);
    \\#define root_Pointers_holds__2 sapo_invariant_holds_proof_a_0
    \\void const *const root_Pointers_holds__2 = ((void const *)&p_holds__51);
    \\static uint32_t p_scan__50(uint32_t const a0) {
    \\ uint32_t t0;
    \\ uint32_t t1;
    \\ uint32_t const *t2;
    \\ t1 = a0;
    \\ t2 = (uint32_t const *)&t1;
    \\ /* dbg_var_val:start */
    \\ t0 = UINT32_C(0);
    \\ /* dbg_var_ptr:index */
    \\ zig_loop_7:
    \\ t1 = t0 + UINT32_C(1);
    \\ t0 = t1;
    \\ goto zig_loop_7;
    \\ return t0;
    \\}
    \\static bool p_holds__51(uint32_t const a0, uint32_t const a1) {
    \\ bool t0;
    \\ t0 = a0 <= a1;
    \\ return t0;
    \\}
;

test "of_proof refuses a const whose C local the loop reuses" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var refusal: []const u8 = "";
    try testing.expectError(error.InvariantRefused, contracts_of(arena_state.allocator(), reused_c, .{ .loop = 0, .values = &.{ "index", "start" }, .modifies = &.{} }, &refusal));
    try testing.expectEqualStrings("proof proof_a: loop invariant 0: the loop reuses the C local of the const start; make it a parameter, or copy it to a var", refusal);
}

test "of_proof refuses each invariant that it cannot make into a contract" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var refusal: []const u8 = "";
    try testing.expectError(error.InvariantRefused, contracts_of(arena, count_c, .{ .loop = 0, .values = &.{ "index", "n", "total" }, .modifies = &.{} }, &refusal));
    try testing.expectEqualStrings("proof proof_a: loop invariant 0: n is no parameter of p_count__341, and no var or const that it declares before the loop", refusal);
    try testing.expectError(error.InvariantRefused, contracts_of(arena, count_c, .{ .loop = 0, .values = &.{ "total", "index", "total" }, .modifies = &.{} }, &refusal));
    try testing.expectEqualStrings("proof proof_a: loop invariant 0: total is uint64_t in the C, and holds takes uint32_t there", refusal);
    try testing.expectError(error.InvariantRefused, contracts_of(arena, count_c, .{ .loop = 0, .values = &.{ "index", "index" }, .modifies = &.{} }, &refusal));
    try testing.expectError(error.InvariantRefused, contracts_of(arena, count_c, .{ .loop = 0, .values = &.{ "index", "index", "total" }, .modifies = &.{"index"} }, &refusal));
    try testing.expectEqualStrings("proof proof_a: loop invariant 0: .modifies names index, which is no slice and no pointer", refusal);
    const impure = try std.mem.replaceOwned(u8, arena, count_c, " t0 = a0 <= a1;", " lib_count__12 = a0;");
    try testing.expectError(error.InvariantRefused, contracts_of(arena, impure, .{ .loop = 0, .values = &.{ "index", "index", "total" }, .modifies = &.{} }, &refusal));
    try testing.expectEqualStrings("proof proof_a: loop invariant 0: holds writes memory other than its own locals in p_holds__345: lib_count__12 = a0", refusal);
}

/// The C of a proof with a loop inside a loop, and two pointers to each function: one pair for
/// each of two invariants.
const nested_c =
    \\#define root_Pointers_function__1 sapo_invariant_function_proof_a_0
    \\void const *const root_Pointers_function__1 = ((void const *)&p_grid__341);
    \\#define root_Pointers_holds__2 sapo_invariant_holds_proof_a_0
    \\void const *const root_Pointers_holds__2 = ((void const *)&p_holds__345);
    \\#define root_Pointers_function__3 sapo_invariant_function_proof_a_1
    \\void const *const root_Pointers_function__3 = ((void const *)&p_grid__341);
    \\#define root_Pointers_holds__4 sapo_invariant_holds_proof_a_1
    \\void const *const root_Pointers_holds__4 = ((void const *)&p_holds__345);
    \\static uint32_t p_grid__341(uint32_t const a0) {
    \\ uint32_t t0;
    \\ uint32_t t1;
    \\ t0 = UINT32_C(0);
    \\ /* dbg_var_ptr:row */
    \\ zig_loop_5:
    \\ t1 = UINT32_C(0);
    \\ /* dbg_var_ptr:cell */
    \\ zig_loop_9:
    \\ t1 = t1 + UINT32_C(1);
    \\ goto zig_loop_9;
    \\ t0 = t0 + UINT32_C(1);
    \\ goto zig_loop_5;
    \\ return t0;
    \\}
    \\static bool p_holds__345(uint32_t const a0, uint32_t const a1) {
    \\ bool t0;
    \\ t0 = a0 <= a1;
    \\ return t0;
    \\}
;

test "of_proof refuses an outer loop invariant when the inner loop has none" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    var refusal: []const u8 = "";
    const outer: manifest.LoopInvariant = .{ .loop = 0, .values = &.{ "row", "row" }, .modifies = &.{} };
    const inner: manifest.LoopInvariant = .{ .loop = 1, .values = &.{ "row", "cell" }, .modifies = &.{} };
    var proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .loop_invariants = &.{outer} };
    try testing.expectError(error.InvariantRefused, of_proof(arena, nested_c, &locator, proof, &refusal));
    try testing.expectEqualStrings(
        "proof proof_a: loop invariant 0: .loop 0 of p_grid__341 holds .loop 1, which has no invariant; give it one, since CBMC cannot unwind a loop inside a loop with an invariant",
        refusal,
    );
    proof.loop_invariants = &.{ outer, inner };
    const contracts = try of_proof(arena, nested_c, &locator, proof, &refusal);
    try testing.expectEqual(1, contracts[0].goto_id);
    try testing.expectEqual(0, contracts[1].goto_id);
    try testing.expectEqualStrings("p_holds__345(t0, t1) != 0", contracts[1].invariant);
}
