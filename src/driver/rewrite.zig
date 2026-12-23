//! Rewrites the C of a proof build for CBMC (decisions 4 and 5): each check call becomes a
//! property at its site, a `#line` before each line of a mapped function gives CBMC the Zig file
//! and line, and a prelude gives the functions that sapo.zig declares `extern` their bodies. Each
//! comparison of two pointers by their order compares their addresses (decision 28).

const std = @import("std");
const Allocator = std.mem.Allocator;
const checks = @import("checks.zig");
const copies = @import("copies.zig");
const c_reader = @import("c_text.zig");
const pointer_order = @import("pointer_order.zig");
const assembly = @import("assembly.zig");
const lines = @import("lines.zig");
const marks = @import("marks.zig");
const missing_checks = @import("missing_checks.zig");
const stubs = @import("stubs.zig");
const Locator = @import("locate.zig").Locator;
const report_place = @import("report_place.zig");
const rewrite_nondet = @import("rewrite_nondet.zig");
const rewrite_memset = @import("rewrite_memset.zig");
const rewrite_prelude = @import("rewrite_prelude.zig");
const rewrite_contract = @import("rewrite_contract.zig");
const call_marker = report_place.call_marker;
const rewrite_writer = @import("rewrite_writer.zig");
const Writer = rewrite_writer.Writer;
const escaped = rewrite_writer.escaped;
const undefined_program = @import("undefined.zig");
const undefined_fill = @import("undefined_fill.zig");
const undefined_statement = @import("undefined_statement.zig");

/// The bodies of the functions that sapo.zig declares `extern`, and of the builtins that CBMC has
/// no body for.
pub const prelude = rewrite_prelude.prelude;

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

/// What the rewrite adds under a macro of a proof's run.
pub const Options = struct {
    /// The originals of stubs: each gets a jump to its stub (decision 15).
    stubbed: []const []const u8 = &.{},
    /// The functions under a contract: each gets a dispatcher (decision 56).
    contracted: []const rewrite_contract.Contracted = &.{},
    /// Whether a proof checks reads of undefined memory: each statement then gets the marks of
    /// its bytes (decision 58).
    undefined_reads: bool = false,
    /// The types of the items of each copy of a slice, when a proof bounds its copies (decision 65).
    copies: ?copies.Types = null,
    /// The safety checks that the C leaves out (decision 63).
    missing: missing_checks.Placement = .empty,
};

/// Rewrites `c_text`, the C of a proof build. `out_path` is where the caller writes the result:
/// the `#line` after each function names it, so CBMC reports the C line of the rest.
pub fn rewrite(arena: Allocator, locator: *Locator, c_text: []const u8, out_path: []const u8, options: Options) !Output {
    var rewriter: Rewriter = .{
        .arena = arena,
        .locator = locator,
        .out_path = out_path,
        .options = options,
        .writer = .{ .arena = arena },
    };
    if (options.undefined_reads) rewriter.undefined = try undefined_program.read(arena, c_text);
    try checks.collect_strings(arena, c_text, &rewriter.strings);
    var input = std.mem.splitScalar(u8, c_text, '\n');
    while (input.next()) |line| : (rewriter.line_index += 1) try rewriter.rewrite_line(line);
    if (rewriter.undefined) |*program| try rewriter.writer.text.appendSlice(arena, try undefined_program.bodies(arena, program));
    if (options.copies) |*types| try rewriter.writer.text.appendSlice(arena, try types.bodies(arena));
    try rewriter.writer.text.appendSlice(arena, try std.mem.concat(arena, u8, &.{ prelude, try rewrite_nondet.bodies(arena, c_text, prelude, options.undefined_reads) }));
    rewriter.output.text = rewriter.writer.text.items;
    return rewriter.output;
}

