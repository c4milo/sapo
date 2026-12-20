//! Rewrites the C of a proof build for CBMC (decisions 4 and 5): each check call becomes a
//! property at its site, a `#line` before each line of a mapped function gives CBMC the Zig file
//! and line, and a prelude gives the functions that sapo.zig declares `extern` their bodies. Each
//! comparison of two pointers by their order compares their addresses (decision 28).

const std = @import("std");
const Allocator = std.mem.Allocator;
const checks = @import("checks.zig");
const c_reader = @import("c_text.zig");
const pointer_order = @import("pointer_order.zig");
const assembly = @import("assembly.zig");
const lines = @import("lines.zig");
const stubs = @import("stubs.zig");
const Locator = @import("locate.zig").Locator;
const report_place = @import("report_place.zig");
const rewrite_floats = @import("rewrite_floats.zig");
const rewrite_nondet = @import("rewrite_nondet.zig");
const rewrite_remainder = @import("rewrite_remainder.zig");
const call_marker = report_place.call_marker;

/// The bodies of the functions that sapo.zig declares `extern`, and of the builtins of zig.h and
/// the float functions that CBMC has no body for. CBMC takes the value of a local that the code never sets as any value,
/// so each `sapo_nondet_` function returns any value.
pub const prelude =
    \\
    \\/* sapo: the bodies of the functions that sapo.zig declares extern. */
    \\bool sapo_nondet_bool(void) { bool value; return value; }
    \\uint8_t sapo_nondet_u8(void) { uint8_t value; return value; }
    \\uint16_t sapo_nondet_u16(void) { uint16_t value; return value; }
    \\uint32_t sapo_nondet_u32(void) { uint32_t value; return value; }
    \\uint64_t sapo_nondet_u64(void) { uint64_t value; return value; }
    \\uint16_t sapo_nondet_f16(void) { uint16_t value; return value; }
    \\uint32_t sapo_nondet_f32(void) { uint32_t value; return value; }
    \\uint64_t sapo_nondet_f64(void) { uint64_t value; return value; }
    \\uint64_t sapo_nondet_f128(void) { uint64_t value; return value; }
    \\void sapo_assume(bool condition) { __CPROVER_assume(condition); }
    \\void sapo_unrewritten(void) {
    \\  __CPROVER_assert(0, "unrewritten|0|a safety check failed that sapo did not turn into a property");
    \\  __CPROVER_assume(0);
    \\}
++ address_builtins ++ allocator_externs ++ new_memory_extern ++ rewrite_floats.prelude ++ rewrite_remainder.prelude;

/// The builtins that zig.h writes for `@returnAddress()` and `@frameAddress()`, which CBMC has no
/// body for (design §3). Each address is 0, the value that zig.h writes for a C compiler without
/// the builtins (decision 27).
pub const address_builtins =
    \\
    \\/* sapo: the builtins of zig.h for @returnAddress() and @frameAddress() (decision 27). */
    \\void *__builtin_return_address(unsigned int level) { (void)level; return 0; }
    \\void *__builtin_extract_return_addr(void *address) { return address; }
    \\void *__builtin_frame_address(unsigned int level) { (void)level; return 0; }
    \\
;

/// The bodies of the externs of `sapo.allocator` (decision 26): CBMC's `malloc` and `free`, and
/// the size of the object that a pointer points into. CBMC's `malloc` can return null, and a
/// replay cannot make it fail, so `sapo_malloc` assumes that it does not.
pub const allocator_externs =
    \\
    \\/* sapo: the externs of sapo.allocator (decision 26). */
    \\void *malloc(__SIZE_TYPE__ size);
    \\void free(void *pointer);
    \\uint8_t *sapo_malloc(uintptr_t len) { void *memory = malloc(len); __CPROVER_assume(memory != 0); return memory; }
    \\void sapo_free(uint8_t *memory) { free(memory); }
    \\uintptr_t sapo_object_size(uint8_t const *memory) { return __CPROVER_OBJECT_SIZE(memory); }
    \\
;

