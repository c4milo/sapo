//! The copies of a proof with `.copy_len_max` (decision 65). CBMC's `memcpy` copies through a new
//! array of the length of the copy, and a length that the proof leaves free makes that array cost
//! much more than its items. So each `@memcpy` and `@memmove` of a slice takes a piece before its
//! statement, under a macro that only such a proof defines:
//!
//! ```c
//! SAPO_COPY(<the checks> if (1) sapo_copy_slice_0(t1.ptr, t2, t1.len); else) if (t1.len != 0) memcpy(...);
//! ```
//!
//! `sapo_copy_slice_0` holds a statement for each of `.copy_len_max` items, which copies the item when the
//! length holds it. It holds no loop, so `.unwind` does not bound it. CBMC 6.11.0 also takes the
//! counter of a loop in a called function for memory that a loop with an invariant may not write.
//!
//! The checks are that of the length and those of CBMC's `memcpy`: the source is readable, the
//! target is writable, and the two do not overlap. Without the macro the piece is empty, so each
//! other proof runs the statement as the C backend wrote it. A copy whose length Zig knows when it
//! compiles keeps its `memcpy`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const memory_call = @import("memory_call.zig");
const copy_macro = @import("c_text_marks.zig").copy_macro;
const unwind_check = @import("report_check.zig").unwind_check;

/// The macro that a proof with `.copy_len_max` defines, with its value.
pub const len_macro = "SAPO_COPY_LEN_MAX";

/// What the report says of a copy of more items than the option allows. Its check is that of a
/// loop that runs past its bound.
pub const message = "a copy here can take more items than the proof's .copy_len_max allows";

/// A copy of a slice: the pointers to its items, the count of the items, and their C type.
const Copy = struct {
    /// Whether the source and the target can overlap, as in a `memmove`.
    overlaps: bool,
    target: []const u8,
    source: []const u8,
    len: []const u8,
    type_name: []const u8,
};

/// The C types of the items that the slices of a proof build copy. The index of a type names the
/// functions that copy it.
pub const Types = struct {
    names: std.ArrayList([]const u8) = .empty,

    /// The types of each copy of a slice in `c_text`.
    pub fn read(arena: Allocator, c_text: []const u8) Allocator.Error!Types {
        var types: Types = .{};
        var lines = std.mem.splitScalar(u8, c_text, '\n');
        while (lines.next()) |line| {
            const copy = copy_of(std.mem.trim(u8, line, " ")) orelse continue;
            if (types.index_of(copy.type_name) == null) try types.names.append(arena, copy.type_name);
        }
        return types;
    }

    fn index_of(types: *const Types, type_name: []const u8) ?usize {
        for (types.names.items, 0..) |name, index| {
            if (std.mem.eql(u8, name, type_name)) return index;
        }
        return null;
    }

    /// `statement` after the piece that copies in its place, or `statement` when it copies no
    /// slice. `column` is that of the Zig code, for the report.
    pub fn bounded(types: *const Types, arena: Allocator, statement: []const u8, column: u32) Allocator.Error![]const u8 {
        const copy = copy_of(statement) orelse return statement;
        const index = types.index_of(copy.type_name) orelse return statement;
        const name = if (copy.overlaps) move_name else copy_name;
        const checks = if (copy.overlaps) "sapo_move_check" else "sapo_copy_check";
        return std.fmt.allocPrint(arena, "{s}({s}({s}, {s}, {s}, sizeof({s}), \"{d}\"); if (1) {s}{d}({s}, {s}, {s}); else) {s}", .{
            copy_macro, checks, copy.target, copy.source, copy.len, copy.type_name, column,
            name,       index,  copy.target, copy.source, copy.len, statement,
        });
    }

    /// The C that goes before the first function: the macros, and the functions that copy.
    pub fn declarations(types: *const Types, arena: Allocator) Allocator.Error![]const []const u8 {
        var texts: std.ArrayList([]const u8) = .empty;
        try texts.appendSlice(arena, &.{
            "#ifdef " ++ len_macro,
            "#define " ++ copy_macro ++ "(...) __VA_ARGS__",
        });
        try texts.appendSlice(arena, &check_macros);
        try texts.appendSlice(arena, &item_macros);
        try append_items(arena, &texts);
        for (types.names.items, 0..) |name, index| {
            try texts.append(arena, try std.fmt.allocPrint(arena, "typedef __typeof__({s}) {s}{d};", .{ name, type_prefix, index }));
            for ([_][]const u8{ copy_name, move_name }) |function| {
                try texts.append(arena, try std.fmt.allocPrint(arena, "static void {s}{d}" ++ parameters ++ ";", .{ function, index }));
            }
        }
        try texts.appendSlice(arena, &.{ "#else", "#define " ++ copy_macro ++ "(...)", "#endif" });
        return texts.items;
    }

    /// The C that goes at the end of the file: the bodies of the functions that copy. A copy of
    /// items that can overlap reads each item before it writes one, so it copies twice.
    pub fn bodies(types: *const Types, arena: Allocator) Allocator.Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(arena, "#ifdef " ++ len_macro ++ "\n");
        for (0..types.names.items.len) |index| {
            try text.print(arena, "static void {s}{d}" ++ parameters ++ " {{ sapo_copy_items({s}{d}) }}\n", .{ copy_name, index, type_prefix, index });
            try text.print(arena, "static void {s}{d}" ++ parameters ++ " {{ {s}{d} held[" ++ len_macro ++ "]; {s}{d}(held, source, len); {s}{d}(target, held, len); }}\n", .{
                move_name, index, type_prefix, index, copy_name, index, copy_name, index,
            });
        }
        try text.appendSlice(arena, "#endif\n");
        return text.items;
    }
};

