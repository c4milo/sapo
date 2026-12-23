//! Finds the C function that a path names (decisions 49 and 65). A proof names a function so when
//! no Zig expression of the proof can: a private function of another file, or an instance of a
//! generic function. The path is that of its file inside its module, with dots, then its containers
//! and its name. The C backend made the C name from it (design §3). A path that names no function
//! is refused, and so is one that names two instances of a generic function that the proof calls.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");
const locate = @import("locate.zig");
const manifest = @import("manifest.zig");
const reached = @import("reached.zig");
const report = @import("report.zig");

/// The most functions that a refusal names as functions the path may mean.
pub const candidates_max = 8;

/// The words before a C definition's result type that do not change its type: the storage class,
/// and the hint of a cold function (design §3).
const attribute_words = [_][]const u8{ "static", "zig_cold" };

/// A function that the C defines: its C name and its definition line.
pub const Definition = struct {
    name: []const u8,
    line: []const u8,
};

/// Each function that `text` defines with a name of the C backend, `<name>__<index>`. The C
/// backend writes a definition at the left margin, with its name, its parameters and `{` on one
/// line.
pub fn definitions(arena: Allocator, text: []const u8) Allocator.Error![]const Definition {
    var found: std.ArrayList(Definition) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const name = definition_name(line) orelse continue;
        try found.append(arena, .{ .name = name, .line = line });
    }
    return found.items;
}

/// The name that `line` defines, or null when it defines no function of the C backend.
fn definition_name(line: []const u8) ?[]const u8 {
    if (line.len == 0 or line[0] == ' ' or line[0] == '#') return null;
    if (!std.mem.endsWith(u8, line, ") {")) return null;
    const open = std.mem.indexOfScalar(u8, line, '(') orelse return null;
    var begin = open;
    while (begin > 0 and c_text.is_identifier_byte(line[begin - 1])) begin -= 1;
    const name = line[begin..open];
    if (locate.strip_index(name).len == name.len) return null;
    return name;
}

/// Where the driver looks for a function: the C, the functions that it defines, the locator of their
/// Zig functions, and the directory that shortens each path of a refusal.
pub const Search = struct {
    text: []const u8,
    defined: []const Definition,
    locator: *locate.Locator,
    cwd: []const u8 = "",
};

/// What a proof does with the function of a path.
pub const Use = enum {
    stub,
    loop_invariant,
    contract,

    fn verb(use: Use) []const u8 {
        return switch (use) {
            .stub => "stubs",
            .loop_invariant => "gives a loop invariant to",
            .contract => "checks the contract of",
        };
    }

    fn caller(use: Use) []const u8 {
        return switch (use) {
            .stub => "stub_private",
            .loop_invariant => "loop_invariant_private",
            .contract => "sapo.Contract",
        };
    }
};

/// The path that a proof gives, and what the proof does with its function.
pub const Request = struct {
    proof: []const u8,
    use: Use,
    path: []const u8,
    /// The C types of the function, for a contract, whose proof may not reach the function.
    types: []const u8 = "",
};

/// The function that `request.path` names. When the C holds several, it is the one that the proof
/// reaches, or for a contract the one with its C types. On a refusal it sets `refusal` and gives
/// null.
pub fn function_of(arena: Allocator, search: Search, request: Request, refusal: *[]const u8) Allocator.Error!?Definition {
    const all = try matching(arena, search.defined, search.locator, request.path);
    const matches = if (all.len < 2) all else switch (request.use) {
        .stub, .loop_invariant => try reached_of(arena, search.text, request.proof, all),
        .contract => try typed(arena, request.types, all),
    };
    if (matches.len == 1) return matches[0];
    refusal.* = if (matches.len == 0) try refuse_none(arena, search, request) else try refuse_many(arena, matches, request);
    return null;
}

/// The definitions of `all` that `proof` reaches, or `all` when it reaches none of them.
fn reached_of(arena: Allocator, text: []const u8, proof: []const u8, all: []const Definition) Allocator.Error![]const Definition {
    const names = try reached.from(arena, text, try std.mem.concat(arena, u8, &.{ "sapo_", proof }));
    var found: std.ArrayList(Definition) = .empty;
    for (all) |definition| {
        if (names.contains(definition.name)) try found.append(arena, definition);
    }
    return if (found.items.len == 0) all else found.items;
}

