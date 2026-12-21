//! The marks of undefined bytes (decision 58). Each byte of a proof's memory has a mark in
//! CBMC's shadow memory: a field `sapo_undefined`, which the C of a proof with
//! `.undefined_reads` reads and writes. The `memset` of 0xaa that Zig writes for `undefined` sets
//! the marks. A store clears the marks of the bytes it writes, and a copy moves them. A read of a
//! scalar whose bytes hold a mark fails `[undefined]`. Marks cross a call and a return through
//! globals of the C, the holders: one for each type that a function returns, and one for each
//! type and position of a parameter.
//!
//! The rewrite writes each piece of this C inside `SAPO_UNDEFINED(...)`, a macro that is empty
//! unless the proof's run defines `SAPO_UNDEFINED_READS`. This file reads what the pieces need
//! from the C, and writes the pieces outside each function.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");
const fills = @import("fills.zig");
const undefined_types = @import("undefined_types.zig");
const undefined_literal = @import("undefined_literal.zig");

/// The macro around each piece of C that reads or writes a mark.
pub const macro = @import("c_text_marks.zig").marks_macro;
/// The macro that a run defines to check reads of undefined memory.
pub const define = "SAPO_UNDEFINED_READS";
/// The check name and the message of a read of undefined memory, in the report.
pub const check_name = "undefined";
pub const message = "a read of undefined memory";
/// The most bytes whose marks a copy of a length that the proof sets at run time moves one by
/// one, as the loop of a fill runs its passes (decision 53). A copy past it clears the marks of
/// its other bytes, so it can miss a read of undefined memory and gives no false failure.
pub const copy_max = fills.passes_max;
/// The functions of the prelude whose loops take a bound of their own, each with `copy_max`.
pub const looped_functions = [_]struct { name: []const u8, loops: u32 }{
    .{ .name = "sapo_undefined_copy_range", .loops = 2 },
    .{ .name = "sapo_undefined_from_mask", .loops = 1 },
};
/// The bounds of the loops of the prelude, as `--unwindset` takes them.
pub fn unwindset(arena: Allocator) Allocator.Error![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    for (looped_functions) |function| {
        for (0..function.loops) |index| try parts.append(arena, try std.fmt.allocPrint(arena, "{s}.{d}:{d}", .{ function.name, index, copy_max + 1 }));
    }
    return std.mem.join(arena, ",", parts.items);
}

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
/// global of a const type is left out: no store changes it, and its undefined parts are padding
/// that a read of the proof's own values does not reach.
fn global_of(arena: Allocator, line: []const u8) Allocator.Error!?Global {
    if (line.len == 0 or line[0] == ' ' or line[0] == '#' or !std.mem.endsWith(u8, line, ";")) return null;
    const equals = std.mem.indexOf(u8, line, " = ") orelse return null;
    var declaration = line[0..equals];
    if (std.mem.indexOfAny(u8, declaration, "()[") != null) return null;
    var start = declaration.len;
    while (start > 0 and c_reader.is_identifier_byte(declaration[start - 1])) start -= 1;
    if (start == 0 or start == declaration.len) return null;
    const name = declaration[start..];
    declaration = std.mem.trim(u8, declaration[0..start], " ");
    const type_name = try without_storage(arena, declaration);
    if (type_name.len == 0 or std.mem.endsWith(u8, type_name, "const") or std.mem.endsWith(u8, type_name, "*")) return null;
    const mask = try undefined_literal.mask(arena, line[equals + " = ".len .. line.len - 1]) orelse return null;
    if (mask.undefined_parts == 0) return null;
    return .{ .name = name, .type_name = type_name, .mask = mask };
}