const copy_name = "sapo_copy_slice_";
const move_name = "sapo_move_slice_";
/// The name of a type of `Types` in the C of the functions that copy, with its index. A `typedef`
/// gives it, since the C name of a function pointer cannot take a `*` or a name after it.
const type_prefix = "sapo_copy_type_";
const parameters = "(void *target, void const *source, __CPROVER_size_t len)";
/// The statement that copies item `at`, in two forms. An `if` around the item gives the smaller
/// formula. In a proof with `.paths` it doubles the paths at each item, so there the function
/// returns after the last item.
const paths_macro = "SAPO_COPY_PATHS";
const item_macros = [_][]const u8{
    "#ifdef " ++ paths_macro,
    "#define sapo_copy_1(type, at) if ((at) >= len) return; ((type *)target)[at] = ((type const *)source)[at];",
    "#else",
    "#define sapo_copy_1(type, at) if ((at) < len) ((type *)target)[at] = ((type const *)source)[at];",
    "#endif",
};

/// The largest `.copy_len_max`: the library's `sapo.copy_len_limit`. It is a power of two.
const len_limit = 4096;

/// Adds the macro `sapo_copy_items(type)`: the statement of each item up to the limit of the proof,
/// from the first item to the last. The form of `.paths` needs that order. `sapo_copy_8(type, at)`
/// holds the statements of 8 items from `at`, and the preprocessor takes one such macro for each
/// bit of the limit, from the highest bit.
fn append_items(arena: Allocator, texts: *std.ArrayList([]const u8)) Allocator.Error!void {
    var count: u32 = 2;
    while (count <= len_limit) : (count *= 2) {
        const half = count / 2;
        try texts.append(arena, try std.fmt.allocPrint(arena, "#define sapo_copy_{d}(type, at) sapo_copy_{d}(type, at) sapo_copy_{d}(type, (at) + {d})", .{ count, half, half, half }));
    }
    var all: std.ArrayList(u8) = .empty;
    try all.appendSlice(arena, "#define sapo_copy_items(type)");
    count = len_limit;
    while (count > 0) : (count /= 2) {
        // The items before those of this bit are those of the bits above it.
        const above = 2 * len_limit - 2 * count;
        try texts.appendSlice(arena, &.{
            try std.fmt.allocPrint(arena, "#if " ++ len_macro ++ " & {d}", .{count}),
            try std.fmt.allocPrint(arena, "#define sapo_copy_bit_{d}(type) sapo_copy_{d}(type, " ++ len_macro ++ " & {d})", .{ count, count, above }),
            "#else",
            try std.fmt.allocPrint(arena, "#define sapo_copy_bit_{d}(type)", .{count}),
            "#endif",
        });
        try all.print(arena, " sapo_copy_bit_{d}(type)", .{count});
    }
    try texts.append(arena, all.items);
}