/// The definitions of `all` whose C types are `types`, or `all` when none has them.
fn typed(arena: Allocator, types: []const u8, all: []const Definition) Allocator.Error![]const Definition {
    var found: std.ArrayList(Definition) = .empty;
    for (all) |definition| {
        if (std.mem.eql(u8, try prototype(arena, definition), types)) try found.append(arena, definition);
    }
    return if (found.items.len == 0) all else found.items;
}

/// The loop invariants of `proof`, each one whose loop is in a function of a path with the C name
/// of that function. On a refusal it sets `refusal` and gives null.
pub fn invariants_of(arena: Allocator, search: Search, proof: manifest.Proof, refusal: *[]const u8) Allocator.Error!?[]const manifest.LoopInvariant {
    const invariants = try arena.dupe(manifest.LoopInvariant, proof.loop_invariants);
    for (invariants) |*invariant| {
        if (invariant.path.len == 0) continue;
        const request: Request = .{ .proof = proof.name, .use = .loop_invariant, .path = invariant.path };
        const function = try function_of(arena, search, request, refusal) orelse return null;
        invariant.function = function.name;
    }
    return invariants;
}

/// The definitions whose C name the C backend made from `path`. When the locator finds the Zig
/// function of one, its path must be `path` too: the C name writes each `.` as `_`, so two paths
/// can give one C name.
fn matching(arena: Allocator, defined: []const Definition, locator: *locate.Locator, path: []const u8) ![]const Definition {
    const ident = try locate.c_ident(arena, path);
    var found: std.ArrayList(Definition) = .empty;
    for (defined) |definition| {
        if (!std.mem.eql(u8, locate.strip_generic(locate.strip_index(definition.name)), ident)) continue;
        if (try locator.of_c_name(definition.name)) |function| {
            if (!std.mem.eql(u8, function.qualified, path)) continue;
        }
        try found.append(arena, definition);
    }
    return found.items;
}

pub fn find(defined: []const Definition, name: []const u8) ?Definition {
    for (defined) |definition| {
        if (std.mem.eql(u8, definition.name, name)) return definition;
    }
    return null;
}

/// The refusal of a path that names no C function. It names the functions of the C whose name is
/// the path's last part, by their paths.
fn refuse_none(arena: Allocator, search: Search, request: Request) ![]const u8 {
    const last = request.path[(std.mem.lastIndexOfScalar(u8, request.path, '.') orelse 0) + 1 ..];
    const suffix = try std.fmt.allocPrint(arena, "_{s}", .{try locate.c_ident(arena, last)});
    var names: std.ArrayList([]const u8) = .empty;
    var count: usize = 0;
    for (search.defined) |definition| {
        if (!std.mem.endsWith(u8, locate.strip_generic(locate.strip_index(definition.name)), suffix)) continue;
        const name = try candidate_name(arena, search, definition.name);
        if (contains(names.items, name)) continue;
        count += 1;
        if (names.items.len < candidates_max) try names.append(arena, name);
    }
    const head = try std.fmt.allocPrint(arena, "proof {s} {s} {s}, and the C has no function of that path", .{ request.proof, request.use.verb(), request.path });
    const tail = "The C holds only the functions that a proof calls, and no inline function.";
    if (count == 0) return std.fmt.allocPrint(arena, "{s}, nor one named {s}. {s}", .{ head, last, tail });
    const more = if (count > names.items.len) try std.fmt.allocPrint(arena, ", and {d} more", .{count - names.items.len}) else "";
    const list = try std.mem.join(arena, ", ", names.items);
    return std.fmt.allocPrint(arena, "{s}. The C has these functions named {s}: {s}{s}. {s}", .{ head, last, list, more, tail });
}

/// A candidate's path and its place, or its C name when the locator does not find it.
fn candidate_name(arena: Allocator, search: Search, name: []const u8) ![]const u8 {
    const function = try search.locator.of_c_name(name) orelse return name;
    return std.fmt.allocPrint(arena, "{s} ({s}:{d})", .{ function.qualified, report.shortened(search.cwd, function.path), function.decl_line });
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |each| {
        if (std.mem.eql(u8, each, name)) return true;
    }
    return false;
}

/// The refusal of a path that names more than one C function: the instances of a generic function.
fn refuse_many(arena: Allocator, matches: []const Definition, request: Request) ![]const u8 {
    var names: std.ArrayList([]const u8) = .empty;
    for (matches[0..@min(matches.len, candidates_max)]) |match| try names.append(arena, match.name);
    const list = try std.mem.join(arena, ", ", names.items);
    const scope = if (request.use == .contract) "of its types in the file" else "in the proof";
    return std.fmt.allocPrint(arena, "proof {s} {s} {s}, which names {d} functions of the C: {s}. " ++
        "{s} takes a function with one instance {s}, and the C defines a generic function once for each instance", .{
        request.proof, request.use.verb(), request.path, matches.len, list, request.use.caller(), scope,
    });
}

