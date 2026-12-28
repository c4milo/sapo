//! The undefined byte that a proof's run follows (decision 58). A run of CBMC picks one byte that
//! `undefined` writes, and follows it through each copy, or picks none. CBMC checks each choice, so
//! each undefined byte is followed by some run. The `memset` of 0xaa that Zig writes for `undefined`
//! can start one, a store over the byte drops it, and a read of a scalar that holds it fails
//! `[undefined]`. The byte crosses a call and a return through globals of the C, the holders: one
//! for each type that a function returns, and one for each type and position of a parameter.
//! In these files, a byte has a mark when the run follows it.
//!
//! The rewrite writes each piece of this C inside `SAPO_UNDEFINED(...)`, a macro that is empty
//! unless the proof's run defines `SAPO_UNDEFINED_READS`. This file reads what the pieces need
//! from the C, and writes the pieces outside each function.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");
const c_text_alignment = @import("c_text_alignment.zig");
const undefined_types = @import("undefined_types.zig");
const undefined_literal = @import("undefined_literal.zig");

/// The macro around each piece of C that reads or moves the undefined byte.
pub const macro = @import("c_text_marks.zig").marks_macro;
/// The macro that a run defines to check reads of undefined memory.
pub const define = "SAPO_UNDEFINED_READS";
/// The check name and the message of a read of undefined memory, in the report.
pub const check_name = "undefined";
pub const message = "a read of undefined memory";
/// The prefix of the exports of the markers of automatic proofs, which are no proofs.
const marker_prefix = "sapo_argument_";

/// A global whose initializer holds undefined parts, and the mask of the initializer.
pub const Global = struct {
    name: []const u8,
    type_name: []const u8,
    mask: undefined_literal.Mask,
};

/// What the pieces of C need from the whole C file.
pub const Program = struct {
    types: undefined_types.Types,
    /// The C type of each holder, by its key: `return <type>` or `<position> <type>`.
    holders: std.StringArrayHashMapUnmanaged([]const u8) = .empty,
    /// The key of the holder of the result of each function that the C defines, or null for a
    /// function whose result is no struct or union.
    defined: std.StringHashMapUnmanaged(?[]const u8) = .empty,
    /// The locals whose address each function takes.
    tracked: std.StringHashMapUnmanaged([]const []const u8) = .empty,
    /// The functions that an export of a proof names: each one starts a run of CBMC.
    entries: std.StringHashMapUnmanaged(void) = .empty,
    globals: std.ArrayList(Global) = .empty,

    /// The name of the holder of `key` in the C, or null when no function needs that holder.
    pub fn holder(program: *const Program, arena: Allocator, key: []const u8) Allocator.Error!?[]const u8 {
        const index = program.holders.getIndex(key) orelse return null;
        return try std.fmt.allocPrint(arena, "sapo_undefined_holder_{d}", .{index});
    }
};

/// The key of the holder of a result of `type_name`.
pub fn return_key(arena: Allocator, types: *const undefined_types.Types, type_name: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "return {s}", .{types.resolved(type_name)});
}

/// The key of the holder of the parameter at `position` of `type_name`.
pub fn parameter_key(arena: Allocator, types: *const undefined_types.Types, position: usize, type_name: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(arena, "{d} {s}", .{ position, types.resolved(type_name) });
}

/// Reads the types, the functions, the exports and the globals of `c_text`.
pub fn read(arena: Allocator, c_text: []const u8) Allocator.Error!Program {
    var program: Program = .{ .types = try undefined_types.read(arena, c_text) };
    var exported: std.StringHashMapUnmanaged(void) = .empty;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (export_of(line)) |name| try exported.put(arena, name, {});
        if (c_reader.function_name(line)) |name| {
            try read_function(arena, &program, &lines, line, name);
            if (exported.contains(name)) try program.entries.put(arena, name, {});
            continue;
        }
        if (try global_of(arena, line)) |global| try program.globals.append(arena, global);
    }
    return program;
}

