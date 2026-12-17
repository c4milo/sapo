//! Rewrites the C of a proof build for CBMC (decisions 4 and 5): each check call becomes a
//! property at its site, a `#line` before each line of a mapped function gives CBMC the Zig file
//! and line, and a prelude gives the functions that sapo.zig declares `extern` their bodies.

const std = @import("std");
const Allocator = std.mem.Allocator;
const checks = @import("checks.zig");
const assembly = @import("assembly.zig");
const lines = @import("lines.zig");
const stubs = @import("stubs.zig");
const Locator = @import("locate.zig").Locator;

/// The bodies of the functions that sapo.zig declares `extern`. CBMC takes the value of a local
/// that the code never sets as any value, so each `sapo_nondet_` function returns any value.
pub const prelude =
    \\
    \\/* sapo: the bodies of the functions that sapo.zig declares extern. */
    \\bool sapo_nondet_bool(void) { bool value; return value; }
    \\uint8_t sapo_nondet_u8(void) { uint8_t value; return value; }
    \\uint16_t sapo_nondet_u16(void) { uint16_t value; return value; }
    \\uint32_t sapo_nondet_u32(void) { uint32_t value; return value; }
    \\uint64_t sapo_nondet_u64(void) { uint64_t value; return value; }
    \\void sapo_assume(bool condition) { __CPROVER_assume(condition); }
    \\void sapo_unrewritten(void) {
    \\  __CPROVER_assert(0, "unrewritten|0|a safety check failed that sapo did not turn into a property");
    \\  __CPROVER_assume(0);
    \\}
    \\
;

pub const Output = struct {
    text: []const u8,
    /// The check calls that became properties.
    checks_rewritten: u32,
    /// The C functions that the locator mapped to Zig, and those it did not.
    functions_mapped: u32,
    functions_unmapped: u32,
    /// The originals of stubs that got a jump at the top of their body.
    stubs_jumped: u32 = 0,
};

/// Rewrites `c_text`, the C of a proof build. `out_path` is where the caller writes the result:
/// the `#line` after each function names it, so CBMC reports the C line of the rest. Each
/// function that `stubbed` names gets a jump to its stub (decision 15).
pub fn rewrite(
    arena: Allocator,
    locator: *Locator,
    c_text: []const u8,
    out_path: []const u8,
    stubbed: []const []const u8,
) !Output {
    var strings: checks.Strings = .empty;
    try checks.collect_strings(arena, c_text, &strings);
    var writer: Writer = .{ .arena = arena };
    var output: Output = .{ .text = "", .checks_rewritten = 0, .functions_mapped = 0, .functions_unmapped = 0 };
    var mapper: lines.Mapper = .{};
    var in_function = false;
    var input = std.mem.splitScalar(u8, c_text, '\n');
    while (input.next()) |line| {
        if (!in_function) {
            if (function_name(line)) |name| {
                in_function = true;
                const function = try locator.of_c_name(name);
                if (function == null) output.functions_unmapped += 1 else output.functions_mapped += 1;
                mapper.begin(function);
                try writer.mapped(mapper.position(), line);
                if (contains(stubbed, name)) {
                    // The `#line` of the jump gives the function's line, so a trail through
                    // the stub names the function.
                    try writer.print("#ifdef {s}{s}", .{ stubs.macro_prefix, name });
                    try writer.mapped(mapper.position(), try stubs.jump(arena, line, name));
                    try writer.line("#endif");
                    output.stubs_jumped += 1;
                }
            } else {
                try writer.line(line);
            }
            continue;
        }
        if (std.mem.eql(u8, line, "}")) {
            try writer.line(line);
            try writer.print("#line {d} \"{f}\"", .{ writer.line_number + 1, escaped(out_path) });
            in_function = false;
            continue;
        }
        const statement = std.mem.trimStart(u8, line, " ");
        if (try read_marker(locator, &mapper, statement)) {
            try writer.line(line);
            continue;
        }
        const column = if (mapper.position()) |position| position.column else 0;
        const replacement_or_null = try checks.rewrite(arena, statement, column, &strings) orelse
            try assembly.rewrite(arena, statement, column);
        if (replacement_or_null) |replacement| {
            output.checks_rewritten += 1;
            const indent = line[0 .. line.len - statement.len];
            try writer.mapped(mapper.position(), try std.mem.concat(arena, u8, &.{ indent, replacement }));
        } else {
            try writer.mapped(mapper.position(), line);
        }
    }
    try writer.text.appendSlice(arena, prelude);
    output.text = writer.text.items;
    return output;
}

/// Reads a comment or a block label that moves the mapper, and returns whether `statement` is
/// one. A `goto` moves the mapper too, but its line is code, so it returns false.
fn read_marker(locator: *Locator, mapper: *lines.Mapper, statement: []const u8) !bool {
    if (between(statement, "/* file:", " */")) |place| {
        const colon = std.mem.indexOfScalar(u8, place, ':') orelse return true;
        const line = std.fmt.parseInt(u32, place[0..colon], 10) catch return true;
        const column = std.fmt.parseInt(u32, place[colon + 1 ..], 10) catch return true;
        mapper.statement(line, column);
        return true;
    }
    if (between(statement, "/* inline:", " */")) |fqn| {
        const function = try locator.of_fqn(fqn);
        mapper.inline_block(function, std.mem.startsWith(u8, fqn, "sapo."));
        return true;
    }
    if (between(statement, "zig_block_", ":;")) |digits| {
        if (std.fmt.parseInt(u32, digits, 10)) |id| mapper.label(id) else |_| {}
        return true;
    }
    if (std.mem.indexOf(u8, statement, "goto zig_block_")) |at| {
        const rest = statement[at + "goto zig_block_".len ..];
        const end = std.mem.indexOfScalar(u8, rest, ';') orelse rest.len;
        if (std.fmt.parseInt(u32, rest[0..end], 10)) |id| mapper.goto_block(id) else |_| {}
    }
    return false;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

fn between(text: []const u8, prefix: []const u8, suffix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, text, prefix) or !std.mem.endsWith(u8, text, suffix)) return null;
    if (text.len < prefix.len + suffix.len) return null;
    return text[prefix.len .. text.len - suffix.len];
}