/// The C types of a definition, as `<result> (<parameter>, <parameter>)`, without the words of
/// `attribute_words`.
pub fn prototype(arena: Allocator, definition: Definition) Allocator.Error![]const u8 {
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
    \\#define root_call__1 sapo_proof_a
    \\#define root_call__2 sapo_proof_both
    \\void root_call__1(void) {
    \\ lines_map__anon_5__15(3);
    \\}
    \\void root_call__2(void) {
    \\ lines_map__anon_5__15(lines_map__anon_3__14(3));
    \\}
;

test "definitions lists each function of the C backend once, and no prototype or other name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const defined = try definitions(arena_state.allocator(), sample_c);
    try testing.expectEqual(6, defined.len);
    try testing.expectEqualStrings("lines_count__12", defined[0].name);
    try testing.expectEqualStrings("proof_bounded__40", defined[1].name);
    try testing.expectEqualStrings("lines_map__anon_5__15", defined[3].name);
}

test "function_of takes the instance of a generic function that the proof calls" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: locate.Locator = .{ .arena = arena, .io = testing.io };
    const search: Search = .{ .text = sample_c, .defined = try definitions(arena, sample_c), .locator = &locator };
    var refusal: []const u8 = "";
    const one = (try function_of(arena, search, .{ .proof = "proof_a", .use = .loop_invariant, .path = "lines.map" }, &refusal)).?;
    try testing.expectEqualStrings("lines_map__anon_5__15", one.name);
    // A proof that calls both, and one that reaches neither, leave the choice open.
    for ([_][]const u8{ "proof_both", "proof_other" }) |proof| {
        try testing.expectEqual(null, try function_of(arena, search, .{ .proof = proof, .use = .loop_invariant, .path = "lines.map" }, &refusal));
        const expected = try std.fmt.allocPrint(arena, "proof {s} gives a loop invariant to lines.map, which names 2 functions of the C: lines_map__anon_3__14, lines_map__anon_5__15. " ++
            "loop_invariant_private takes a function with one instance in the proof, and the C defines a generic function once for each instance", .{proof});
        try testing.expectEqualStrings(expected, refusal);
    }
}

test "invariants_of gives the C name of the function of each path, and leaves the others" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: locate.Locator = .{ .arena = arena, .io = testing.io };
    const search: Search = .{ .text = sample_c, .defined = try definitions(arena, sample_c), .locator = &locator };
    const plain: manifest.LoopInvariant = .{ .loop = 0, .values = &.{}, .modifies = &.{} };
    var named = plain;
    named.path = "lines.count";
    var refusal: []const u8 = "";
    const proof: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .loop_invariants = &.{ plain, named } };
    const invariants = (try invariants_of(arena, search, proof, &refusal)).?;
    try testing.expectEqualStrings("", invariants[0].function);
    try testing.expectEqualStrings("lines_count__12", invariants[1].function);
    named.path = "lines.gone";
    const missing: manifest.Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false, .loop_invariants = &.{named} };
    try testing.expectEqual(null, try invariants_of(arena, search, missing, &refusal));
    try testing.expect(std.mem.startsWith(u8, refusal, "proof proof_a gives a loop invariant to lines.gone, and the C has no function of that path"));
}

test "function_of takes the path of a file under each root that holds it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.createDirPath(testing.io, "src");
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "src/lines.zig", .data = "fn count(value: u8) u8 {\n    return value;\n}\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const inner = try std.fs.path.join(arena, &.{ root, "src" });
    var refusal: []const u8 = "";
    for ([_][]const []const u8{ &.{ root, inner }, &.{ inner, root } }) |roots| {
        var locator: locate.Locator = try .init(arena, testing.io, roots);
        for ([_][2][]const u8{ .{ "src.lines.count", "src_lines_count__7" }, .{ "lines.count", "lines_count__7" } }) |case| {
            const text = try std.fmt.allocPrint(arena, "static uint8_t {s}(uint8_t const a0) {{\n}}\n", .{case[1]});
            const search: Search = .{ .text = text, .defined = try definitions(arena, text), .locator = &locator };
            const found = (try function_of(arena, search, .{ .proof = "proof_a", .use = .stub, .path = case[0] }, &refusal)).?;
            try testing.expectEqualStrings(case[1], found.name);
        }
    }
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
