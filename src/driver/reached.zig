//! The functions of the C that one proof can call. The C of a proof file holds each function that
//! some proof of the file calls, so a generic function can have an instance there that this proof
//! never calls (decision 65).

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");

/// The names that a proof reaches.
pub const Names = std.StringHashMapUnmanaged(void);

/// Each name of the C backend that the exported function `entry` reaches: a function that it
/// calls, or a constant or variable that it reads, and each one that these name. A function counts
/// when the code takes its address, so the set can hold one that no run calls. It leaves out the
/// replacement of a stub, which only a macro of the proof names.
pub fn from(arena: Allocator, text: []const u8, entry: []const u8) Allocator.Error!Names {
    const nodes = try read(arena, text);
    var seen: Names = .empty;
    var pending: std.ArrayList([]const u8) = .empty;
    const start = internal_name(text, entry) orelse return seen;
    try seen.put(arena, start, {});
    try pending.append(arena, start);
    while (pending.pop()) |name| {
        var words: Words = .{ .text = nodes.get(name) orelse continue };
        while (words.next()) |word| {
            const known = nodes.getKey(word) orelse continue;
            if (seen.contains(known)) continue;
            try seen.put(arena, known, {});
            try pending.append(arena, known);
        }
    }
    return seen;
}

/// The name of each function, constant and variable that `text` defines, with its definition. The
/// C backend writes the start of each one at the left margin, a function up to a line `}`, and a
/// constant or a variable on one line.
fn read(arena: Allocator, text: []const u8) Allocator.Error!std.StringHashMapUnmanaged([]const u8) {
    var nodes: std.StringHashMapUnmanaged([]const u8) = .empty;
    var start: usize = 0;
    while (start < text.len) {
        const line_end = std.mem.indexOfScalarPos(u8, text, start, '\n') orelse text.len;
        const line = text[start..line_end];
        var end = line_end;
        if (defined_name(line)) |name| {
            if (std.mem.endsWith(u8, line, "{")) end = if (std.mem.indexOfPos(u8, text, line_end, "\n}\n")) |close| close + 2 else text.len;
            try nodes.put(arena, name, text[line_end - line.len .. end]);
        }
        start = end + 1;
    }
    return nodes;
}

/// The name that `line` starts to define, or null: `f__3` for `static void f__3(void) {`, and
/// `table__4` for `static struct S_2 const table__4 = {1,2};`.
fn defined_name(line: []const u8) ?[]const u8 {
    if (line.len == 0 or line[0] == ' ' or line[0] == '#') return null;
    if (std.mem.endsWith(u8, line, ") {")) return word_before(line, std.mem.indexOfScalar(u8, line, '(').?);
    const equals = std.mem.indexOf(u8, line, " = ") orelse return null;
    return word_before(line, equals);
}

/// The identifier that ends at `end`, or null.
fn word_before(line: []const u8, end: usize) ?[]const u8 {
    var begin = end;
    while (begin > 0 and c_text.is_identifier_byte(line[begin - 1])) begin -= 1;
    return if (begin == end) null else line[begin..end];
}

/// The name that the C backend gives the exported function `entry`, from the line
/// `#define <name> <entry>`.
fn internal_name(text: []const u8, entry: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "#define ")) continue;
        const rest = line["#define ".len..];
        const space = std.mem.indexOfScalar(u8, rest, ' ') orelse continue;
        if (std.mem.eql(u8, rest[space + 1 ..], entry)) return rest[0..space];
    }
    return null;
}

/// The identifiers of a text, in order.
const Words = struct {
    text: []const u8,
    index: usize = 0,

    fn next(words: *Words) ?[]const u8 {
        while (words.index < words.text.len and !c_text.is_identifier_byte(words.text[words.index])) words.index += 1;
        const begin = words.index;
        while (words.index < words.text.len and c_text.is_identifier_byte(words.text[words.index])) words.index += 1;
        return if (begin == words.index) null else words.text[begin..words.index];
    }
};

// Tests.

const testing = std.testing;

const sample =
    \\#define root_call__1 sapo_proof_a
    \\#define root_call__2 sapo_proof_b
    \\static uint8_t lines_map__anon_3__14(uint8_t const a0);
    \\static struct Table_9 const lines_table__20 = {&lines_far__16};
    \\void root_call__1(void) {
    \\ if (1) {
    \\  proofs_proof_a__3();
    \\ }
    \\}
    \\void root_call__2(void) {
    \\ lines_map__anon_5__15(3);
    \\}
    \\static void proofs_proof_a__3(void) {
    \\ t1 = lines_map__anon_3__14(3);
    \\ t2 = lines_table__20.f0;
    \\}
    \\static uint8_t lines_map__anon_3__14(uint8_t const a0) {
    \\ return lines_map__anon_3__14(a0);
    \\}
    \\static uint8_t lines_map__anon_5__15(uint8_t const a0) {
    \\ return a0;
    \\}
    \\static void lines_far__16(void) {
    \\}
;

test "from follows calls and the address of a function in a constant, for one proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const first = try from(arena, sample, "sapo_proof_a");
    for ([_][]const u8{ "proofs_proof_a__3", "lines_map__anon_3__14", "lines_table__20", "lines_far__16" }) |name| {
        try testing.expect(first.contains(name));
    }
    try testing.expect(!first.contains("lines_map__anon_5__15"));
    const second = try from(arena, sample, "sapo_proof_b");
    try testing.expect(second.contains("lines_map__anon_5__15"));
    try testing.expectEqual(2, second.count());
    try testing.expectEqual(0, (try from(arena, sample, "sapo_proof_c")).count());
}
