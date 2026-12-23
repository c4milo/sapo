//! Gives a function that a module exports as `memset`, `memcpy` or `memmove` a name of its own in
//! the C (decision 68). The C backend calls these three for a `@memset`, a `@memcpy` and a
//! `@memmove`, and zig.h declares them. It writes the module's function so:
//!
//! ```c
//! #define codec_fill__2252 memset
//! zig_extern uint8_t *memset(uint8_t *a0 zig_nonstring, signed int a1, uintptr_t a2);
//! ```
//!
//! CBMC stops at that second declaration of `memset`, whose types differ. Without the `#define`, the
//! function is `codec_fill__2252` for CBMC, as it is for each call by its Zig name. Each `@memset`
//! then takes CBMC's model.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");

/// The functions of C's library that the C backend calls itself.
const names = [_][]const u8{ "memset", "memcpy", "memmove" };

const define = "#define ";
const declaration = "zig_extern ";
/// What declares a second name of a function: `zig_export("<its first name>", "<the second one>")`.
const second_name = ") zig_export(\"";

/// The name of the module's function that is exported as each of `names`, or null.
const Own = [names.len]?[]const u8;

/// `c_text` with each such function under its own name. A line that goes becomes an empty line, so
/// each other line keeps its number.
pub fn renamed(arena: Allocator, c_text: []const u8) Allocator.Error![]const u8 {
    var own: Own = @splat(null);
    var text: std.ArrayList(u8) = try .initCapacity(arena, c_text.len);
    var input = std.mem.splitScalar(u8, c_text, '\n');
    try text.appendSlice(arena, try line_of(arena, input.first(), &own));
    while (input.next()) |line| {
        try text.append(arena, '\n');
        try text.appendSlice(arena, try line_of(arena, line, &own));
    }
    return text.items;
}

/// The line that takes the place of `line`: an empty one for the `#define` of such a function, and
/// for a declaration that zig.h holds already.
fn line_of(arena: Allocator, line: []const u8, own: *Own) Allocator.Error![]const u8 {
    if (std.mem.startsWith(u8, line, define)) {
        const space = std.mem.lastIndexOfScalar(u8, line, ' ').?;
        const index = index_of(line[space + 1 ..]) orelse return line;
        own[index] = line[define.len..space];
        return "";
    }
    if (!std.mem.startsWith(u8, line, declaration)) return line;
    const open = std.mem.indexOfScalar(u8, line, '(') orelse return line;
    var start = open;
    while (c_reader.is_identifier_byte(line[start - 1])) start -= 1;
    if (std.mem.indexOf(u8, line, second_name)) |at| return second_name_of(arena, line, line[start..open], at + second_name.len, own);
    const index = index_of(line[start..open]) orelse return line;
    const name = own[index] orelse return "";
    return std.mem.concat(arena, u8, &.{ line[0..start], name, line[open..] });
}

/// The line that declares `name` as a second name of a function. CBMC then calls the function by its
/// first name, which starts at `first`. So a function under its own name has that name there too.
fn second_name_of(arena: Allocator, line: []const u8, name: []const u8, first: usize, own: *const Own) Allocator.Error![]const u8 {
    if (index_of(name) != null) return "";
    const end = std.mem.indexOfScalarPos(u8, line, first, '"') orelse return line;
    const index = index_of(line[first..end]) orelse return line;
    return std.mem.concat(arena, u8, &.{ line[0..first], own[index] orelse return line, line[end..] });
}

fn index_of(name: []const u8) ?usize {
    for (names, 0..) |one, index| {
        if (std.mem.eql(u8, name, one)) return index;
    }
    return null;
}

const testing = std.testing;

fn expect_renamed(expected: []const u8, c_text: []const u8) !void {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(expected, try renamed(arena_state.allocator(), c_text));
}

test "renamed gives an exported memset, memcpy and memmove the names of their functions" {
    try expect_renamed(
        \\#include "zig.h"
        \\
        \\zig_extern uint8_t *p_fill__1(uint8_t *a0 zig_nonstring, signed int a1, uintptr_t a2);
        \\
        \\zig_extern zig_weak_linkage_fn uint8_t *p_copy__2(uint8_t *a0, uint8_t const *a1, uintptr_t a2);
        \\
        \\zig_extern uint8_t *p_move__3(uint8_t *a0, uint8_t const *a1, uintptr_t a2);
        \\uint8_t *p_fill__1(uint8_t *const a0 zig_nonstring, signed int const a1, uintptr_t const a2) {
        \\ memset(&t0, 0xaa, sizeof(uint32_t));
        \\ memcpy(&t0, &t1, 4);
        \\}
        \\
    ,
        \\#include "zig.h"
        \\#define p_fill__1 memset
        \\zig_extern uint8_t *memset(uint8_t *a0 zig_nonstring, signed int a1, uintptr_t a2);
        \\#define p_copy__2 memcpy
        \\zig_extern zig_weak_linkage_fn uint8_t *memcpy(uint8_t *a0, uint8_t const *a1, uintptr_t a2);
        \\#define p_move__3 memmove
        \\zig_extern uint8_t *memmove(uint8_t *a0, uint8_t const *a1, uintptr_t a2);
        \\uint8_t *p_fill__1(uint8_t *const a0 zig_nonstring, signed int const a1, uintptr_t const a2) {
        \\ memset(&t0, 0xaa, sizeof(uint32_t));
        \\ memcpy(&t0, &t1, 4);
        \\}
        \\
    );
}

test "renamed keeps each other name, and each other line" {
    const other =
        \\
        \\#define p_run__1 sapo_proof_run
        \\zig_extern void sapo_proof_run(void);
        \\#define p_fill__2 codec_memset
        \\zig_extern uint8_t *codec_memset(uint8_t *a0, signed int a1, uintptr_t a2);
        \\zig_extern uint8_t *other_memset(uint8_t *a0, signed int a1, uintptr_t a2) zig_export("codec_memset", "other_memset");
        \\zig_extern uint32_t const table;
        \\static uint8_t *memset_words(uint8_t *a0);
    ;
    try expect_renamed(other, other);
}

test "renamed leaves out a declaration of memset that zig.h holds already" {
    // `fill` has `zero` for its first name, and `memset` for a second one.
    try expect_renamed(
        \\#define p_fill__1 zero
        \\zig_extern uint8_t *zero(uint8_t *a0, signed int a1, uintptr_t a2);
        \\
        \\
    ,
        \\#define p_fill__1 zero
        \\zig_extern uint8_t *zero(uint8_t *a0, signed int a1, uintptr_t a2);
        \\zig_extern uint8_t *memset(uint8_t *a0, signed int a1, uintptr_t a2) zig_export("zero", "memset");
        \\zig_extern uint8_t *memcpy(uint8_t *a0, uint8_t const *a1, uintptr_t a2);
    );
}

test "renamed gives a second name of an exported memset the function's own name" {
    try expect_renamed(
        \\
        \\zig_extern uint8_t *p_fill__1(uint8_t *a0, signed int a1, uintptr_t a2);
        \\zig_extern uint8_t *zero(uint8_t *a0, signed int a1, uintptr_t a2) zig_export("p_fill__1", "zero");
    ,
        \\#define p_fill__1 memset
        \\zig_extern uint8_t *memset(uint8_t *a0, signed int a1, uintptr_t a2);
        \\zig_extern uint8_t *zero(uint8_t *a0, signed int a1, uintptr_t a2) zig_export("memset", "zero");
    );
}