/// The body of the extern of `sapo.any_new_slice` (decision 32): an object of CBMC's own
/// `__CPROVER_allocate`. CBMC's `malloc` records an object that it may report as a leak, and
/// `__CPROVER_allocate` records none, so the check of leaks does not count this memory.
pub const new_memory_extern =
    \\
    \\/* sapo: the extern of sapo.any_new_slice (decision 32). */
    \\uint8_t *sapo_new_memory(uintptr_t len) { return __CPROVER_allocate(len, 0); }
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
    /// The comparisons of two pointers by their order that compare their addresses.
    comparisons_rewritten: u32 = 0,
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
    var rewriter: Rewriter = .{
        .arena = arena,
        .locator = locator,
        .out_path = out_path,
        .stubbed = stubbed,
        .writer = .{ .arena = arena },
    };
    try checks.collect_strings(arena, c_text, &rewriter.strings);
    var input = std.mem.splitScalar(u8, c_text, '\n');
    while (input.next()) |line| try rewriter.rewrite_line(line);
    try rewriter.writer.text.appendSlice(arena, try std.mem.concat(arena, u8, &.{ prelude, try rewrite_nondet.bodies(arena, c_text, prelude) }));
    rewriter.output.text = rewriter.writer.text.items;
    return rewriter.output;
}

/// The state of `rewrite` from one line of the C to the next.
const Rewriter = struct {
    arena: Allocator,
    locator: *Locator,
    out_path: []const u8,
    stubbed: []const []const u8,
    strings: checks.Strings = .empty,
    writer: Writer,
    output: Output = .{ .text = "", .checks_rewritten = 0, .functions_mapped = 0, .functions_unmapped = 0 },
    mapper: lines.Mapper = .{},
    in_function: bool = false,
    /// The parameters and the locals of the function whose type is a pointer.
    pointers: std.ArrayList([]const u8) = .empty,
    /// The offset in the output of the end of the line that marks the call of an automatic proof,
    /// until the reach check of the call is on it (decision 38).
    call_mark: ?usize = null,
    /// The name that the C calls `call_marker` by. The C backend calls an exported function by
    /// its own name, and a `#define` names its export.
    marker_name: []const u8 = call_marker,

    fn rewrite_line(rewriter: *Rewriter, line: []const u8) !void {
        if (!rewriter.in_function) {
            if (function_name(line)) |name| return rewriter.begin_function(line, name);
            if (between(line, "#define ", " " ++ call_marker)) |name| rewriter.marker_name = name;
            return rewriter.writer.line(line);
        }
        if (std.mem.eql(u8, line, "}")) return rewriter.end_function(line);
        const statement = std.mem.trimStart(u8, line, " ");
        if (try read_marker(rewriter.locator, &rewriter.mapper, statement)) return rewriter.writer.line(line);
        try rewriter.rewrite_statement(line, statement);
    }

    /// Writes the first line of a function, and the jump to its stub when `stubbed` names it.
    fn begin_function(rewriter: *Rewriter, line: []const u8, name: []const u8) !void {
        rewriter.in_function = true;
        rewriter.pointers.clearRetainingCapacity();
        const parameters = try c_reader.parameters(rewriter.arena, .{ .name = name, .definition = line, .lines = &.{} });
        for (parameters) |parameter| try rewriter.add_pointer(parameter);
        const function = try rewriter.locator.of_c_name(name);
        if (function == null) rewriter.output.functions_unmapped += 1 else rewriter.output.functions_mapped += 1;
        rewriter.mapper.begin(function);
        try rewriter.writer.mapped(rewriter.mapper.position(), line);
        if (!contains(rewriter.stubbed, name)) return;
        // The `#line` of the jump gives the function's line, so a trail through the stub names
        // the function.
        try rewriter.writer.print("#ifdef {s}{s}", .{ stubs.macro_prefix, name });
        try rewriter.writer.mapped(rewriter.mapper.position(), try stubs.jump(rewriter.arena, line, name));
        try rewriter.writer.line("#endif");
        rewriter.output.stubs_jumped += 1;
    }

    /// Writes the last line of a function, and a `#line` that gives the C line of the rest.
    fn end_function(rewriter: *Rewriter, line: []const u8) !void {
        if (rewriter.call_mark) |mark| try rewriter.insert_reach_call(mark, "");
        try rewriter.writer.line(line);
        try rewriter.writer.print("#line {d} \"{f}\"", .{ rewriter.writer.line_number + 1, escaped(rewriter.out_path) });
        rewriter.in_function = false;
    }

    fn add_pointer(rewriter: *Rewriter, variable: c_reader.Variable) !void {
        if (c_reader.is_pointer_type(variable.type_name)) try rewriter.pointers.append(rewriter.arena, variable.name);
    }

    /// Writes a statement at its Zig place, as a property when it is a check.
    fn rewrite_statement(rewriter: *Rewriter, line: []const u8, statement: []const u8) !void {
        if (c_reader.local_of_line(line)) |local| try rewriter.add_pointer(local);
        try rewriter.follow_call_mark(statement);
        if (is_call_of(statement, rewriter.marker_name)) {
            try rewriter.writer.mapped(rewriter.mapper.position(), line);
            rewriter.call_mark = rewriter.writer.text.items.len - 1;
            return;
        }
        if (try pointer_order.rewrite(rewriter.arena, statement, rewriter.pointers.items)) |comparison| {
            rewriter.output.comparisons_rewritten += 1;
            return rewriter.write_replacement(line, statement, comparison);
        }
        const position = rewriter.mapper.position();
        const column = if (position) |known| known.column else 0;
        const replacement = try checks.rewrite(rewriter.arena, statement, column, &rewriter.strings) orelse
            try assembly.rewrite(rewriter.arena, statement, column) orelse
            return rewriter.writer.mapped(position, line);
        rewriter.output.checks_rewritten += 1;
        try rewriter.write_replacement(line, statement, replacement);
    }

    /// Puts the reach check of the call of an automatic proof on the line of its mark, once a
    /// statement after the mark calls a Zig function: the function that the proof calls, since
    /// sapo calls it inline right after the mark (decision 38), or after the step of its contract
    /// that comes first (decision 39). The check adds no line, so each `#line` still holds.
    fn follow_call_mark(rewriter: *Rewriter, statement: []const u8) !void {
        const mark = rewriter.call_mark orelse return;
        const callee = called_function(statement) orelse return;
        const function = try rewriter.locator.of_c_name(callee) orelse return;
        // The proof calls a step of a contract before the function under the contract.
        if (report_place.is_contract_step(function)) return;
        try rewriter.insert_reach_call(mark, callee);
    }

    /// Writes the reach check of the call whose next call is `callee` at `mark`, the end of the
    /// line of the mark. An empty `callee` names no function.
    fn insert_reach_call(rewriter: *Rewriter, mark: usize, callee: []const u8) !void {
        const check = try checks.reach_call(rewriter.arena, callee);
        try rewriter.writer.text.insertSlice(rewriter.arena, mark, try std.mem.concat(rewriter.arena, u8, &.{ " ", check }));
        rewriter.call_mark = null;
        rewriter.output.checks_rewritten += 1;
    }

    /// Writes `replacement` in place of `statement`, at the indent of `line`.
    fn write_replacement(rewriter: *Rewriter, line: []const u8, statement: []const u8, replacement: []const u8) !void {
        const indent = line[0 .. line.len - statement.len];
        try rewriter.writer.mapped(rewriter.mapper.position(), try std.mem.concat(rewriter.arena, u8, &.{ indent, replacement }));
    }
};