/// The C name of a proof's export that `line` defines: `entry__3` for `#define entry__3
/// sapo_proof_a`, or null.
fn export_of(line: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, line, "#define ")) return null;
    const rest = line["#define ".len..];
    const space = std.mem.indexOfScalar(u8, rest, ' ') orelse return null;
    const target = rest[space + 1 ..];
    if (!std.mem.startsWith(u8, target, "sapo_") or std.mem.startsWith(u8, target, marker_prefix)) return null;
    return rest[0..space];
}

/// Reads the holders and the tracked locals of the function that `definition` starts, through
/// the `}` that ends it.
fn read_function(arena: Allocator, program: *Program, lines: *std.mem.SplitIterator(u8, .scalar), definition: []const u8, name: []const u8) Allocator.Error!void {
    const types = &program.types;
    const result = return_type(definition, name);
    var result_key: ?[]const u8 = null;
    if (is_aggregate(types, result)) {
        result_key = try return_key(arena, types, result);
        try program.holders.put(arena, result_key.?, result);
    }
    try program.defined.put(arena, name, result_key);
    const parameters = try c_reader.parameters(arena, .{ .name = name, .definition = definition, .lines = &.{} });
    for (parameters, 0..) |parameter, position| {
        if (!is_aggregate(types, parameter.type_name)) continue;
        try program.holders.put(arena, try parameter_key(arena, types, position, parameter.type_name), parameter.type_name);
    }
    var tracked: std.ArrayList([]const u8) = .empty;
    while (lines.next()) |line| {
        if (std.mem.eql(u8, line, "}")) break;
        try add_addresses(arena, &tracked, line);
    }
    try program.tracked.put(arena, name, tracked.items);
}

/// Adds each local whose address `line` takes, `t0` for `memset(&t0, ...)`, to `tracked`.
fn add_addresses(arena: Allocator, tracked: *std.ArrayList([]const u8), line: []const u8) Allocator.Error!void {
    var index: usize = 0;
    while (std.mem.indexOfScalarPos(u8, line, index, '&')) |at| {
        index = at + 1;
        var end = at + 1;
        while (end < line.len and c_reader.is_identifier_byte(line[end])) end += 1;
        const name = line[at + 1 .. end];
        if (!c_reader.is_local_name(name)) continue;
        for (tracked.items) |known| {
            if (std.mem.eql(u8, known, name)) break;
        } else try tracked.append(arena, name);
    }
}

/// Whether a value of `type_name` is a struct or a union.
pub fn is_aggregate(types: *const undefined_types.Types, type_name: []const u8) bool {
    if (std.mem.eql(u8, std.mem.trim(u8, type_name, " "), "void")) return false;
    return !types.is_scalar(type_name);
}

/// The type of the result of the function `name` that `definition` starts, without `static` and
/// the attributes of zig.h: `struct slice_u8_51` for `static zig_cold struct slice_u8_51 f__2(`.
fn return_type(definition: []const u8, name: []const u8) []const u8 {
    const at = std.mem.indexOf(u8, definition, name) orelse return "void";
    var rest = std.mem.trim(u8, definition[0..at], " ");
    while (true) {
        const space = std.mem.indexOfScalar(u8, rest, ' ') orelse break;
        const word = rest[0..space];
        if (!std.mem.eql(u8, word, "static") and !std.mem.eql(u8, word, "inline") and !std.mem.startsWith(u8, word, "zig_")) break;
        rest = std.mem.trimStart(u8, rest[space + 1 ..], " ");
    }
    return rest;
}

/// The global that `line` defines with an initializer that holds undefined parts, or null. A
/// pointer is left out, since a read of one takes no check.
fn global_of(arena: Allocator, line: []const u8) Allocator.Error!?Global {
    if (line.len == 0 or line[0] == ' ' or line[0] == '#' or !std.mem.endsWith(u8, line, ";")) return null;
    const equals = std.mem.indexOf(u8, line, " = ") orelse return null;
    var declaration = line[0..equals];
    var start = declaration.len;
    while (start > 0 and c_reader.is_identifier_byte(declaration[start - 1])) start -= 1;
    if (start == 0 or start == declaration.len) return null;
    const name = declaration[start..];
    declaration = std.mem.trim(u8, declaration[0..start], " ");
    const stored = try without_storage(arena, declaration);
    if (std.mem.indexOfAny(u8, stored, "()[") != null) return null;
    const type_name = if (std.mem.endsWith(u8, stored, " const")) stored[0 .. stored.len - " const".len] else stored;
    if (type_name.len == 0 or std.mem.endsWith(u8, std.mem.trimEnd(u8, type_name, " "), "*") or std.mem.endsWith(u8, type_name, "*const")) return null;
    const mask = try undefined_literal.mask(arena, line[equals + " = ".len .. line.len - 1]) orelse return null;
    if (mask.undefined_parts == 0) return null;
    return .{ .name = name, .type_name = type_name, .mask = mask };
}