/// The name of the C function that `line` starts to define, or null. The C backend writes a
/// definition at the start of a line, and ends the line with `) {`.
pub fn function_name(line: []const u8) ?[]const u8 {
    if (line.len == 0 or !std.mem.endsWith(u8, line, ") {")) return null;
    switch (line[0]) {
        ' ', '\t', '#', '/', '}', '{' => return null,
        else => {},
    }
    const open = std.mem.indexOfScalar(u8, line, '(') orelse return null;
    var start = open;
    while (start > 0 and (std.ascii.isAlphanumeric(line[start - 1]) or line[start - 1] == '_')) start -= 1;
    if (start == open) return null;
    return line[start..open];
}

const Writer = struct {
    arena: Allocator,
    text: std.ArrayList(u8) = .empty,
    /// The line of the output that the next write starts.
    line_number: u32 = 1,

    fn line(writer: *Writer, text: []const u8) !void {
        try writer.text.appendSlice(writer.arena, text);
        try writer.text.append(writer.arena, '\n');
        writer.line_number += 1;
    }

    fn print(writer: *Writer, comptime format: []const u8, arguments: anytype) !void {
        try writer.text.print(writer.arena, format ++ "\n", arguments);
        writer.line_number += 1;
    }

    /// Writes `text` after a `#line` that gives `position`, when the mapper knows it.
    fn mapped(writer: *Writer, position: ?lines.Position, text: []const u8) !void {
        if (position) |known| try writer.print("#line {d} \"{f}\"", .{ known.line, escaped(known.path) });
        try writer.line(text);
    }
};

const Escaped = struct {
    path: []const u8,

    pub fn format(escaped_path: Escaped, out: *std.Io.Writer) std.Io.Writer.Error!void {
        for (escaped_path.path) |byte| {
            if (byte == '"' or byte == '\\') try out.writeByte('\\');
            try out.writeByte(byte);
        }
    }
};

/// `path` as the body of a C string literal.
fn escaped(path: []const u8) Escaped {
    return .{ .path = path };
}

// Tests.

const testing = std.testing;

test "function_name reads a definition and nothing else" {
    try testing.expectEqualStrings("basic_twice__932", function_name("static uint32_t basic_twice__932(uint32_t const a0) {").?);
    try testing.expectEqualStrings("lines_entry__214", function_name("uint32_t lines_entry__214(uint32_t const a0) {").?);
    try testing.expectEqual(null, function_name("zig_extern void sapo_proof_a(void);"));
    try testing.expectEqual(null, function_name(" if (t2) {"));
    try testing.expectEqual(null, function_name("struct slice_u8_51 {"));
}

test "rewrite maps statements, turns checks into properties and adds the prelude" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "demo.zig", .data =
        \\fn add(a: u32, b: u32) u32 {
        \\    return a + b;
        \\}
        \\
    });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var locator: Locator = try .init(arena, testing.io, &.{root});
    const c_text =
        \\static uint32_t demo_add__5(uint32_t const a0, uint32_t const a1) {
        \\ /* file:2:14 */
        \\ t1.f1 = zig_addo_u32(&t1.f0, a0, a1, UINT8_C(32));
        \\ if (t3) {
        \\  sapo_panic_integerOverflow__9();
        \\  zig_unreachable();
        \\ }
        \\ return t1.f0;
        \\}
        \\int after;
    ;
    const output = try rewrite(arena, &locator, c_text, "out.c", &.{});
    try testing.expectEqual(1, output.checks_rewritten);
    try testing.expectEqual(1, output.functions_mapped);
    const path = try std.fs.path.join(arena, &.{ root, "demo.zig" });
    const expected = try std.fmt.allocPrint(arena,
        \\#line 1 "{0s}"
        \\static uint32_t demo_add__5(uint32_t const a0, uint32_t const a1) {{
        \\ /* file:2:14 */
        \\#line 2 "{0s}"
        \\ t1.f1 = zig_addo_u32(&t1.f0, a0, a1, UINT8_C(32));
        \\#line 2 "{0s}"
        \\ if (t3) {{
        \\#line 2 "{0s}"
        \\  __CPROVER_assert(0, "integer_overflow|14|integer overflow"); __CPROVER_assume(0);
        \\#line 2 "{0s}"
        \\  zig_unreachable();
        \\#line 2 "{0s}"
        \\ }}
        \\#line 2 "{0s}"
        \\ return t1.f0;
        \\}}
        \\#line 18 "out.c"
        \\int after;
        \\
    , .{path});
    try testing.expectEqualStrings(expected, output.text[0 .. output.text.len - prelude.len]);
}