/// The type of a global's `declaration`, without `static` and the attributes of zig.h, such as
/// `zig_threadlocal`.
fn without_storage(arena: Allocator, declaration: []const u8) Allocator.Error![]const u8 {
    var words = std.mem.splitScalar(u8, declaration, ' ');
    var type_words: std.ArrayList([]const u8) = .empty;
    while (words.next()) |word| {
        if (std.mem.eql(u8, word, "static") or std.mem.startsWith(u8, word, "zig_")) continue;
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

const field_text = "\"sapo_undefined\"";

const macros = [_][]const u8{
    "#define " ++ macro ++ "(...) __VA_ARGS__",
    "#define sapo_undefined_bytes(place) ((unsigned char (*)[sizeof(place)])&(place))",
    "#define sapo_undefined_marked(place) __CPROVER_get_field(sapo_undefined_bytes(place), " ++ field_text ++ ")",
    "#define sapo_undefined_check(place, description) __CPROVER_assert(!sapo_undefined_marked(place), description); " ++
        "__CPROVER_assume(!sapo_undefined_marked(place))",
    "#define sapo_undefined_set(place, value) sapo_undefined_set_bytes(&(place), sizeof(place), value)",
    "#define sapo_undefined_set_bytes(pointer, len, value) { if (!__CPROVER_DYNAMIC_OBJECT(pointer)) " ++
        "__CPROVER_set_field((unsigned char (*)[len])(pointer), " ++ field_text ++ ", value); }",
    "#define sapo_undefined_copy(target, source) { if (sapo_undefined_marked(source)) " ++
        "sapo_undefined_copy_range(&(target), &(source), sizeof(target)); else sapo_undefined_set(target, 0); }",
    "#define sapo_undefined_begin() __CPROVER_field_decl_local(" ++ field_text ++ ", (_Bool)0); " ++
        "__CPROVER_field_decl_global(" ++ field_text ++ ", (_Bool)0); sapo_undefined_globals()",
    "static void sapo_undefined_set_range(void *target, __CPROVER_size_t len, _Bool value);",
    "static void sapo_undefined_copy_range(void *target, void const *source, __CPROVER_size_t len);",
    "static void sapo_undefined_from_mask(void *target, void const *mask, __CPROVER_size_t len);",
    "static void sapo_undefined_globals(void);",
};

/// The C that goes at the end of the file: the bodies of the functions of the prelude.
pub fn bodies(arena: Allocator, program: *const Program) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(arena, "#ifdef " ++ define ++ "\n");
    try text.print(arena, prelude_bodies, .{copy_max});
    try text.appendSlice(arena, "static void sapo_undefined_globals(void) {\n");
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

/// The largest step of `sapo_undefined_set_range`. One pass of its steps writes the marks of each
/// length below twice this, 128 KiB. A larger step costs CBMC time on each call, though no step
/// runs: steps up to 2^20 bytes took 1 s on a range of 8 bytes, and steps up to 2^24 took 21 s.
pub const range_step_max = 1 << 16;

/// The steps of `sapo_undefined_set_range`: one for each power of two up to `range_step_max`, the
/// largest first. CBMC leaves out each step past the size of the object, when the size is a
/// constant. Each step writes the marks of a constant count of bytes, since CBMC 6.11.0 stops at
/// an invariant when `__CPROVER_set_field` writes through a pointer to an array of a length that
/// it computes. No loop goes over the chunks of an object: CBMC computes the size of an object
/// at an offset that the proof sets as no constant, so the loop would run its whole bound.
const set_range_steps = blk: {
    var text: []const u8 = "";
    var step = range_step_max;
    while (step >= 1) : (step /= 2) {
        text = text ++ std.fmt.comptimePrint(" if ({0d} <= size && left >= {0d}) {{{{ __CPROVER_set_field((unsigned char (*)[{0d}])to, \"sapo_undefined\", value); " ++
            "to += {0d}; left -= {0d}; }}}}\n", .{step});
    }
    break :blk text;
};

/// The bodies of the prelude, with `copy_max` as `{0d}`. A range of marks stops at the end of
/// its object. Memory from an allocator carries no marks: CBMC 6.11.0 stops at an invariant when
/// it writes marks through an array at an offset that the proof sets, in an object of a size that
/// the proof sets.
const prelude_bodies =
    \\static void sapo_undefined_set_range(void *target, __CPROVER_size_t len, _Bool value) {{
    \\ if (len == 0 || __CPROVER_DYNAMIC_OBJECT(target)) return;
    \\ unsigned char *to = target;
    \\ __CPROVER_size_t size = __CPROVER_OBJECT_SIZE(target);
    \\ __CPROVER_size_t room = size - __CPROVER_POINTER_OFFSET(target);
    \\ __CPROVER_size_t left = len < room ? len : room;
    \\
++ set_range_steps ++
    \\}}
    \\static void sapo_undefined_copy_range(void *target, void const *source, __CPROVER_size_t len) {{
    \\ if (len == 0 || __CPROVER_DYNAMIC_OBJECT(target)) return;
    \\ unsigned char *to = target;
    \\ unsigned char const *from = source;
    \\ __CPROVER_size_t moved = len < {0d} ? len : {0d};
    \\ if ((__CPROVER_size_t)to <= (__CPROVER_size_t)from) {{
    \\  for (__CPROVER_size_t index = 0; index < moved && index < __CPROVER_OBJECT_SIZE(from); index++)
    \\   __CPROVER_set_field(to + index, "sapo_undefined", __CPROVER_get_field(from + index, "sapo_undefined"));
    \\ }} else {{
    \\  for (__CPROVER_size_t count = 0; count < moved && count < __CPROVER_OBJECT_SIZE(from); count++)
    \\   __CPROVER_set_field(to + moved - 1 - count, "sapo_undefined", __CPROVER_get_field(from + moved - 1 - count, "sapo_undefined"));
    \\ }}
    \\ if (len > moved) sapo_undefined_set_range(to + moved, len - moved, 0);
    \\}}
    \\static void sapo_undefined_from_mask(void *target, void const *mask, __CPROVER_size_t len) {{
    \\ if (__CPROVER_DYNAMIC_OBJECT(target)) return;
    \\ unsigned char const *bytes = mask;
    \\ for (__CPROVER_size_t index = 0; index < len && index < {0d}; index++)
    \\  __CPROVER_set_field((unsigned char *)target + index, "sapo_undefined", bytes[index] != 0);
    \\ if (len > {0d}) sapo_undefined_set_range((unsigned char *)target + {0d}, len - {0d}, 0);
    \\}}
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
    try testing.expectEqual(2, program.globals.items.len);
    try testing.expectEqualStrings("state__214", program.globals.items[0].name);
    try testing.expectEqualStrings("uint32_t", program.globals.items[1].type_name);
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
    try testing.expect(std.mem.indexOf(u8, text, "len < 4096 ? len : 4096;") != null);
}
