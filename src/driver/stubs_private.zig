//! Stubs of private functions (decision 49). `sapo.stub_private` names the original by its path:
//! the path of its file inside its module, with dots, then its containers and its name. No proof
//! outside the file can name the function in Zig, so the library exports no pointer to it.
//! `by_path.zig` finds the C function of the path. The driver refuses a replacement whose C types
//! differ from the original's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");
const locate = @import("locate.zig");
const by_path = @import("by_path.zig");
const Definition = by_path.Definition;
const Search = by_path.Search;

/// The words before a C definition's result type that do not change its type: the storage class,
/// and the hint of a cold function (design §3).
const attribute_words = [_][]const u8{ "static", "zig_cold" };

pub const Error = error{StubRefused} || Allocator.Error;

/// What a stub of a private function names: the proof, the path of the original, and the C name
/// of the replacement.
pub const Request = struct {
    proof: []const u8,
    path: []const u8,
    replacement: []const u8,
};

/// The C name of the original that `request.path` names. On a refusal it sets `refusal` and
/// returns `error.StubRefused`.
pub fn original_of(arena: Allocator, search: Search, request: Request, refusal: *[]const u8) Error![]const u8 {
    const wanted: by_path.Request = .{ .proof = request.proof, .use = .stub, .path = request.path };
    const original = try by_path.function_of(arena, search, wanted, refusal) orelse return error.StubRefused;
    const replacement = by_path.find(search.defined, request.replacement) orelse {
        refusal.* = try std.fmt.allocPrint(arena, "proof {s} stubs {s} with {s}, and the C does not define {s}", .{ request.proof, request.path, request.replacement, request.replacement });
        return error.StubRefused;
    };
    try check_types(arena, original, replacement, request, refusal);
    return original.name;
}

/// Refuses a replacement whose C result type or parameter types differ from the original's: the
/// jump at the top of the original passes its parameters to the replacement, and returns its
/// result.
fn check_types(arena: Allocator, original: Definition, replacement: Definition, request: Request, refusal: *[]const u8) Error!void {
    const original_types = try prototype(arena, original);
    const replacement_types = try prototype(arena, replacement);
    if (std.mem.eql(u8, original_types, replacement_types)) return;
    refusal.* = try std.fmt.allocPrint(arena, "proof {s} stubs {s} with a function of other C types: the original is {s}, and the replacement is {s}. " ++
        "Give the replacement the parameters and the result of the original", .{ request.proof, request.path, original_types, replacement_types });
    return error.StubRefused;
}

/// The C types of a definition, as `<result> (<parameter>, <parameter>)`, without the words of
/// `attribute_words`.
fn prototype(arena: Allocator, definition: Definition) Allocator.Error![]const u8 {
    const at = std.mem.indexOf(u8, definition.line, definition.name).?;
    var words: std.ArrayList([]const u8) = .empty;
    var head = std.mem.tokenizeScalar(u8, definition.line[0..at], ' ');
    while (head.next()) |word| {
        if (!is_attribute(word)) try words.append(arena, word);
    }
    const function: c_text.Function = .{ .name = definition.name, .definition = definition.line, .lines = &.{} };
    var types: std.ArrayList([]const u8) = .empty;
    for (try c_text.parameters(arena, function)) |parameter| try types.append(arena, parameter.type_name);
    return std.fmt.allocPrint(arena, "{s} ({s})", .{ try std.mem.join(arena, " ", words.items), try std.mem.join(arena, ", ", types.items) });
}

fn is_attribute(word: []const u8) bool {
    for (attribute_words) |attribute| {
        if (std.mem.eql(u8, word, attribute)) return true;
    }
    return false;
}

// Tests.

const testing = std.testing;

const sample_c =
    \\static uint32_t lines_count__12(struct slice_u8_50 a0, uintptr_t a1);
    \\static uint32_t lines_count__12(struct slice_u8_50 const a0, uintptr_t const a1) {
    \\ return 0;
    \\}
    \\static zig_cold uint32_t proof_bounded__40(struct slice_u8_50 const a0, uintptr_t const a1) {
    \\ return 0;
    \\}
    \\static uint32_t proof_short__41(struct slice_u8_50 const a0) {
    \\ return 0;
    \\}
    \\static void lines_Scanner_count__13(void) {
    \\}
    \\static uint8_t lines_map__anon_3__14(uint8_t const a0) {
    \\ if (a0) {
    \\ }
    \\ return a0;
    \\}
    \\static uint8_t lines_map__anon_5__15(uint8_t const a0) {
    \\ return a0;
    \\}
    \\static uint8_t lines_count(uint8_t const a0) {
    \\}
;

