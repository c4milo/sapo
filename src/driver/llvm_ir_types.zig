//! The Zig types of a function in the LLVM IR (decision 65). C writes a `u3`, an `enum(u8)` and a
//! `u8` as one type, so the C cannot tell whether a contract that names its function by a path has
//! the types of that function. With a type that is too narrow, the check of the contract would
//! read only a part of the values that the function takes, and its stub would stand for all.
//!
//! The metadata of a function names its type, `!DISubprogram(name: "double", ..., type: !1170`. LLVM
//! holds one node for equal types: two functions with the same Zig types name one node.
//!
//! ```llvm
//! @sapo_contract_function_proof_a = alias ptr, ptr @sapo_proofs.export_contract.Pointers.function
//! @sapo_proofs.export_contract.Pointers.function = internal unnamed_addr constant ptr @a.call, align 8
//! !1170 = !DISubroutineType(types: !1171)
//! !1171 = !{!60, !1083, !60}
//! !60 = !DIBasicType(name: "u8", size: 8, encoding: DW_ATE_unsigned)
//! ```

const std = @import("std");
const Allocator = std.mem.Allocator;
const contract_check = @import("contract_check.zig");
const llvm_ir = @import("llvm_ir.zig");
const locate = @import("locate.zig");
const Error = llvm_ir.Error;

/// The name of a type that the metadata gives no name.
const no_name = "a type with no name";

pub const Types = struct {
    /// The text of each `!<number> = <text>` of the IR.
    metadata: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    /// The symbol that each constant pointer or alias names.
    pointers: std.StringHashMapUnmanaged([]const u8) = .empty,
};

/// What the types of a contract are beside those of the function of its path.
pub const Verdict = union(enum) {
    same,
    /// The IR holds no function of the path, or none that the proof points at.
    unknown,
    /// The first types that differ, by their names.
    differ: struct { contract: []const u8, function: []const u8 },
};

/// Reads `line` when it defines a pointer: `@name = ... ptr @target, align 8`. Another line gives
/// nothing.
pub fn read_pointer(arena: Allocator, types: *Types, line: []const u8) Error!void {
    if (std.mem.indexOf(u8, line, contract_check.function_prefix) == null and
        std.mem.indexOf(u8, line, "export_contract") == null) return;
    const split = std.mem.indexOf(u8, line, " = ") orelse return;
    const at = std.mem.lastIndexOf(u8, line, " ptr @") orelse return;
    const name = try llvm_ir.symbol_of(arena, line[1..split]);
    const target = try llvm_ir.symbol_of(arena, line[at + " ptr @".len ..]);
    try types.pointers.put(arena, name, target);
}

/// Whether the function that the contract of the proof `proof` calls has the Zig types of a
/// function of `path`. One instance of a generic function with those types is enough: the C types
/// have already named the only instance that can have them.
pub fn compare(arena: Allocator, types: *const Types, proof: []const u8, path: []const u8) Error!Verdict {
    const exported = types.pointers.get(try std.mem.concat(arena, u8, &.{ contract_check.function_prefix, proof })) orelse return .unknown;
    const placeholder = types.pointers.get(exported) orelse return .unknown;
    const ident = try locate.c_ident(arena, path);
    var wanted: ?u32 = null;
    var given: std.ArrayList(u32) = .empty;
    var texts = types.metadata.valueIterator();
    while (texts.next()) |text| {
        if (std.mem.indexOf(u8, text.*, llvm_ir.function_kind) == null) continue;
        const name = try llvm_ir.function_name(arena, text.*);
        const node = try llvm_ir.field_number(text.*, " type: !");
        if (std.mem.eql(u8, name, placeholder)) wanted = node;
        if (std.mem.eql(u8, try locate.c_ident(arena, locate.strip_generic(name)), ident)) try given.append(arena, node);
    }
    const contract = wanted orelse return .unknown;
    if (given.items.len == 0) return .unknown;
    if (std.mem.indexOfScalar(u32, given.items, contract) != null) return .same;
    // The least node, since the order of a hash map is no order to report.
    return difference(arena, types, contract, std.mem.min(u32, given.items));
}

/// The first types that differ between the types of two functions.
fn difference(arena: Allocator, types: *const Types, contract: u32, function: u32) Error!Verdict {
    const ours = try parts(arena, types, contract);
    const theirs = try parts(arena, types, function);
    for (0..@max(ours.len, theirs.len)) |index| {
        const own: ?u32 = if (index < ours.len) ours[index] else null;
        const other: ?u32 = if (index < theirs.len) theirs[index] else null;
        if (own == other) continue;
        return .{ .differ = .{ .contract = try type_name(arena, types, own), .function = try type_name(arena, types, other) } };
    }
    return error.IrMalformed;
}