/// The checks of a copy, which stand at its Zig line. Each one is an assertion and an assumption,
/// so a copy that fails one adds no failure inside Sapo's C. A copy of no items checks
/// nothing of its pointers, as the `if` of the C backend has it. Those of the pointers have the name
/// and the messages of CBMC's own `memcpy` and `memmove`.
const check_macros = [_][]const u8{
    "#define sapo_copy_need(condition, description) __CPROVER_assert(condition, description); __CPROVER_assume(condition)",
    "#define sapo_copy_regions(target, source, len, size, place, name) " ++
        "sapo_copy_need((len) <= " ++ len_macro ++ ", \"" ++ unwind_check ++ "|\" place \"|" ++ message ++ "\"); " ++
        "sapo_copy_need((len) == 0 || __CPROVER_r_ok(source, (len) * (size)), \"" ++ region_check ++ "|\" place \"|\" name \" source region readable\"); " ++
        "sapo_copy_need((len) == 0 || __CPROVER_w_ok(target, (len) * (size)), \"" ++ region_check ++ "|\" place \"|\" name \" destination region writeable\")",
    "#define sapo_move_check(target, source, len, size, place) sapo_copy_regions(target, source, len, size, place, \"memmove\")",
    "#define sapo_copy_check(target, source, len, size, place) sapo_copy_regions(target, source, len, size, place, \"memcpy\"); " ++
        "sapo_copy_need((len) == 0 || !__CPROVER_same_object(target, source) || " ++
        "__CPROVER_POINTER_OFFSET(target) + (len) * (size) <= __CPROVER_POINTER_OFFSET(source) || " ++
        "__CPROVER_POINTER_OFFSET(source) + (len) * (size) <= __CPROVER_POINTER_OFFSET(target), \"" ++ region_check ++ "|\" place \"|memcpy src/dst overlap\")",
};
/// CBMC's class of the checks that a call of its `memcpy` makes.
pub const region_check = "precondition_instance";

/// Whether `function` is a C function that copies the items of a slice.
pub fn is_copy(function: []const u8) bool {
    return std.mem.startsWith(u8, function, copy_name) or std.mem.startsWith(u8, function, move_name);
}

/// The macros of a proof whose `.copy_len_max` is `len_max`, as `-D` takes them. `paths` is
/// whether CBMC checks each of its paths apart.
pub fn defines(arena: Allocator, len_max: u32, paths: bool) Allocator.Error![]const []const u8 {
    const bound = try std.fmt.allocPrint(arena, len_macro ++ "={d}", .{len_max});
    return arena.dupe([]const u8, if (paths) &.{ bound, paths_macro ++ "=1" } else &.{bound});
}

/// The copy of a slice that `statement` is, `if (t1.len != 0) memcpy(t1.ptr, t2, t1.len *
/// sizeof(uint8_t));`, or null. The C backend writes the `if` for a slice alone, so a copy with no
/// `if` has a length that Zig knows.
fn copy_of(statement: []const u8) ?Copy {
    if (!std.mem.startsWith(u8, statement, "if (")) return null;
    const call = memory_call.read(statement) orelse return null;
    if (call.kind == .set) return null;
    const size = " * sizeof(";
    const at = std.mem.lastIndexOf(u8, call.len, size) orelse return null;
    if (!std.mem.endsWith(u8, call.len, ")")) return null;
    return .{
        .overlaps = call.kind == .move,
        .target = call.target,
        .source = call.value,
        .len = call.len[0..at],
        .type_name = call.len[at + size.len .. call.len.len - 1],
    };
}

// Tests.

const testing = std.testing;
const c_text_marks = @import("c_text_marks.zig");

