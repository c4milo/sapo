//! Stubs of extern functions (decision 52). The C holds an extern function as a declaration with no
//! body, so the rewrite has no body to add the jump of a stub to. For each original that the C
//! declares and does not define, the driver adds a definition that holds the jump alone, inside
//! `#ifdef <macro>`:
//!
//! ```c
//! #ifdef SAPO_STUB_c_fill
//! zig_extern signed int c_fill(uint32_t *a0) {
//!  return SAPO_STUB_c_fill(a0);
//! }
//! #endif
//! ```
//!
//! A proof with a stub of the function passes CBMC the macro, as for each stub. A proof with none
//! sees the declaration alone, and CBMC reports each call to the function as `[no-body]`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const stubs = @import("stubs.zig");
const c_reader = @import("c_text.zig");

/// The definitions of each function of `originals` that `c_text` declares and does not define.
/// Each one goes at the end of the C, after the declaration of each replacement.
pub fn definitions(arena: Allocator, c_text: []const u8, originals: []const []const u8) Allocator.Error![]const u8 {
    var defined: std.StringHashMapUnmanaged(void) = .empty;
    var declared: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (c_reader.function_name(line)) |name| {
            try defined.put(arena, name, {});
        } else if (declared_name(line)) |name| {
            try declared.put(arena, name, line);
        }
    }
    var text: std.ArrayList(u8) = .empty;
    for (originals) |original| {
        if (defined.contains(original)) continue;
        const declaration = declared.get(original) orelse continue;
        const head = declaration[0 .. declaration.len - ";".len];
        try text.print(arena, "#ifdef {s}{s}\n{s} {{\n{s}\n}}\n#endif\n", .{
            stubs.macro_prefix,
            original,
            head,
            try stubs.jump(arena, head, original),
        });
    }
    return text.items;
}

/// The name of the function that `line` declares with no body, as the C backend writes it at the
/// top of the C: `zig_extern signed int c_fill(uint32_t *a0);`. Null for each other line.
fn declared_name(line: []const u8) ?[]const u8 {
    if (line.len == 0 or !std.mem.endsWith(u8, line, ");")) return null;
    switch (line[0]) {
        ' ', '\t', '#', '/', '}', '{' => return null,
        else => {},
    }
    const open = std.mem.indexOfScalar(u8, line, '(') orelse return null;
    var start = open;
    while (start > 0 and (std.ascii.isAlphanumeric(line[start - 1]) or line[start - 1] == '_')) start -= 1;
    if (start == open or start == 0) return null;
    return line[start..open];
}

// Tests.

const testing = std.testing;

test "definitions gives an extern original a body with its jump, and leaves a defined one" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c_text =
        \\zig_extern signed int c_fill(uint32_t *a0);
        \\zig_extern void c_clear(void);
        \\static uint8_t lib_twice__3(uint8_t a0);
        \\static uint8_t lib_twice__3(uint8_t const a0) {
        \\ return a0;
        \\}
    ;
    const written = try definitions(arena, c_text, &.{ "c_fill", "lib_twice__3", "c_clear" });
    try testing.expectEqualStrings(
        \\#ifdef SAPO_STUB_c_fill
        \\zig_extern signed int c_fill(uint32_t *a0) {
        \\ return SAPO_STUB_c_fill(a0);
        \\}
        \\#endif
        \\#ifdef SAPO_STUB_c_clear
        \\zig_extern void c_clear(void) {
        \\ SAPO_STUB_c_clear(); return;
        \\}
        \\#endif
        \\
    , written);
}

test "declared_name reads a declaration, and no definition, call or variable" {
    try testing.expectEqualStrings("c_fill", declared_name("zig_extern signed int c_fill(uint32_t *a0);").?);
    try testing.expectEqual(null, declared_name("static uint8_t lib_twice__3(uint8_t const a0) {"));
    try testing.expectEqual(null, declared_name(" t0 = c_fill(&t1);"));
    try testing.expectEqual(null, declared_name("zig_extern void const *const sapo_stub_original_proof_a_0;"));
    try testing.expectEqual(null, declared_name("(void)f(a0);"));
}