/// The state of `rewrite` from one line of the C to the next.
const Rewriter = struct {
    arena: Allocator,
    locator: *Locator,
    out_path: []const u8,
    options: Options,
    strings: checks.Strings = .empty,
    writer: Writer,
    output: Output = .{ .text = "", .checks_rewritten = 0, .functions_mapped = 0, .functions_unmapped = 0 },
    mapper: lines.Mapper = .{},
    in_function: bool = false,
    /// The index of the line of the C that the rewrite reads, counted from 0.
    line_index: usize = 0,
    /// Whether the declarations of the dispatchers are written, before the first function.
    dispatchers_declared: bool = false,
    /// The function under a contract that the rewrite is in, whose dispatcher follows it.
    contracted: ?rewrite_contract.Contracted = null,
    /// The parameters and the locals of the function whose type is a pointer.
    pointers: std.ArrayList([]const u8) = .empty,
    /// The offset in the output of the end of the line that marks the call of an automatic proof,
    /// until the reach check of the call is on it (decision 38).
    call_mark: ?usize = null,
    /// The marks of undefined bytes of the statement that the rewrite writes.
    marks: undefined_statement.Instrumented = .{},
    /// The name that the C calls `call_marker` by. The C backend calls an exported function by
    /// its own name, and a `#define` names its export.
    marker_name: []const u8 = call_marker,
    /// What the marks of undefined bytes need from the whole C, when a proof checks them.
    undefined: ?undefined_program.Program = null,
    /// The state of the marks in the function that the rewrite is in.
    undefined_function: ?undefined_statement.Function = null,

    fn rewrite_line(rewriter: *Rewriter, line: []const u8) !void {
        if (!rewriter.in_function) {
            if (c_reader.function_name(line)) |name| return rewriter.begin_function(line, name);
            if (marks.between(line, "#define ", " " ++ call_marker)) |name| rewriter.marker_name = name;
            return rewriter.writer.line(line);
        }
        if (std.mem.eql(u8, line, "}")) return rewriter.end_function(line);
        const statement = std.mem.trimStart(u8, line, " ");
        if (try read_marker(rewriter.locator, &rewriter.mapper, statement)) {
            try rewriter.writer.line(line);
            return rewriter.write_unplaced();
        }
        try rewriter.rewrite_statement(line, statement);
    }

    /// Writes the first line of a function, and the jump to its stub when `stubbed` names it.
    fn begin_function(rewriter: *Rewriter, line: []const u8, name: []const u8) !void {
        rewriter.in_function = true;
        if (!rewriter.dispatchers_declared) try rewriter.declare(rewriter.arena);
        rewriter.dispatchers_declared = true;
        rewriter.contracted = rewrite_contract.contracted_of(rewriter.options.contracted, name);
        if (rewriter.contracted != null) try rewriter.write_lines(try rewrite_contract.before_definition(rewriter.arena, name));
        rewriter.pointers.clearRetainingCapacity();
        const parameters = try c_reader.parameters(rewriter.arena, .{ .name = name, .definition = line, .lines = &.{} });
        for (parameters) |parameter| try rewriter.add_pointer(parameter);
        const function = try rewriter.locator.of_c_name(name);
        if (function == null) rewriter.output.functions_unmapped += 1 else rewriter.output.functions_mapped += 1;
        rewriter.mapper.begin(function);
        try rewriter.writer.mapped(rewriter.mapper.position(), line);
        try rewriter.write_unplaced();
        if (rewriter.undefined) |*program| {
            rewriter.undefined_function, const first = try undefined_statement.Function.begin(rewriter.arena, program, name, line);
            if (first.len > 0) try rewriter.writer.mapped(rewriter.mapper.position(), try std.mem.concat(rewriter.arena, u8, &.{ " ", std.mem.trimEnd(u8, first, " ") }));
        }
        if (rewriter.contracted != null) try rewriter.write_lines(try rewrite_contract.after_definition(rewriter.arena, name));
        if (!contains(rewriter.options.stubbed, name)) return;
        // The `#line` of the jump gives the function's line, so a trail through the stub names
        // the function.
        try rewriter.writer.print("#ifdef {s}{s}", .{ stubs.macro_prefix, name });
        try rewriter.writer.mapped(rewriter.mapper.position(), try stubs.jump(rewriter.arena, line, name));
        try rewriter.writer.line("#endif");
        rewriter.output.stubs_jumped += 1;
    }

    /// Writes the last line of a function, and a `#line` that gives the C line of the rest. The
    /// dispatcher of a function under a contract follows, on C lines, so that the report places
    /// a clause of an inner call at the call in the function.
    fn end_function(rewriter: *Rewriter, line: []const u8) !void {
        if (rewriter.call_mark) |mark| try rewriter.insert_reach_call(mark, "");
        try rewriter.writer.line(line);
        try rewriter.writer.print("#line {d} \"{f}\"", .{ rewriter.writer.line_number + 1, escaped(rewriter.out_path) });
        if (rewriter.contracted) |function| try rewriter.write_lines(try rewrite_contract.dispatcher(rewriter.arena, function));
        rewriter.in_function = false;
        rewriter.undefined_function = null;
    }

    /// Writes the declarations that go before the first function: the dispatchers of contracts,
    /// and the macros and the holders of the marks of undefined bytes.
    fn declare(rewriter: *Rewriter, arena: Allocator) !void {
        try rewriter.write_lines(try rewrite_contract.declarations(arena, rewriter.options.contracted));
        if (rewriter.undefined) |*program| try rewriter.write_lines(try undefined_program.declarations(arena, program));
        if (rewriter.options.copies) |*types| try rewriter.write_lines(try types.declarations(arena));
    }

    fn write_lines(rewriter: *Rewriter, texts: []const []const u8) !void {
        for (texts) |text| try rewriter.writer.line(text);
    }

    fn add_pointer(rewriter: *Rewriter, variable: c_reader.Variable) !void {
        if (c_reader.is_pointer_type(variable.type_name)) try rewriter.pointers.append(rewriter.arena, variable.name);
    }

    /// Writes a statement at its Zig place, as a property when it is a check.
    fn rewrite_statement(rewriter: *Rewriter, line: []const u8, statement: []const u8) !void {
        if (c_reader.local_of_line(line)) |local| {
            try rewriter.add_pointer(local);
            if (rewriter.undefined_function) |*function| try function.add_local(rewriter.arena, local);
            return rewriter.writer.mapped(rewriter.mapper.position(), line);
        }
        if (pointer_order.function_pointer(statement)) |name| try rewriter.pointers.append(rewriter.arena, name);
        rewriter.marks = try rewriter.undefined_marks(statement);
        try rewriter.add_missing();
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
            return rewriter.write_replacement(line, statement, try rewriter.bounded(statement, column));
        rewriter.output.checks_rewritten += 1;
        try rewriter.write_replacement(line, statement, replacement);
    }

    /// A `memset` of a slice under its `if`, a copy of a slice after the piece that bounds it, or
    /// `statement`.
    fn bounded(rewriter: *Rewriter, statement: []const u8, column: u32) ![]const u8 {
        const types = rewriter.options.copies orelse return rewrite_memset.guarded(rewriter.arena, statement);
        return types.bounded(rewriter.arena, try rewrite_memset.guarded(rewriter.arena, statement), column);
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

    /// Writes `replacement` in place of `statement`, at the indent of `line`, between the marks
    /// of undefined bytes of the statement.
    fn write_replacement(rewriter: *Rewriter, line: []const u8, statement: []const u8, replacement: []const u8) !void {
        const indent = line[0 .. line.len - statement.len];
        const added = rewriter.marks;
        rewriter.marks = .{};
        const marked = try undefined_fill.with_item(rewriter.arena, replacement, added);
        if (added.before.len == 0 and added.after.len == 0 and marked.ptr == statement.ptr) return rewriter.writer.mapped(rewriter.mapper.position(), line);
        const after_space: []const u8 = if (added.after.len > 0) " " else "";
        try rewriter.writer.mapped(rewriter.mapper.position(), try std.mem.concat(rewriter.arena, u8, &.{ indent, added.before, marked, after_space, std.mem.trimEnd(u8, added.after, " ") }));
    }

    /// Adds the checks that the C leaves out at this line to those of undefined bytes.
    fn add_missing(rewriter: *Rewriter) !void {
        const placed = rewriter.options.missing.get(rewriter.line_index) orelse return;
        const column = if (rewriter.mapper.position()) |known| known.column else 0;
        const arena = rewriter.arena;
        rewriter.marks.before = try std.mem.concat(arena, u8, &.{ rewriter.marks.before, try missing_checks.properties(arena, placed.before, column) });
        rewriter.marks.after = try std.mem.concat(arena, u8, &.{ rewriter.marks.after, try missing_checks.properties(arena, placed.after, column) });
        rewriter.output.checks_rewritten += @intCast(placed.before.len + placed.after.len);
    }

    /// Writes the checks with no statement that follow a comment or the start of a function.
    fn write_unplaced(rewriter: *Rewriter) !void {
        rewriter.marks = .{};
        try rewriter.add_missing();
        if (rewriter.marks.after.len > 0) try rewriter.write_replacement("", "", "");
    }

    /// The marks of undefined bytes of `statement`, when a proof checks them.
    fn undefined_marks(rewriter: *Rewriter, statement: []const u8) !undefined_statement.Instrumented {
        const function = if (rewriter.undefined_function) |*known| known else return .{};
        const column = if (rewriter.mapper.position()) |known| known.column else 0;
        return undefined_fill.instrument(rewriter.arena, function, statement, column);
    }
};

/// Reads a comment or a block label that moves the mapper, and returns whether `statement` is
/// one. A `goto` moves the mapper too, but its line is code, so it returns false.
fn read_marker(locator: *Locator, mapper: *lines.Mapper, statement: []const u8) !bool {
    const mark = marks.read(statement) orelse {
        if (marks.goto_id(statement)) |id| mapper.goto_block(id);
        return false;
    };
    switch (mark) {
        .place => |place| mapper.statement(place.line, place.column),
        .inline_block => |fqn| mapper.inline_block(try locator.of_fqn(fqn), lines.is_transparent(fqn)),
        .label => |id| mapper.label(id),
        .malformed => {},
    }
    return true;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

/// Whether `statement` is a call of `function` with no arguments.
fn is_call_of(statement: []const u8, function: []const u8) bool {
    return std.mem.startsWith(u8, statement, function) and std.mem.eql(u8, statement[function.len..], "();");
}

/// The function that `statement` calls first: the C identifier before its first `(`, or null.
fn called_function(statement: []const u8) ?[]const u8 {
    const open = std.mem.indexOfScalar(u8, statement, '(') orelse return null;
    var start = open;
    while (start > 0 and (std.ascii.isAlphanumeric(statement[start - 1]) or statement[start - 1] == '_')) start -= 1;
    if (start == open) return null;
    return statement[start..open];
}

// Tests.

const testing = std.testing;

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
    const output = try rewrite(arena, &locator, c_text, "out.c", .{});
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
    const output = try rewrite(arena, &locator, c_text, "out.c", .{});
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
    const output = try rewrite(arena, &locator, c_text, "out.c", .{});
    try testing.expectEqual(2, output.comparisons_rewritten);
    for ([_][]const u8{
        "\n t3 = (uintptr_t)a0 < (uintptr_t)a2;\n",
        "\n t3 = (uintptr_t)t1 >= (uintptr_t)t4;\n",
        "\n t3 = a1 >= t2;\n",
        "\n t3 = a0 >= t1;\n",
    }) |line| try testing.expect(std.mem.indexOf(u8, output.text, line) != null);
}

test "rewrite sends each call of a function under a contract to its dispatcher, past its definition" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var locator: Locator = try .init(arena, testing.io, &.{});
    const c_text =
        \\static uint32_t p_down__2(uint32_t const a0);
        \\static uint32_t p_up__1(uint32_t const a0) {
        \\ return p_down__2(a0);
        \\}
        \\static uint32_t p_down__2(uint32_t const a0) {
        \\ return p_down__2(a0);
        \\}
        \\int after;
    ;
    const down: rewrite_contract.Contracted = .{ .name = "p_down__2", .definition = "static uint32_t p_down__2(uint32_t const a0) {" };
    const output = try rewrite(arena, &locator, c_text, "out.c", .{ .contracted = &.{down} });
    try testing.expectEqualStrings(
        \\static uint32_t p_down__2(uint32_t const a0);
        \\#ifdef SAPO_CONTRACT_p_down__2
        \\static uint32_t sapo_dispatch_p_down__2(uint32_t const a0);
        \\#define p_down__2(...) sapo_dispatch_p_down__2(__VA_ARGS__)
        \\#endif
        \\static uint32_t p_up__1(uint32_t const a0) {
        \\ return p_down__2(a0);
        \\}
        \\#line 10 "out.c"
        \\#ifdef SAPO_CONTRACT_p_down__2
        \\#undef p_down__2
        \\#endif
        \\static uint32_t p_down__2(uint32_t const a0) {
        \\#ifdef SAPO_CONTRACT_p_down__2
        \\#define p_down__2(...) sapo_dispatch_p_down__2(__VA_ARGS__)
        \\#endif
        \\ return p_down__2(a0);
        \\}
        \\#line 20 "out.c"
        \\#ifdef SAPO_CONTRACT_p_down__2
        \\static bool sapo_entered_p_down__2;
        \\static uint32_t sapo_dispatch_p_down__2(uint32_t const a0) {
        \\ if (sapo_entered_p_down__2) return SAPO_CONTRACT_p_down__2(a0);
        \\ sapo_entered_p_down__2 = true;
        \\ __typeof__((p_down__2)(a0)) sapo_result = (p_down__2)(a0);
        \\ sapo_entered_p_down__2 = false;
        \\ return sapo_result;
        \\}
        \\#endif
        \\int after;
        \\
    , output.text[0 .. output.text.len - prelude.len]);
}