const sample =
    \\static void f__1(struct slice_u8_1 const a0) {
    \\ if (t1.len != 0) memcpy(t1.ptr, t2, t1.len * sizeof(uint8_t));
    \\ if (t3.len != 0) memmove(t3.ptr, t4.ptr, t3.len * sizeof(struct Pair_7));
    \\ if (t5.len != 0) memcpy(t5.ptr, t6, t5.len * sizeof(uint8_t));
    \\ memcpy(&t8, &t9, 16);
    \\ if (t1.len != 0) memset(t1.ptr, 0xaa, t1.len * sizeof(uint32_t));
    \\}
;

test "Types holds the type of each copy of a slice once" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const types = try Types.read(arena_state.allocator(), sample);
    try testing.expectEqual(2, types.names.items.len);
    try testing.expectEqualStrings("uint8_t", types.names.items[0]);
    try testing.expectEqualStrings("struct Pair_7", types.names.items[1]);
}

test "bounded puts its piece before a copy of a slice, and the readers of the line leave it out" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const types = try Types.read(arena, sample);
    const copy = "if (t1.len != 0) memcpy(t1.ptr, t2, t1.len * sizeof(uint8_t));";
    const written = try types.bounded(arena, copy, 9);
    try testing.expectEqualStrings("SAPO_COPY(sapo_copy_check(t1.ptr, t2, t1.len, sizeof(uint8_t), \"9\"); if (1) sapo_copy_slice_0(t1.ptr, t2, t1.len); else) " ++ copy, written);
    try testing.expectEqualStrings(copy, try c_text_marks.without_marks(arena, written));
    const move = "if (t3.len != 0) memmove(t3.ptr, t4.ptr, t3.len * sizeof(struct Pair_7));";
    try testing.expect(std.mem.indexOf(u8, try types.bounded(arena, move, 9), "(sapo_move_check(t3.ptr, t4.ptr, t3.len, sizeof(struct Pair_7), \"9\"); if (1) sapo_move_slice_1(t3.ptr, t4.ptr, t3.len);") != null);
    for ([_][]const u8{ "memcpy(&t8, &t9, 16);", "if (t1.len != 0) memset(t1.ptr, 0xaa, t1.len * sizeof(uint32_t));", "t1 = t2;" }) |other| {
        try testing.expectEqualStrings(other, try types.bounded(arena, other, 9));
    }
}

test "the declarations and the bodies hold one function of each kind for each type" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const types = try Types.read(arena, sample);
    const declared = try std.mem.join(arena, "\n", try types.declarations(arena));
    const defined = try types.bodies(arena);
    for ([_][]const u8{ "sapo_copy_slice_0", "sapo_move_slice_0", "sapo_copy_slice_1", "sapo_move_slice_1" }) |name| {
        try testing.expectEqual(1, std.mem.count(u8, declared, try std.mem.concat(arena, u8, &.{ "static void ", name, parameters, ";" })));
        try testing.expectEqual(1, std.mem.count(u8, defined, try std.mem.concat(arena, u8, &.{ "static void ", name, parameters, " {" })));
    }
    try testing.expect(std.mem.indexOf(u8, declared, "typedef __typeof__(struct Pair_7) sapo_copy_type_1;") != null);
    try testing.expect(std.mem.indexOf(u8, defined, "sapo_copy_type_1 held[SAPO_COPY_LEN_MAX];") != null);
    try testing.expect(std.mem.indexOf(u8, declared, "\n#define sapo_copy_items(type) sapo_copy_bit_4096(type) sapo_copy_bit_2048(type) ") != null);
    try testing.expect(is_copy("sapo_copy_slice_0") and is_copy("sapo_move_slice_12") and !is_copy("sapo_copy_len"));
    try testing.expectEqualStrings("SAPO_COPY_LEN_MAX=8", try std.mem.join(arena, " ", try defines(arena, 8, false)));
    try testing.expectEqualStrings("SAPO_COPY_LEN_MAX=8 SAPO_COPY_PATHS=1", try std.mem.join(arena, " ", try defines(arena, 8, true)));
}
