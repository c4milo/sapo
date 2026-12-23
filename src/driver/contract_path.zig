//! The function under a contract that a path names (decision 65). No Zig expression of the proof
//! names that function, so `check` of the contract calls a placeholder of the same type, and the
//! proof root exports the placeholder as the function under the contract. The driver finds the
//! function of the path, and sends each call of the placeholder to it with the jump of a stub:
//! `-D SAPO_STUB_<placeholder>=<function>`. The proof then checks the contract of that function.
//!
//! The proof that checks the contract may not reach the function. So the driver takes the only
//! instance whose C types are those of the contract, in the whole C of the file. It refuses a path
//! with two such instances, since a stub could then replace the one that no proof checked. It also
//! refuses a contract whose Zig types are not those of the function: C writes a `u3` and a `u8` as
//! one type, and `llvm_ir_types.zig` compares them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const by_path = @import("by_path.zig");
const contract_check = @import("contract_check.zig");
const llvm_ir = @import("llvm_ir.zig");
const llvm_ir_types = @import("llvm_ir_types.zig");
const locate = @import("locate.zig");
const manifest = @import("manifest.zig");
const stubs = @import("stubs.zig");

/// Gives each proof whose contract takes a path the C name of its function and the macro of the
/// jump to it. Returns the placeholders, each of which takes a jump. On a refusal it sets `refusal`
/// and gives null.
pub fn resolve(arena: Allocator, search: by_path.Search, types: *const llvm_ir_types.Types, proofs: []manifest.Proof, refusal: *[]const u8) llvm_ir.Error!?[]const []const u8 {
    var placeholders: std.ArrayList([]const u8) = .empty;
    for (proofs) |*proof| {
        if (proof.contract_path.len == 0) continue;
        const placeholder = try placeholder_of(arena, search, proof.name) orelse {
            refusal.* = try std.fmt.allocPrint(arena, "proof {s}: the C holds no function in the place of {s}", .{ proof.name, proof.contract_path });
            return null;
        };
        const request: by_path.Request = .{ .proof = proof.name, .use = .contract, .path = proof.contract_path, .types = try by_path.prototype(arena, placeholder) };
        const function = try by_path.function_of(arena, search, request, refusal) orelse return null;
        if (try other_types(arena, types, request, try by_path.prototype(arena, function))) |reason| {
            refusal.* = reason;
            return null;
        }
        proof.contract_function = function.name;
        const jump = try stubs.define(arena, .{ .original = placeholder.name, .replacement = function.name });
        proof.defines = try std.mem.concat(arena, []const u8, &.{ proof.defines, &.{jump} });
        try placeholders.append(arena, placeholder.name);
    }
    return placeholders.items;
}

/// Why the function of `request`, with the C types `function_types`, has other types than the
/// contract, or null when it has the same.
fn other_types(arena: Allocator, types: *const llvm_ir_types.Types, request: by_path.Request, function_types: []const u8) llvm_ir.Error!?[]const u8 {
    const head = try std.fmt.allocPrint(arena, "proof {s} checks the contract of {s}", .{ request.proof, request.path });
    const advice = "Give ensures the result and the parameters of the function";
    if (!std.mem.eql(u8, function_types, request.types)) {
        return try std.fmt.allocPrint(arena, "{s} with other C types: the function is {s}, and the contract is {s}. {s}", .{ head, function_types, request.types, advice });
    }
    return switch (try llvm_ir_types.compare(arena, types, request.proof, request.path)) {
        .same => null,
        .unknown => try std.fmt.allocPrint(arena, "{s}, and the LLVM IR of the proofs does not give the Zig types of both", .{head}),
        .differ => |names| try std.fmt.allocPrint(arena, "{s} with other Zig types: the contract has {s} where the function has {s}. {s}", .{ head, names.contract, names.function, advice }),
    };
}

/// The function that the proof `name` calls in the place of the function of the path.
fn placeholder_of(arena: Allocator, search: by_path.Search, name: []const u8) Allocator.Error!?by_path.Definition {
    const pointer = try std.mem.concat(arena, u8, &.{ contract_check.function_prefix, name });
    return by_path.find(search.defined, stubs.pointee(search.text, pointer) orelse return null);
}

// Tests.

const testing = std.testing;

/// The C of a proof that checks the contract of `lines.map` over a `u8`, and of two instances of
/// it, for a `u8` and for a `u16`.
const sample =
    \\#define root_Pointers_function__1 sapo_contract_function_proof_a
    \\void const *const root_Pointers_function__1 = ((void const *)&p_call__9);
    \\static uint8_t p_call__9(uint8_t const a0) {
    \\}
    \\static uint8_t lines_map__anon_3__14(uint8_t const a0) {
    \\}
    \\static uint16_t lines_map__anon_5__15(uint16_t const a0) {
    \\}
    \\static uint8_t lines_twice__anon_6__16(uint8_t const a0) {
    \\}
    \\static zig_cold uint8_t lines_twice__anon_7__17(uint8_t const a0) {
    \\}
    \\static uint8_t lines_wide__18(uint8_t const a0) {
    \\}
    \\static uint8_t lines_lost__19(uint8_t const a0) {
    \\}
;