/// The refusal of `request` over `sample_c`, with a locator that finds no file.
fn refusal_of(arena: Allocator, request: Request) ![]const u8 {
    var locator: locate.Locator = .{ .arena = arena, .io = testing.io };
    var refusal: []const u8 = "";
    const search: Search = .{ .text = sample_c, .defined = try by_path.definitions(arena, sample_c), .locator = &locator };
    try testing.expectError(error.StubRefused, original_of(arena, search, request, &refusal));
    return refusal;
}

test "original_of finds the function of a path, and ignores a hint of the C backend" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: locate.Locator = .{ .arena = arena, .io = testing.io };
    var refusal: []const u8 = "";
    const request: Request = .{ .proof = "proof_a", .path = "lines.count", .replacement = "proof_bounded__40" };
    const search: Search = .{ .text = sample_c, .defined = try by_path.definitions(arena, sample_c), .locator = &locator };
    const original = try original_of(arena, search, request, &refusal);
    try testing.expectEqualStrings("lines_count__12", original);
}

test "prototype keeps the result type, and drops static and the hint of a cold function" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Lines that Zig 0.16.0 writes for a cold function and a `noreturn` one (design §3).
    const cold = "static zig_cold uint8_t hint_cold__212(uint8_t const a0) {";
    try testing.expectEqualStrings("uint8_t (uint8_t)", try prototype(arena, .{ .name = "hint_cold__212", .line = cold }));
    const never = "static zig_cold zig_noreturn void hint_never__214(uint8_t const a0) {";
    try testing.expectEqualStrings("zig_noreturn void (uint8_t)", try prototype(arena, .{ .name = "hint_never__214", .line = never }));
}

test "original_of refuses a replacement of other C types, and names both" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const refusal = try refusal_of(arena_state.allocator(), .{ .proof = "proof_a", .path = "lines.count", .replacement = "proof_short__41" });
    try testing.expectEqualStrings("proof proof_a stubs lines.count with a function of other C types: the original is uint32_t (struct slice_u8_50, uintptr_t), " ++
        "and the replacement is uint32_t (struct slice_u8_50). Give the replacement the parameters and the result of the original", refusal);
}

test "original_of refuses a path with no function, and names the functions of its last name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const near = try refusal_of(arena, .{ .proof = "proof_a", .path = "lines.Reader.count", .replacement = "proof_bounded__40" });
    try testing.expectEqualStrings("proof proof_a stubs lines.Reader.count, and the C has no function of that path. The C has these functions named count: " ++
        "lines_count__12, lines_Scanner_count__13. The C holds only the functions that a proof calls, and no inline function.", near);
    const none = try refusal_of(arena, .{ .proof = "proof_a", .path = "lines.width", .replacement = "proof_bounded__40" });
    try testing.expectEqualStrings("proof proof_a stubs lines.width, and the C has no function of that path, nor one named width. " ++
        "The C holds only the functions that a proof calls, and no inline function.", none);
}

test "original_of refuses a path of a generic function with two instances" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const refusal = try refusal_of(arena_state.allocator(), .{ .proof = "proof_a", .path = "lines.map", .replacement = "proof_bounded__40" });
    try testing.expectEqualStrings("proof proof_a stubs lines.map, which names 2 functions of the C: lines_map__anon_3__14, lines_map__anon_5__15. " ++
        "stub_private takes a function with one instance in the proof, and the C defines a generic function once for each instance", refusal);
}

test "original_of refuses a replacement that the C does not define" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const refusal = try refusal_of(arena_state.allocator(), .{ .proof = "proof_a", .path = "lines.count", .replacement = "proof_gone__9" });
    try testing.expectEqualStrings("proof proof_a stubs lines.count with proof_gone__9, and the C does not define proof_gone__9", refusal);
}

test "original_of takes the path that the locator finds, and names a candidate by its path from cwd" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // `a_b.zig` holds `c`, so its C name is `a_b_c`, as the path `a.b_c` would give.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a_b.zig", .data = "fn c(value: u8) u8 {\n    return value;\n}\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var locator: locate.Locator = try .init(arena, testing.io, &.{root});
    const c_code =
        \\static uint8_t a_b_c__3(uint8_t const a0) {
        \\}
        \\static uint8_t p_fake__4(uint8_t const a0) {
        \\}
    ;
    const search: Search = .{ .text = c_code, .defined = try by_path.definitions(arena, c_code), .locator = &locator, .cwd = root };
    var refusal: []const u8 = "";
    const found = try original_of(arena, search, .{ .proof = "proof_a", .path = "a_b.c", .replacement = "p_fake__4" }, &refusal);
    try testing.expectEqualStrings("a_b_c__3", found);
    const other: Request = .{ .proof = "proof_a", .path = "a.b_c", .replacement = "p_fake__4" };
    try testing.expectError(error.StubRefused, original_of(arena, search, other, &refusal));
    try testing.expectEqualStrings("proof proof_a stubs a.b_c, and the C has no function of that path. The C has these functions named b_c: " ++
        "a_b.c (a_b.zig:1). The C holds only the functions that a proof calls, and no inline function.", refusal);
}