/// Reads a comment or a block label that moves the mapper, and returns whether `statement` is
/// one. A `goto` moves the mapper too, but its line is code, so it returns false.
fn read_marker(locator: *Locator, mapper: *lines.Mapper, statement: []const u8) !bool {
    if (between(statement, "/* file:", " */")) |place| {
        read_place(mapper, place);
        return true;
    }
    if (between(statement, "/* inline:", " */")) |fqn| {
        mapper.inline_block(try locator.of_fqn(fqn), std.mem.startsWith(u8, fqn, "sapo."));
        return true;
    }
    if (between(statement, "zig_block_", ":;")) |digits| {
        if (std.fmt.parseInt(u32, digits, 10)) |id| mapper.label(id) else |_| {}
        return true;
    }
    read_goto(mapper, statement);
    return false;
}

/// Moves the mapper to the place of a `/* file:<line>:<column> */` comment. A place that is not
/// two numbers leaves the mapper where it is.
fn read_place(mapper: *lines.Mapper, place: []const u8) void {
    const colon = std.mem.indexOfScalar(u8, place, ':') orelse return;
    const line = std.fmt.parseInt(u32, place[0..colon], 10) catch return;
    const column = std.fmt.parseInt(u32, place[colon + 1 ..], 10) catch return;
    mapper.statement(line, column);
}

