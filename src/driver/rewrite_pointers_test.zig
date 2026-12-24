//! Tests of what `rewrite` does to pointers: their order (decision 28) and their moves (decision 74).

const std = @import("std");
const Locator = @import("locate.zig").Locator;
const rewrite = @import("rewrite.zig").rewrite;
const testing = std.testing;

test "rewrite compares the addresses of the pointer parameters and locals of each function" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const c_text =
        \\static bool f__4(uint8_t *const a0 zig_nonstring, uint64_t const a1, uint8_t *const a2) {
        \\ uint8_t *t1 zig_nonstring;
        \\ uint64_t t2;
        \\ bool t3;
        \\ uint8_t *t4;
        \\ t3 = a0 < a2;
        \\ t3 = t1 >= t4;
        \\ t3 = a1 >= t2;
        \\ return t3;
        \\}
        \\static bool g__5(uint64_t const a0) {
        \\ uint64_t t1;
        \\ bool t3;
        \\ t3 = a0 >= t1;
        \\ return t3;
        \\}
    ;
    const output = try rewrite(arena, &locator, c_text, "out.c", .{});
    try testing.expectEqual(2, output.comparisons_rewritten);
    for ([_][]const u8{
        "\n t3 = (uintptr_t)a0 < (uintptr_t)a2;\n",
        "\n t3 = (uintptr_t)t1 >= (uintptr_t)t4;\n",
        "\n t3 = a1 >= t2;\n",
        "\n t3 = a0 >= t1;\n",
    }) |line| try testing.expect(std.mem.indexOf(u8, output.text, line) != null);
}

test "rewrite moves a pointer by bytes, and keeps the lines of the C" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const c_text =
        \\static void f__4(uint8_t *const a0) {
        \\ uint8_t *t1;
        \\ t1 = (uint8_t *)(((uintptr_t)a0) + ((uintptr_t)4ul*sizeof(uint8_t)));
        \\ (*t1) = 1;
        \\}
    ;
    const output = try rewrite(arena, &locator, c_text, "out.c", .{});
    const moved = "\n uint8_t *t1;\n t1 = (uint8_t *)(((uint8_t *)a0) + ((uintptr_t)4ul*sizeof(uint8_t)));\n (*t1) = 1;\n";
    try testing.expect(std.mem.indexOf(u8, output.text, moved) != null);
}