/// The nodes of the result and of the parameters of the type `node` of a function.
fn parts(arena: Allocator, types: *const Types, node: u32) Error![]const u32 {
    const text = types.metadata.get(node) orelse return error.IrMalformed;
    const list = types.metadata.get(try llvm_ir.field_number(text, "types: !")) orelse return error.IrMalformed;
    var nodes: std.ArrayList(u32) = .empty;
    var items = std.mem.splitScalar(u8, std.mem.trim(u8, list, "!{}"), ',');
    while (items.next()) |item| {
        try nodes.append(arena, std.fmt.parseInt(u32, std.mem.trim(u8, item, " !"), 10) catch return error.IrMalformed);
    }
    return nodes.items;
}

/// The Zig name of the type `node`, or that there is no such type.
fn type_name(arena: Allocator, types: *const Types, node: ?u32) Error![]const u8 {
    const text = types.metadata.get(node orelse return "no type") orelse return error.IrMalformed;
    return try llvm_ir.field_text(arena, text, "name: \"") orelse no_name;
}

// Tests.

const testing = std.testing;

const fixture =
    \\@sapo_proofs.export_contract.Pointers.function = internal unnamed_addr constant ptr @a.stand_in__struct_7.call, align 8, !dbg !90
    \\@"sapo_proofs.export_contract.Pointers.function.2" = internal unnamed_addr constant ptr @"b.of(\22x\22).call", align 8, !dbg !91
    \\@sapo_contract_function_proof_a = alias ptr, ptr @sapo_proofs.export_contract.Pointers.function
    \\@sapo_contract_function_proof_b = alias ptr, ptr @"sapo_proofs.export_contract.Pointers.function.2"
    \\@sapo_contract_function_proof_c = alias ptr, ptr @gone
    \\define internal fastcc i8 @a.stand_in__struct_7.call(i8 %0) #0 !dbg !5 {
    \\!5 = distinct !DISubprogram(name: "call", linkageName: "a.stand_in__struct_7.call", scope: !1, file: !1, line: 4, type: !20)
    \\!6 = distinct !DISubprogram(name: "call", linkageName: "b.of(\22x\22).call", scope: !1, file: !1, line: 4, type: !21)
    \\!7 = distinct !DISubprogram(name: "double", linkageName: "lib.double", scope: !1, file: !1, line: 4, type: !20)
    \\!8 = distinct !DISubprogram(name: "map__anon_3", linkageName: "lib.map__anon_3", scope: !1, file: !1, line: 4, type: !20)
    \\!9 = distinct !DISubprogram(name: "map__anon_4", linkageName: "lib.map__anon_4", scope: !1, file: !1, line: 4, type: !22)
    \\!20 = !DISubroutineType(types: !30)
    \\!21 = !DISubroutineType(types: !31)
    \\!22 = !DISubroutineType(types: !32)
    \\!30 = !{!40, !41}
    \\!31 = !{!40, !42}
    \\!32 = !{!40, !41, !43}
    \\!40 = !DIBasicType(name: "u8", size: 8, encoding: DW_ATE_unsigned)
    \\!41 = !DIBasicType(name: "u16", size: 16, encoding: DW_ATE_unsigned)
    \\!42 = !DIBasicType(name: "u3", size: 8, encoding: DW_ATE_unsigned)
    \\!43 = !DISubroutineType(types: !30)
;

test "compare takes a function that names the type node of the contract, and one such instance" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const types = (try llvm_ir.read(arena, fixture)).types;
    try testing.expectEqual(.same, try compare(arena, &types, "proof_a", "lib.double"));
    try testing.expectEqual(.same, try compare(arena, &types, "proof_a", "lib.map"));
}

test "compare names the first types that differ" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const types = (try llvm_ir.read(arena, fixture)).types;
    try testing.expectEqualDeep(Verdict{ .differ = .{ .contract = "u3", .function = "u16" } }, try compare(arena, &types, "proof_b", "lib.double"));
    // The function has a parameter more, whose type has no name.
    const longer = try std.mem.replaceOwned(u8, arena, fixture, "\"lib.double\", scope: !1, file: !1, line: 4, type: !20", "\"lib.double\", scope: !1, file: !1, line: 4, type: !22");
    const more = (try llvm_ir.read(arena, longer)).types;
    try testing.expectEqualDeep(Verdict{ .differ = .{ .contract = "no type", .function = no_name } }, try compare(arena, &more, "proof_a", "lib.double"));
}

test "compare says when the IR lacks the function, or what the proof points at" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const types = (try llvm_ir.read(arena, fixture)).types;
    try testing.expectEqual(.unknown, try compare(arena, &types, "proof_a", "lib.gone"));
    try testing.expectEqual(.unknown, try compare(arena, &types, "proof_c", "lib.double"));
    try testing.expectEqual(.unknown, try compare(arena, &types, "proof_d", "lib.double"));
}