/// The LLVM IR of the same proof. The function `lines.wide` takes a `u8`, and the contract a `u3`.
const sample_ir =
    \\@sapo_contract_function_proof_a = alias ptr, ptr @export_contract.function
    \\@export_contract.function = internal unnamed_addr constant ptr @p.call, align 8
    \\define void @p.call() {
    \\!1 = distinct !DISubprogram(name: "call", linkageName: "p.call", line: 1, type: !10)
    \\!2 = distinct !DISubprogram(name: "map__anon_8", linkageName: "lines.map__anon_8", line: 1, type: !10)
    \\!3 = distinct !DISubprogram(name: "wide", linkageName: "lines.wide", line: 1, type: !11)
    \\!10 = !DISubroutineType(types: !12)
    \\!11 = !DISubroutineType(types: !13)
    \\!12 = !{!14, !15}
    \\!13 = !{!14, !14}
    \\!14 = !DIBasicType(name: "u8", size: 8, encoding: DW_ATE_unsigned)
    \\!15 = !DIBasicType(name: "u3", size: 8, encoding: DW_ATE_unsigned)
;

/// What `resolve` gives for the contract of `path` in `sample`.
fn resolved(arena: Allocator, text: []const u8, proof: *[1]manifest.Proof, path: []const u8, refusal: *[]const u8) !?[]const []const u8 {
    var locator: locate.Locator = .{ .arena = arena, .io = testing.io };
    proof.* = .{.{ .name = "proof_a", .unwind = null, .should_fail = false, .contract_places = 0, .contract_path = path }};
    const types = (try llvm_ir.read(arena, sample_ir)).types;
    return resolve(arena, .{ .text = text, .defined = try by_path.definitions(arena, text), .locator = &locator }, &types, proof, refusal);
}

test "resolve finds the instance with the C types of the contract, and gives the jump to it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var proofs: [1]manifest.Proof = undefined;
    var refusal: []const u8 = "";
    const placeholders = (try resolved(arena_state.allocator(), sample, &proofs, "lines.map", &refusal)).?;
    try testing.expectEqualDeep(&[_][]const u8{"p_call__9"}, placeholders);
    try testing.expectEqualStrings("lines_map__anon_3__14", proofs[0].contract_function);
    try testing.expectEqualDeep(&[_][]const u8{"SAPO_STUB_p_call__9=lines_map__anon_3__14"}, proofs[0].defines);
}

test "resolve leaves a proof with no path as it is" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var proofs: [1]manifest.Proof = undefined;
    var refusal: []const u8 = "";
    const placeholders = (try resolved(arena_state.allocator(), sample, &proofs, "", &refusal)).?;
    try testing.expectEqual(0, placeholders.len);
    try testing.expectEqual(0, proofs[0].defines.len);
    try testing.expectEqualStrings("", proofs[0].contract_function);
}

test "resolve refuses a function with other Zig types of the same C types, or with none in the IR" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var proofs: [1]manifest.Proof = undefined;
    var refusal: []const u8 = "";
    try testing.expectEqual(null, try resolved(arena, sample, &proofs, "lines.wide", &refusal));
    try testing.expectEqualStrings("proof proof_a checks the contract of lines.wide with other Zig types: the contract has u3 where the function has u8. " ++
        "Give ensures the result and the parameters of the function", refusal);
    try testing.expectEqual(null, try resolved(arena, sample, &proofs, "lines.lost", &refusal));
    try testing.expectEqualStrings("proof proof_a checks the contract of lines.lost, and the LLVM IR of the proofs does not give the Zig types of both", refusal);
}

test "resolve refuses two instances of one type, other types, no function and no placeholder" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var proofs: [1]manifest.Proof = undefined;
    var refusal: []const u8 = "";
    try testing.expectEqual(null, try resolved(arena, sample, &proofs, "lines.twice", &refusal));
    try testing.expectEqualStrings("proof proof_a checks the contract of lines.twice, which names 2 functions of the C: lines_twice__anon_6__16, lines_twice__anon_7__17. " ++
        "sapo.Contract takes a function with one instance of its types in the file, and the C defines a generic function once for each instance", refusal);
    const wide_at = std.mem.indexOf(u8, sample, "static uint8_t lines_map").?;
    const next_at = std.mem.indexOf(u8, sample, "static uint16_t lines_map").?;
    const wide = try std.mem.concat(arena, u8, &.{ sample[0..wide_at], sample[next_at..] });
    try testing.expectEqual(null, try resolved(arena, wide, &proofs, "lines.map", &refusal));
    try testing.expectEqualStrings("proof proof_a checks the contract of lines.map with other C types: the function is uint16_t (uint16_t), and the contract is uint8_t (uint8_t). " ++
        "Give ensures the result and the parameters of the function", refusal);
    try testing.expectEqual(null, try resolved(arena, sample, &proofs, "lines.gone", &refusal));
    try testing.expectEqualStrings("proof proof_a checks the contract of lines.gone, and the C has no function of that path, nor one named gone. " ++
        "The C holds only the functions that a proof calls, and no inline function.", refusal);
    try testing.expectEqual(null, try resolved(arena, sample[next_at..], &proofs, "lines.map", &refusal));
    try testing.expectEqualStrings("proof proof_a: the C holds no function in the place of lines.map", refusal);
}