/// The type of a global's `declaration`, without `static`, `zig_threadlocal` and the alignment.
fn without_storage(arena: Allocator, declaration: []const u8) Allocator.Error![]const u8 {
    var words = std.mem.splitScalar(u8, declaration, ' ');
    var type_words: std.ArrayList([]const u8) = .empty;
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "static") or std.mem.eql(u8, word, "zig_threadlocal") or c_text_alignment.starts_with_alignment(word)) continue;
        try type_words.append(arena, word);
    }
    return std.mem.join(arena, " ", type_words.items);
}

/// The C that goes before the first function: the macros, the declarations of the functions of
/// the prelude, and the holders.
pub fn declarations(arena: Allocator, program: *const Program) Allocator.Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    try lines.append(arena, "#ifdef " ++ define);
    try lines.appendSlice(arena, &macros);
    for (program.holders.values(), 0..) |type_name, index| {
        try lines.append(arena, try std.fmt.allocPrint(arena, "static {s} sapo_undefined_holder_{d};", .{ type_name, index }));
    }
    try lines.appendSlice(arena, &.{ "#else", "#define " ++ macro ++ "(...)", "#endif" });
    return lines.items;
}

/// The macros of the pieces, the undefined byte that the run follows, and the functions of the
/// prelude. A condition of `sapo_undefined_check_when` gives a length of 0, and no `if` or `&&`
/// around a call, since each branch doubles the paths of a proof with `.paths` (decision 55).
const macros = [_][]const u8{
    "#define " ++ macro ++ "(...) __VA_ARGS__",
    "#define sapo_undefined_check(place, description) sapo_undefined_check_when(1, place, description)",
    "#define sapo_undefined_check_when(condition, place, description) " ++
        "__CPROVER_assert(!sapo_undefined_holds(&(place), (condition) ? sizeof(place) : 0), description); " ++
        "sapo_undefined_set_range(&(place), (condition) ? sizeof(place) : 0, 0)",
    "#define sapo_undefined_set(place, value) sapo_undefined_set_range(&(place), sizeof(place), value)",
    "#define sapo_undefined_copy(target, source) sapo_undefined_copy_range(&(target), &(source), sizeof(target))",
    "static void const *sapo_undefined_object = 0;",
    "static __CPROVER_size_t sapo_undefined_offset;",
    "static __CPROVER_size_t sapo_undefined_chosen;",
    "static _Bool sapo_undefined_holds(void const *place, __CPROVER_size_t len);",
    "static void sapo_undefined_set_range(void const *target, __CPROVER_size_t len, _Bool value);",
    "static void sapo_undefined_copy_range(void const *target, void const *source, __CPROVER_size_t len);",
    "static void sapo_undefined_from_mask(void const *target, void const *mask, __CPROVER_size_t len);",
    "static void sapo_undefined_begin(void);",
};

/// The C that goes at the end of the file: the bodies of the functions of the prelude.
pub fn bodies(arena: Allocator, program: *const Program) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, "#ifdef " ++ define ++ "\n");
    try text.appendSlice(arena, prelude_bodies);
    try text.appendSlice(arena, "static void sapo_undefined_begin(void) {\n __CPROVER_size_t chosen;\n sapo_undefined_chosen = chosen;\n");
    for (program.globals.items) |global| {
        try text.appendSlice(arena, try mask_statement(arena, global.name, global.type_name, global.mask));
        try text.append(arena, '\n');
    }
    try text.appendSlice(arena, "}\n#endif\n");
    return text.items;
}