/// Moves the mapper to the block of a `goto zig_block_<id>;` in `statement`, if it holds one.
fn read_goto(mapper: *lines.Mapper, statement: []const u8) void {
    const at = std.mem.indexOf(u8, statement, "goto zig_block_") orelse return;
    const rest = statement[at + "goto zig_block_".len ..];
    const end = std.mem.indexOfScalar(u8, rest, ';') orelse rest.len;
    if (std.fmt.parseInt(u32, rest[0..end], 10)) |id| mapper.goto_block(id) else |_| {}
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

/// The function that `statement` calls first: the C identifier before its first `(`, or null.
/// Whether `statement` is a call of `function` with no arguments.
fn is_call_of(statement: []const u8, function: []const u8) bool {
    return std.mem.startsWith(u8, statement, function) and std.mem.eql(u8, statement[function.len..], "();");
}

fn called_function(statement: []const u8) ?[]const u8 {
    const open = std.mem.indexOfScalar(u8, statement, '(') orelse return null;
    var start = open;
    while (start > 0 and (std.ascii.isAlphanumeric(statement[start - 1]) or statement[start - 1] == '_')) start -= 1;
    if (start == open) return null;
    return statement[start..open];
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

test "rewrite puts the reach check of an automatic proof on its mark, with the function it calls" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "demo.zig", .data = "pub fn add(a: u32, b: u32) u32 {\n    return a +% b;\n}\n" });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "sapo_contract.zig", .data = "fn before_call(a: u32) void {\n    _ = a;\n}\n" });
    var locator: Locator = try .init(arena, testing.io, &.{try tmp.dir.realPathFileAlloc(testing.io, ".", arena)});
    const c_text =
        \\#define sapo_automatic_Marker_0_call__2 sapo_argument_0
        \\void sapo_automatic_Entry_a__3(void) {
        \\ t1 = sapo_nondet_u32();
        \\ sapo_automatic_Marker_0_call__2();
        \\ goto zig_block_2;
        \\ memcpy(&t2, &t1, 4);
        \\ t3 = sapo_automatic_instance_take__4(t1);
        \\ t4 = demo_add__5(t1, t3);
        \\ return;
        \\}
        \\void sapo_automatic_Entry_b__6(void) {
        \\ sapo_automatic_Marker_0_call__2();
        \\ return;
        \\}
        \\void sapo_automatic_Entry_c__7(void) {
        \\ sapo_automatic_Marker_0_call__2();
        \\ sapo_contract_before_call__8(t1);
        \\ t5 = demo_add__5(t1, t1);
        \\}
    ;
    const output = try rewrite(arena, &locator, c_text, "out.c", &.{});
    try testing.expectEqual(3, output.checks_rewritten);
    try testing.expectEqual(1, std.mem.count(u8, output.text, "\n sapo_automatic_Marker_0_call__2(); __CPROVER_assert(0, \"reach_call|0|demo_add__5\");\n goto zig_block_2;\n"));
    try testing.expectEqual(1, std.mem.count(u8, output.text, "\n sapo_automatic_Marker_0_call__2(); __CPROVER_assert(0, \"reach_call|0|\");\n return;\n}\n"));
    // A step of a contract comes before the function under the contract (decision 39).
    try testing.expectEqual(1, std.mem.count(u8, output.text, "call__2(); __CPROVER_assert(0, \"reach_call|0|demo_add__5\");\n sapo_contract_before_call__8(t1);\n"));
    try testing.expectEqual(3, std.mem.count(u8, output.text, "reach_call|"));
}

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
    const output = try rewrite(arena, &locator, c_text, "out.c", &.{});
    try testing.expectEqual(2, output.comparisons_rewritten);
    for ([_][]const u8{
        "\n t3 = (uintptr_t)a0 < (uintptr_t)a2;\n",
        "\n t3 = (uintptr_t)t1 >= (uintptr_t)t4;\n",
        "\n t3 = a1 >= t2;\n",
        "\n t3 = a0 >= t1;\n",
    }) |line| try testing.expect(std.mem.indexOf(u8, output.text, line) != null);
}

test "the prelude gives each builtin of an address, each extern of sapo.allocator and tan a body" {
    for ([_][]const u8{
        "__builtin_return_address(", "__builtin_extract_return_addr(", "__builtin_frame_address(",
        "uint8_t *sapo_malloc(",     "void sapo_free(",                "uintptr_t sapo_object_size(",
        "uint8_t *sapo_new_memory(", "zig_f64 __floatunsidf(",         "double tan(",
    }) |name| {
        const at = std.mem.indexOf(u8, prelude, name) orelse return error.TestUnexpectedResult;
        const line_end = std.mem.indexOfScalarPos(u8, prelude, at, '\n').?;
        try testing.expect(std.mem.endsWith(u8, prelude[at..line_end], "}"));
    }
    // Each failure of an allocation comes from sapo.any, so a replay makes the same choice.
    try testing.expect(std.mem.indexOf(u8, prelude, "malloc(len); __CPROVER_assume(memory != 0);") != null);
}
