//! Maps each line of a C function back to a line of Zig (decision 5).
//!
//! The C backend writes `/* file:<line>:<column> */` before a statement. The line counts from the
//! declaration of the function that holds the statement, and an inline block holds the statements
//! of another function: `/* inline:<name> */` starts it, and no comment ends it. The C backend
//! ends each block that returns with its label, `zig_block_<id>:;`, and gives the ids in the order
//! the blocks start. So the mapper takes an inline block's id to be one past the largest id the
//! function named before the block, and ends the block at its label. A statement that does not fit
//! the inline function also ends it: its line must be inside the function, and a token of the
//! function must start at its column.

const std = @import("std");
const Function = @import("locate.zig").Function;

/// The deepest nesting of inline blocks that the mapper follows.
pub const frames_max = 64;

/// A place in Zig source: a file, a line and a column, each line and column counted from 1.
pub const Position = struct {
    path: []const u8,
    line: u32,
    column: u32,

    pub fn eql(a: Position, b: Position) bool {
        return a.line == b.line and a.column == b.column and std.mem.eql(u8, a.path, b.path);
    }
};

const Frame = struct {
    /// The function whose statements the frame holds, or null where the locator found none.
    function: ?Function,
    /// A frame of a Sapo helper, such as `sapo.assert`: its statements keep the position of the
    /// call, so a check reports where the proof calls it.
    transparent: bool,
    /// The id the C backend gave the inline block, as the mapper takes it.
    block_id: u32,
    /// The position before the block started.
    call_site: ?Position,
};

/// The prefixes of the fully qualified names of the inline functions of Sapo's library whose
/// statements keep the position of their call: those of `sapo.zig`, and those of
/// `sapo_composite.zig`, where `sapo.any` makes a composite input (decision 46), and those of
/// `sapo_quantifier.zig` (decision 59).
const transparent_prefixes = [_][]const u8{ "sapo.", "sapo_composite.", "sapo_quantifier." };

/// Whether the inline function named `fqn` is a Sapo helper, whose frame is transparent.
pub fn is_transparent(fqn: []const u8) bool {
    for (transparent_prefixes) |prefix| {
        if (std.mem.startsWith(u8, fqn, prefix)) return true;
    }
    return false;
}

pub const Mapper = struct {
    frames: [frames_max]Frame = undefined,
    frames_len: usize = 0,
    current: ?Position = null,
    /// One past the largest block id the function named so far.
    block_id_next: u32 = 0,

    /// Starts a C function that the locator mapped to `function`, or to nothing.
    pub fn begin(mapper: *Mapper, function: ?Function) void {
        mapper.frames[0] = .{ .function = function, .transparent = false, .block_id = 0, .call_site = null };
        mapper.frames_len = 1;
        mapper.block_id_next = 0;
        mapper.current = if (function) |known| .{ .path = known.path, .line = known.decl_line, .column = 1 } else null;
    }

    /// Where the C line now being read is in Zig, or null where the mapper does not know.
    pub fn position(mapper: *const Mapper) ?Position {
        return mapper.current;
    }

    /// Reads `/* file:<relative_line>:<column> */`.
    pub fn statement(mapper: *Mapper, relative_line: u32, column: u32) void {
        while (mapper.frames_len > 1) {
            const top = mapper.frames[mapper.frames_len - 1];
            const function = top.function orelse return;
            if (function.fits(function.absolute_line(relative_line), column)) break;
            mapper.pop();
        }
        const top = mapper.frames[mapper.frames_len - 1];
        if (top.transparent) return;
        const function = top.function orelse return;
        mapper.current = .{ .path = function.path, .line = function.absolute_line(relative_line), .column = column };
    }

    /// Reads `/* inline:<name> */`, where `function` is what the locator found for the name.
    pub fn inline_block(mapper: *Mapper, function: ?Function, transparent: bool) void {
        if (mapper.frames_len == frames_max) return;
        mapper.frames[mapper.frames_len] = .{
            .function = function,
            .transparent = transparent,
            .block_id = mapper.block_id_next,
            .call_site = mapper.current,
        };
        mapper.frames_len += 1;
        mapper.block_id_next += 1;
    }

    /// Reads `goto zig_block_<id>;`.
    pub fn goto_block(mapper: *Mapper, id: u32) void {
        mapper.block_id_next = @max(mapper.block_id_next, id + 1);
    }

    /// Reads `zig_block_<id>:;`. The label of an inline block ends it. A label with a smaller id
    /// ends a block too: it belongs to a block that holds an inline block that never returns.
    pub fn label(mapper: *Mapper, id: u32) void {
        mapper.goto_block(id);
        while (mapper.frames_len > 1) {
            const top = mapper.frames[mapper.frames_len - 1];
            if (id > top.block_id) break;
            mapper.pop();
            if (id == top.block_id) break;
        }
    }

    fn pop(mapper: *Mapper) void {
        const top = mapper.frames[mapper.frames_len - 1];
        mapper.frames_len -= 1;
        if (!top.transparent) mapper.current = top.call_site;
    }
};