/// The C that gives `place` the marks of `mask`, the mask of a value of `type_name`.
pub fn mask_statement(arena: Allocator, place: []const u8, type_name: []const u8, mask: undefined_literal.Mask) Allocator.Error![]const u8 {
    if (mask.undefined_parts == 0) return std.fmt.allocPrint(arena, "sapo_undefined_set({s}, 0);", .{place});
    if (mask.defined_parts == 0) return std.fmt.allocPrint(arena, "sapo_undefined_set({s}, 1);", .{place});
    return std.fmt.allocPrint(arena, "{{ {s} const sapo_mask = {s}; sapo_undefined_from_mask(&({s}), &sapo_mask, sizeof({s})); }}", .{ type_name, mask.text, place, place });
}

/// The bodies of the prelude. A run follows one undefined byte: `sapo_undefined_object` points into
/// its object, and `sapo_undefined_offset` is its offset there. Each local with no value, such as
/// `start`, takes each value in CBMC:
///
/// - A statement that sets bytes to `undefined` can start to follow the one at
///   `sapo_undefined_chosen`, an offset that the run picks once.
/// - A store over the byte drops it, and so does a check that it fails.
/// - A copy of the byte follows the copy or stays with the source.
///
/// So no read is missed: a read of an undefined byte has one origin and one chain of copies, and
/// some choice follows it. No read fails falsely, since the byte that a run follows is undefined on
/// each path. No body holds a branch or a loop, so `.paths` checks no more paths and no copy has a
/// bound.
const prelude_bodies =
    \\static _Bool sapo_undefined_holds(void const *place, __CPROVER_size_t len) {
    \\ __CPROVER_size_t at = __CPROVER_POINTER_OFFSET(place);
    \\ return __CPROVER_same_object(sapo_undefined_object, place) && sapo_undefined_offset >= at && sapo_undefined_offset < at + len;
    \\}
    \\static void sapo_undefined_set_range(void const *target, __CPROVER_size_t len, _Bool value) {
    \\ _Bool start;
    \\ _Bool started = value && start && sapo_undefined_chosen < len;
    \\ _Bool dropped = !value && sapo_undefined_holds(target, len);
    \\ sapo_undefined_object = started ? target : dropped ? (void const *)0 : sapo_undefined_object;
    \\ sapo_undefined_offset = started ? __CPROVER_POINTER_OFFSET(target) + sapo_undefined_chosen : sapo_undefined_offset;
    \\}
    \\static void sapo_undefined_copy_range(void const *target, void const *source, __CPROVER_size_t len) {
    \\ _Bool follow;
    \\ _Bool held = sapo_undefined_holds(source, len);
    \\ _Bool dropped = sapo_undefined_holds(target, len);
    \\ _Bool followed = follow && held;
    \\ sapo_undefined_object = followed ? target : dropped ? (void const *)0 : sapo_undefined_object;
    \\ sapo_undefined_offset = followed ? sapo_undefined_offset - __CPROVER_POINTER_OFFSET(source) + __CPROVER_POINTER_OFFSET(target) : sapo_undefined_offset;
    \\}
    \\static void sapo_undefined_from_mask(void const *target, void const *mask, __CPROVER_size_t len) {
    \\ _Bool start;
    \\ __CPROVER_size_t index = sapo_undefined_chosen < len ? sapo_undefined_chosen : 0;
    \\ _Bool started = start && sapo_undefined_chosen < len && ((unsigned char const *)mask)[index] != 0;
    \\ _Bool dropped = sapo_undefined_holds(target, len);
    \\ sapo_undefined_object = started ? target : dropped ? (void const *)0 : sapo_undefined_object;
    \\ sapo_undefined_offset = started ? __CPROVER_POINTER_OFFSET(target) + index : sapo_undefined_offset;
    \\}
    \\
;

// Tests.

const testing = std.testing;

const sample =
    \\struct slice_u8_51 { /* []u8 */
    \\ uint8_t *ptr zig_nonstring;
    \\ size_t len;
    \\};
    \\struct State_177 { /* State */
    \\ uint8_t bytes[4];
    \\ uint8_t len;
    \\};
    \\#define entry__9 sapo_proof_a
    \\#define marker__2 sapo_argument_0
    \\static struct State_177 state__214;
    \\static struct State_177 state__214 = {{"\252\252\252\252"},UINT8_C(0)};
    \\static struct State_177 const fixed__215 = {{"\252\252\252\252"},UINT8_C(0)};
    \\static zig_threadlocal uint32_t stage__166 = UINT32_C(0xaaaaaaaa);
    \\static uint32_t count__167 = UINT32_C(3);
    \\static zig_align(64) struct zig_limits_Pair_9 limit__168 = {UINT32_C(0xaaaaaaaa),UINT8_C(1)};
    \\static zig_cold struct slice_u8_51 last__3(struct slice_u8_51 const a0, uint32_t const a1) {
    \\ uint32_t t0;
    \\ memset(&t0, 0xaa, sizeof(uint32_t));
    \\ t1 = (uint8_t *)&t0;
    \\ return a0;
    \\}
    \\void entry__9(void) {
    \\ return;
    \\}
    \\void marker__2(void) {
    \\}
;

test "read gives the holders of each struct result and parameter, the tracked locals and the entries" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const program = try read(arena, sample);
    try testing.expectEqual(2, program.holders.count());
    try testing.expectEqualStrings("struct slice_u8_51", program.holders.get("return struct slice_u8_51").?);
    try testing.expectEqualStrings("struct slice_u8_51", program.holders.get("0 struct slice_u8_51").?);
    try testing.expectEqualStrings("sapo_undefined_holder_1", (try program.holder(arena, "0 struct slice_u8_51")).?);
    try testing.expectEqual(null, try program.holder(arena, "1 uint32_t"));
    try testing.expectEqualStrings("return struct slice_u8_51", program.defined.get("last__3").?.?);
    try testing.expectEqual(null, program.defined.get("entry__9").?);
    try testing.expectEqual(1, program.tracked.get("last__3").?.len);
    try testing.expect(program.entries.contains("entry__9"));
    try testing.expect(!program.entries.contains("marker__2"));
    try testing.expectEqual(4, program.globals.items.len);
    try testing.expectEqualStrings("state__214", program.globals.items[0].name);
    try testing.expectEqualStrings("fixed__215", program.globals.items[1].name);
    try testing.expectEqualStrings("struct State_177", program.globals.items[1].type_name);
    try testing.expectEqualStrings("uint32_t", program.globals.items[2].type_name);
    try testing.expectEqualStrings("limit__168", program.globals.items[3].name);
    try testing.expectEqualStrings("struct zig_limits_Pair_9", program.globals.items[3].type_name);
}

test "the pieces outside each function declare each holder and give each global its marks" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const program = try read(arena, sample);
    const lines = try declarations(arena, &program);
    try testing.expectEqualStrings("#ifdef " ++ define, lines[0]);
    try testing.expectEqualStrings("static struct slice_u8_51 sapo_undefined_holder_1;", lines[lines.len - 4]);
    try testing.expectEqualStrings("#define " ++ macro ++ "(...)", lines[lines.len - 2]);
    const text = try bodies(arena, &program);
    try testing.expect(std.mem.indexOf(u8, text, "{ struct State_177 const sapo_mask = {{\"\\252\\252\\252\\252\"},0}; " ++
        "sapo_undefined_from_mask(&(state__214), &sapo_mask, sizeof(state__214)); }\n") != null);
    try testing.expect(std.mem.indexOf(u8, text, "sapo_undefined_set(stage__166, 1);\n") != null);
    // No body of the prelude holds a loop or a branch.
    try testing.expect(std.mem.indexOf(u8, text, "for (") == null);
    try testing.expect(std.mem.indexOf(u8, text, "while (") == null);
    try testing.expect(std.mem.indexOf(u8, text, "if (") == null);
    // CBMC chooses whether to follow each byte that a statement sets to undefined.
    try testing.expect(std.mem.indexOf(u8, text, "_Bool started = value && start && ") != null);
    try testing.expect(std.mem.indexOf(u8, text, "_Bool started = start && ") != null);
    try testing.expect(std.mem.indexOf(u8, text, "_Bool followed = follow && held;") != null);
}