// Tests.

const testing = std.testing;
const Locator = @import("locate.zig").Locator;

const fixture =
    \\pub fn multi(
    \\    a: u32,
    \\    b: u32,
    \\) u32 {
    \\    const c = a +% b;
    \\    return c *% 3;
    \\}
    \\
    \\inline fn twice(v: u32) u32 {
    \\    const w = v +% 1;
    \\    return w *% 2;
    \\}
    \\
    \\export fn entry(x: u32) u32 {
    \\    const y = multi(x, 2);
    \\    return twice(y) +% 7;
    \\}
    \\
;

fn fixture_locator(arena: std.mem.Allocator, tmp: *testing.TmpDir) !Locator {
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "lines.zig", .data = fixture });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    return .init(arena, testing.io, &.{root});
}

test "is_transparent takes the inline functions of sapo.zig and sapo_composite.zig alone" {
    try testing.expect(is_transparent("sapo.any"));
    try testing.expect(is_transparent("sapo_composite.any_struct"));
    try testing.expect(!is_transparent("sapo_type.make"));
    try testing.expect(!is_transparent("harness.midpoint"));
}

test "the mapper follows an inline block and ends it at its label" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var locator = try fixture_locator(arena, &tmp);

    var mapper: Mapper = .{};
    mapper.begin(try locator.of_c_name("lines_entry__214"));
    try testing.expectEqual(14, mapper.position().?.line);
    mapper.statement(2, 20);
    try testing.expectEqual(15, mapper.position().?.line);
    mapper.statement(3, 17);
    mapper.inline_block(try locator.of_fqn("lines.twice"), false);
    mapper.statement(2, 5);
    try testing.expectEqual(10, mapper.position().?.line);
    mapper.statement(3, 5);
    try testing.expectEqual(11, mapper.position().?.line);
    mapper.goto_block(0);
    mapper.label(0);
    try testing.expectEqual(Position{ .path = mapper.position().?.path, .line = 16, .column = 17 }, mapper.position().?);
    mapper.statement(3, 5);
    try testing.expectEqual(16, mapper.position().?.line);
    try testing.expectEqual(5, mapper.position().?.column);
}

test "a statement that does not fit the inline function ends its block" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var locator = try fixture_locator(arena, &tmp);

    var mapper: Mapper = .{};
    mapper.begin(try locator.of_c_name("lines_entry__214"));
    mapper.statement(3, 17);
    mapper.inline_block(try locator.of_fqn("lines.twice"), false);
    mapper.statement(2, 5);
    // Relative line 5 is line 13 for `twice`, past its last line, 12. For `entry` it is line 18.
    mapper.statement(5, 5);
    try testing.expectEqual(18, mapper.position().?.line);
    // Relative line 2, column 6, is line 10 for `twice`, where no token starts at column 6.
    mapper.inline_block(try locator.of_fqn("lines.twice"), false);
    mapper.statement(2, 6);
    try testing.expectEqual(15, mapper.position().?.line);
}

test "a transparent block keeps the position of its call" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var locator = try fixture_locator(arena, &tmp);

    var mapper: Mapper = .{};
    mapper.begin(try locator.of_c_name("lines_entry__214"));
    mapper.statement(3, 17);
    mapper.inline_block(try locator.of_fqn("lines.twice"), true);
    mapper.statement(2, 5);
    try testing.expectEqual(16, mapper.position().?.line);
    try testing.expectEqual(17, mapper.position().?.column);
}

test "a nested block's label does not end the inline block that holds it" {
    var mapper: Mapper = .{};
    mapper.begin(null);
    mapper.goto_block(0);
    mapper.label(0);
    mapper.inline_block(null, false);
    try testing.expectEqual(2, mapper.frames_len);
    mapper.goto_block(2);
    mapper.label(2);
    try testing.expectEqual(2, mapper.frames_len);
    mapper.goto_block(1);
    mapper.label(1);
    try testing.expectEqual(1, mapper.frames_len);
}
