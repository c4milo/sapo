//! The undefined byte in each statement of a function (decision 58): the checks of the scalars that
//! the statement reads, before it, and what its writes do to the byte that the run follows, after
//! it. A `return` copies its value to the holder of its type before it returns.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_reader = @import("c_text.zig");
const undefined_program = @import("undefined.zig");
const undefined_place = @import("undefined_place.zig");
const undefined_conditional = @import("undefined_conditional.zig");
const undefined_literal = @import("undefined_literal.zig");
const Program = undefined_program.Program;
const Place = undefined_place.Place;

/// The C of the marks of one statement, each part inside `SAPO_UNDEFINED(...)` or empty.
pub const Instrumented = struct {
    before: []const u8 = "",
    after: []const u8 = "",
    /// The marks around the store of a loop on one line (`undefined_fill.zig`).
    item: ?struct { before: []const u8, after: []const u8 } = null,
};

/// The state of one function: its variables, as their declarations arrive.
pub const Function = struct {
    program: *const Program,
    name: []const u8,
    /// The holder of the function's result, for a struct or a union.
    result_holder: ?[]const u8,
    variables: std.ArrayList(c_reader.Variable) = .empty,
    tracked: []const []const u8,

    /// The state of the function that `definition` starts, and the C of its first line: the
    /// start of a proof's run, and the marks of each struct that the caller passed.
    pub fn begin(arena: Allocator, program: *const Program, name: []const u8, definition: []const u8) Allocator.Error!struct { Function, []const u8 } {
        var function: Function = .{
            .program = program,
            .name = name,
            .result_holder = null,
            .tracked = program.tracked.get(name) orelse &.{},
        };
        if (program.defined.get(name)) |key| {
            if (key) |result_key| function.result_holder = try program.holder(arena, result_key);
        }
        var first: std.ArrayList(u8) = .empty;
        if (program.entries.contains(name)) try first.appendSlice(arena, "sapo_undefined_begin(); ");
        const parameters = try c_reader.parameters(arena, .{ .name = name, .definition = definition, .lines = &.{} });
        for (parameters, 0..) |parameter, position| {
            try function.variables.append(arena, parameter);
            if (!undefined_program.is_aggregate(&program.types, parameter.type_name)) continue;
            const key = try undefined_program.parameter_key(arena, &program.types, position, parameter.type_name);
            const holder = try program.holder(arena, key) orelse continue;
            try first.print(arena, "sapo_undefined_copy({s}, {s}); ", .{ parameter.name, holder });
        }
        return .{ function, try wrap(arena, first.items) };
    }

    pub fn add_local(function: *Function, arena: Allocator, variable: c_reader.Variable) Allocator.Error!void {
        try function.variables.append(arena, variable);
    }

    fn scope(function: *const Function) undefined_place.Scope {
        return .{ .types = &function.program.types, .variables = function.variables.items, .tracked = function.tracked };
    }
};

/// `text` inside `SAPO_UNDEFINED(...)`, or empty.
fn wrap(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    if (text.len == 0) return "";
    return std.mem.concat(arena, u8, &.{ undefined_program.macro, "(", std.mem.trimEnd(u8, text, " "), ") " });
}

/// The C of the marks of `statement`, a statement of `function` with no indent. `column` is the
/// Zig column of the statement, for the report.
pub fn instrument(arena: Allocator, function: *const Function, statement: []const u8, column: u32) Allocator.Error!Instrumented {
    if (is_skipped(statement)) return .{};
    var parts: Parts = .{ .arena = arena, .function = function, .statement = statement };
    try parts.marks(column);
    return .{ .before = try wrap(arena, parts.before.items), .after = try wrap(arena, parts.after.items) };
}

/// Whether `statement` holds no read and no write that the marks follow: a `case`, a loop's
/// head, a jump, a block's brace, assembly or a value that the statement drops.
fn is_skipped(statement: []const u8) bool {
    const prefixes = [_][]const u8{ "case ", "default:", "for (", "goto ", "zig_unreachable", "__asm", "break;", "continue;", "}", "{", "(void)0;", "register " };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, statement, prefix)) return true;
    }
    return !std.mem.endsWith(u8, statement, ";") and !std.mem.endsWith(u8, statement, "{");
}

/// The parts of the C of one statement as `instrument` writes them.
const Parts = struct {
    arena: Allocator,
    function: *const Function,
    statement: []const u8,
    before: std.ArrayList(u8) = .empty,
    after: std.ArrayList(u8) = .empty,

    /// The marks of the statement: a `return`, a `memset` or a copy, a store, or another
    /// statement, such as an `if` or a call.
    fn marks(parts: *Parts, column: u32) Allocator.Error!void {
        const statement = parts.statement;
        if (std.mem.startsWith(u8, statement, "return")) {
            try parts.checks(null, column);
            return parts.result(std.mem.trim(u8, statement["return".len .. statement.len - 1], " "));
        }
        if (memory_call(statement)) |found| {
            try parts.checks(null, column);
            return parts.memory(found);
        }
        if (assignment(statement)) |found| {
            const target = undefined_place.place_at(parts.function.scope(), statement, 0);
            const written = if (target) |place| (if (place.end == found.target_end) place else null) else null;
            try parts.checks(if (found.compound) null else written, column);
            return parts.store(written, std.mem.trim(u8, statement[found.value_start .. statement.len - 1], " "), column);
        }
        try parts.checks(null, column);
        try parts.call_only(call_of(statement));
    }

    fn checks(parts: *Parts, skip: ?Place, column: u32) Allocator.Error!void {
        var buffer: [undefined_place.reads_max]Place = undefined;
        const conditional = undefined_conditional.conditional_of(parts.statement, value_start(parts.statement));
        for (undefined_place.reads(parts.function.scope(), parts.statement, skip, &buffer)) |place| {
            const condition = if (conditional) |known| try known.condition_of(parts.arena, place.start) else null;
            if (condition) |text| {
                try parts.before.print(parts.arena, "sapo_undefined_check_when({s}, ", .{text});
            } else try parts.before.appendSlice(parts.arena, "sapo_undefined_check(");
            try parts.end_check(place, column);
        }
    }

    /// Writes the place and the description of a check of `place`, after its `(`.
    fn end_check(parts: *Parts, place: Place, column: u32) Allocator.Error!void {
        try parts.before.print(parts.arena, "{s}, \"{s}|{d}|{s}\"); ", .{ place.text(parts.statement), undefined_program.check_name, column, undefined_program.message });
    }

    /// The marks of a `memset`, a `memcpy` or a `memmove`, after it.
    fn memory(parts: *Parts, copy: MemoryCall) Allocator.Error!void {
        if (copy.kind == .set) {
            const value: u8 = if (std.mem.eql(u8, copy.value, "0xaa")) '1' else '0';
            return parts.after.print(parts.arena, "sapo_undefined_set_range({s}, {s}, {c}); ", .{ copy.target, copy.len, value });
        }
        try parts.after.print(parts.arena, "sapo_undefined_copy_range({s}, {s}, {s}); ", .{ copy.target, copy.value, copy.len });
    }

    /// The marks of a store into `target` of `value`, the text after the assignment.
    fn store(parts: *Parts, target: ?Place, value: []const u8, column: u32) Allocator.Error!void {
        const called = call_of(value);
        const place = target orelse return parts.call_only(called);
        const type_name = place.type_name orelse return parts.scalar_store(place, value, called);
        // A read of a pointer is no read here, so its marks need not follow it.
        if (undefined_place.is_pointer(type_name)) return parts.call_only(called);
        const aggregated = undefined_program.is_aggregate(&parts.function.program.types, type_name);
        if (undefined_literal.element_of(value)) |found| return parts.element(place, found, aggregated, column);
        if (!aggregated) return parts.scalar_store(place, value, called);
        if (called) |found| return parts.cross_call(found, place);
        try parts.aggregate(place.text(parts.statement), value);
    }

    /// The marks of a store into `place` of the element `found` of a literal. No memory holds the
    /// literal, so `place` takes the marks of a scalar before the statement, and a check of `place`
    /// there is the check of the read.
    fn element(parts: *Parts, place: Place, found: undefined_literal.Element, aggregated: bool, column: u32) Allocator.Error!void {
        const target = place.text(parts.statement);
        const mask = try undefined_literal.mask(parts.arena, found.literal.initializer);
        if (mask != null and mask.?.undefined_parts > 0) {
            const text = if (aggregated) &parts.after else &parts.before;
            try text.print(parts.arena, "{{ {s} const sapo_mask = {s}; sapo_undefined_from_mask(&({s}), &(sapo_mask{s}), sizeof({s})); }} ", .{ found.literal.type_name, mask.?.text, target, found.accessors, target });
            if (aggregated) return;
            try parts.before.appendSlice(parts.arena, "sapo_undefined_check(");
            try parts.end_check(place, column);
        } else if (aggregated) return parts.clear(target);
        try parts.scalar_store(place, "0", null);
    }

    /// The marks of a store of `value` into the scalar `place`: set for an undefined constant,
    /// and else clear.
    fn scalar_store(parts: *Parts, place: Place, value: []const u8, called: ?Call) Allocator.Error!void {
        try parts.call_only(called);
        if (!place.memory and !place.part and !is_tracked(parts.function, place.base)) return;
        const mark: u8 = if (undefined_literal.is_undefined(value)) '1' else '0';
        try parts.after.print(parts.arena, "sapo_undefined_set({s}, {c}); ", .{ place.text(parts.statement), mark });
    }

    fn call_only(parts: *Parts, called: ?Call) Allocator.Error!void {
        if (called) |found| try parts.cross_call(found, null);
    }

    /// The marks of a struct or a union `target` that takes `value`: a place, a
    /// compound literal, or another value, whose marks are clear.
    fn aggregate(parts: *Parts, target: []const u8, value: []const u8) Allocator.Error!void {
        if (whole_place(parts.function, value)) |source| {
            return parts.after.print(parts.arena, "sapo_undefined_copy({s}, {s}); ", .{ target, source });
        }
        if (undefined_literal.compound(value)) |literal| {
            const mask = try undefined_literal.mask(parts.arena, literal.initializer) orelse return parts.clear(target);
            const statement = try undefined_program.mask_statement(parts.arena, target, literal.type_name, mask);
            return parts.after.print(parts.arena, "{s} ", .{statement});
        }
        try parts.clear(target);
    }

    fn clear(parts: *Parts, target: []const u8) Allocator.Error!void {
        try parts.after.print(parts.arena, "sapo_undefined_set({s}, 0); ", .{target});
    }

    /// The marks of a `return` of `value` from a function whose result is a struct or a union:
    /// they go into the holder of its type.
    fn result(parts: *Parts, value: []const u8) Allocator.Error!void {
        const holder = parts.function.result_holder orelse return;
        if (value.len == 0 or call_of(value) != null) return;
        if (whole_place(parts.function, value)) |source| {
            return parts.before.print(parts.arena, "sapo_undefined_copy({s}, {s}); ", .{ holder, source });
        }
        const literal = undefined_literal.compound(value) orelse return;
        const mask = try undefined_literal.mask(parts.arena, literal.initializer) orelse return;
        if (mask.undefined_parts == 0) return;
        try parts.before.print(parts.arena, "{s} ", .{try undefined_program.mask_statement(parts.arena, holder, literal.type_name, mask)});
    }

    /// The marks that cross the call `call`: each struct argument into the holder of its type and
    /// position, and the result's holder into `target`, a struct or a union. A function that the
    /// C does not define writes the places whose address it takes, so their marks clear.
    fn cross_call(parts: *Parts, found: Call, target: ?Place) Allocator.Error!void {
        try parts.move_arguments(found);
        try parts.move_result(found, target);
    }

    /// Writes the marks of each struct argument of `found` into its holder before the call, and
    /// clears the holder after it.
    fn move_arguments(parts: *Parts, found: Call) Allocator.Error!void {
        const program = parts.function.program;
        const scope = parts.function.scope();
        var arguments: undefined_literal.Elements = .{ .text = found.arguments };
        var position: usize = 0;
        while (arguments.next()) |argument| : (position += 1) {
            const text = std.mem.trim(u8, argument, " ");
            if (text.len == 0) continue;
            if (!program.defined.contains(found.name)) try parts.clear_written(text);
            const source = whole_place(parts.function, text) orelse continue;
            const place = undefined_place.place_at(scope, source, 0) orelse continue;
            const type_name = place.type_name orelse continue;
            if (!undefined_program.is_aggregate(&program.types, type_name)) continue;
            const holder = try program.holder(parts.arena, try undefined_program.parameter_key(parts.arena, &program.types, position, type_name)) orelse continue;
            try parts.before.print(parts.arena, "sapo_undefined_copy({s}, {s}); ", .{ holder, source });
            try parts.after.print(parts.arena, "sapo_undefined_set({s}, 0); ", .{holder});
        }
    }

    /// Writes the marks of the result of `found` from its holder into `target`, and clears the
    /// holder.
    fn move_result(parts: *Parts, found: Call, target: ?Place) Allocator.Error!void {
        const program = parts.function.program;
        const result_key = if (program.defined.get(found.name)) |key| key else null;
        const written = target orelse {
            // A result that the caller drops leaves no marks in its holder.
            if (result_key) |key| if (try program.holder(parts.arena, key)) |holder| try parts.after.print(parts.arena, "sapo_undefined_set({s}, 0); ", .{holder});
            return;
        };
        const text = written.text(parts.statement);
        const key = try undefined_program.return_key(parts.arena, &program.types, written.type_name.?);
        const holder = try program.holder(parts.arena, key) orelse return parts.clear(text);
        try parts.after.print(parts.arena, "sapo_undefined_copy({s}, {s}); sapo_undefined_set({s}, 0); ", .{ text, holder, holder });
    }

    /// Clears the marks of what a function that the C does not define can write through
    /// `argument`: the place after `&`, or a tracked local that a macro of zig.h assigns.
    fn clear_written(parts: *Parts, argument: []const u8) Allocator.Error!void {
        const scope = parts.function.scope();
        if (argument[0] == '&') {
            const place = undefined_place.place_at(scope, argument, 1) orelse return;
            if (place.end != argument.len) return;
            return parts.clear(argument[1..]);
        }
        if (c_reader.is_local_name(argument) and is_tracked(parts.function, argument)) try parts.clear(argument);
    }
};

fn is_tracked(function: *const Function, base: ?[]const u8) bool {
    const name = base orelse return false;
    for (function.tracked) |candidate| {
        if (std.mem.eql(u8, candidate, name)) return true;
    }
    return false;
}

/// `value` when the whole of it is one place, `t0` or `(*t3)`, or null.
fn whole_place(function: *const Function, value: []const u8) ?[]const u8 {
    const place = undefined_place.place_at(function.scope(), value, 0) orelse return null;
    if (place.end != value.len) return null;
    return value;
}

/// A call of a function by its name, or through a pointer, `(*t3)(...)`, with an empty name.
pub const Call = struct { name: []const u8, arguments: []const u8 };

/// The call that `text` is, whole, after a `(void)` or before a `;`, or null.
fn call_of(text: []const u8) ?Call {
    var rest = std.mem.trimEnd(u8, text, ";");
    if (std.mem.startsWith(u8, rest, "(void)")) rest = rest["(void)".len..];
    if (rest.len == 0 or rest[rest.len - 1] != ')') return null;
    var name_end: usize = 0;
    while (name_end < rest.len and c_reader.is_identifier_byte(rest[name_end])) name_end += 1;
    var open = name_end;
    if (name_end == 0) {
        if (!std.mem.startsWith(u8, rest, "(*")) return null;
        open = std.mem.indexOf(u8, rest, ")(") orelse return null;
        open += 1;
    }
    if (open >= rest.len or rest[open] != '(') return null;
    if (!encloses(rest, open)) return null;
    return .{ .name = rest[0..name_end], .arguments = rest[open + 1 .. rest.len - 1] };
}

/// Whether the `(` at `open` closes at the end of `text`.
fn encloses(text: []const u8, open: usize) bool {
    var nesting: c_reader.Nesting = .{};
    var depth: usize = 0;
    for (text[open..], open..) |byte, index| {
        _ = nesting.outside(byte);
        if (nesting.in_string) continue;
        if (byte == '(') depth += 1;
        if (byte == ')') {
            depth -= 1;
            if (depth == 0) return index == text.len - 1;
        }
    }
    return false;
}

const MemoryCall = struct {
    kind: enum { set, copy },
    target: []const u8,
    /// The byte of a `memset`, or the source of a copy.
    value: []const u8,
    len: []const u8,
};

/// The `memset`, `memcpy` or `memmove` that `statement` is, alone or under the `if` of a length
/// that is not 0, as in `if (t6.len != 0) memcpy(t6.ptr, t8, t6.len * sizeof(uint8_t));`, or
/// null. The marks of a copy of no bytes change nothing, so they need no `if`.
fn memory_call(statement: []const u8) ?MemoryCall {
    const call = call_of(without_condition(statement)) orelse return null;
    const kind: @FieldType(MemoryCall, "kind") = if (std.mem.eql(u8, call.name, "memset"))
        .set
    else if (std.mem.eql(u8, call.name, "memcpy") or std.mem.eql(u8, call.name, "memmove"))
        .copy
    else
        return null;
    var arguments: undefined_literal.Elements = .{ .text = call.arguments };
    const target = std.mem.trim(u8, arguments.next() orelse return null, " ");
    const value = std.mem.trim(u8, arguments.next() orelse return null, " ");
    const len = std.mem.trim(u8, arguments.next() orelse return null, " ");
    if (arguments.next() != null) return null;
    return .{ .kind = kind, .target = target, .value = value, .len = len };
}

/// The statement that `statement` runs under its `if`, or `statement` when it has no `if`.
fn without_condition(statement: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, statement, "if (")) return statement;
    var depth: usize = 0;
    for (statement, 0..) |byte, index| {
        if (byte == '(') depth += 1;
        if (byte != ')') continue;
        depth -= 1;
        if (depth == 0) return std.mem.trimStart(u8, statement[index + 1 ..], " ");
    }
    return statement;
}

/// The index where the value of `statement` starts: after the `=` of an assignment, or after
/// `return`, or 0 for another statement.
fn value_start(statement: []const u8) usize {
    if (std.mem.startsWith(u8, statement, "return")) return "return".len;
    return if (assignment(statement)) |found| found.value_start else 0;
}

const Assignment = struct { target_end: usize, value_start: usize, compound: bool };

/// The assignment of `statement`: `=` or a compound one such as `|=`, outside brackets, or null.
fn assignment(statement: []const u8) ?Assignment {
    var nesting: c_reader.Nesting = .{};
    for (statement, 0..) |byte, index| {
        if (!nesting.outside(byte) or byte != '=') continue;
        return assignment_at(statement, index);
    }
    return null;
}

/// The assignment whose `=` is at `index`, or null when the `=` is a part of `==`, `!=`, `<=` or
/// `>=`.
fn assignment_at(statement: []const u8, index: usize) ?Assignment {
    if (index == 0 or index + 1 < statement.len and statement[index + 1] == '=') return null;
    const before = statement[index - 1];
    if (before == '!' or before == '=') return null;
    var target_end = index;
    while (target_end > 0 and std.mem.indexOfScalar(u8, "+-*/%&|^<>", statement[target_end - 1]) != null) target_end -= 1;
    const compound = target_end < index;
    if (target_end + 1 == index and (before == '<' or before == '>')) return null;
    return .{ .target_end = std.mem.trimEnd(u8, statement[0..target_end], " ").len, .value_start = index + 1, .compound = compound };
}

// Tests.

const testing = std.testing;

const sample =
    \\struct slice_u8_51 { /* []u8 */
    \\ uint8_t *ptr zig_nonstring;
    \\ size_t len;
    \\};
    \\struct Pair_1491 { /* Pair */
    \\ uint32_t a;
    \\ uint16_t b;
    \\};
    \\#define entry__9 sapo_proof_a
    \\static struct Pair_1491 make__3(struct slice_u8_51 const a0, bool const a1) {
    \\ uint32_t *t2;
    \\ struct Pair_1491 t0;
    \\ uint32_t t5;
    \\ memset(&t0, 0xaa, sizeof(struct Pair_1491));
    \\ t2 = (uint32_t *)&t5;
    \\ return t0;
    \\}
    \\void entry__9(void) {
    \\ struct Pair_1491 t0;
    \\ return;
    \\}
;

fn expect_instrumented(arena: Allocator, function: *const Function, statement: []const u8, before: []const u8, after: []const u8) !void {
    const found = try instrument(arena, function, statement, 7);
    try testing.expectEqualStrings(before, found.before);
    try testing.expectEqualStrings(after, found.after);
}

test "begin takes the marks of each struct parameter, and starts the run of an entry" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var program = try undefined_program.read(arena, sample);
    _, const first = try Function.begin(arena, &program, "make__3", "static struct Pair_1491 make__3(struct slice_u8_51 const a0, bool const a1) {");
    try testing.expectEqualStrings("SAPO_UNDEFINED(sapo_undefined_copy(a0, sapo_undefined_holder_1);) ", first);
    _, const entry = try Function.begin(arena, &program, "entry__9", "void entry__9(void) {");
    try testing.expectEqualStrings("SAPO_UNDEFINED(sapo_undefined_begin();) ", entry);
}

test "instrument checks scalar reads, and sets, clears and copies the marks of what a statement writes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var program = try undefined_program.read(arena, sample);
    var function, _ = try Function.begin(arena, &program, "make__3", "static struct Pair_1491 make__3(struct slice_u8_51 const a0, bool const a1) {");
    try function.add_local(arena, .{ .name = "t2", .type_name = "uint32_t *" });
    try function.add_local(arena, .{ .name = "t0", .type_name = "struct Pair_1491" });
    try function.add_local(arena, .{ .name = "t5", .type_name = "uint32_t" });
    try function.add_local(arena, .{ .name = "t6", .type_name = "uint32_t" });
    try expect_instrumented(arena, &function, "memset(&t0, 0xaa, sizeof(struct Pair_1491));", "", "SAPO_UNDEFINED(sapo_undefined_set_range(&t0, sizeof(struct Pair_1491), 1);) ");
    try expect_instrumented(arena, &function, "memset(t2, 0, t6);", "", "SAPO_UNDEFINED(sapo_undefined_set_range(t2, t6, 0);) ");
    try expect_instrumented(arena, &function, "t6 = (*t2) + t5;", "SAPO_UNDEFINED(sapo_undefined_check((*t2), \"undefined|7|a read of undefined memory\"); " ++
        "sapo_undefined_check(t5, \"undefined|7|a read of undefined memory\");) ", "");
    try expect_instrumented(arena, &function, "(*t2) = UINT32_C(0xaaaaaaaa);", "", "SAPO_UNDEFINED(sapo_undefined_set((*t2), 1);) ");
    try expect_instrumented(arena, &function, "t0.a = t6;", "", "SAPO_UNDEFINED(sapo_undefined_set(t0.a, 0);) ");
    try expect_instrumented(arena, &function, "t5 |= t0.a;", "SAPO_UNDEFINED(sapo_undefined_check(t5, \"undefined|7|a read of undefined memory\"); " ++
        "sapo_undefined_check(t0.a, \"undefined|7|a read of undefined memory\");) ", "SAPO_UNDEFINED(sapo_undefined_set(t5, 0);) ");
    try expect_instrumented(arena, &function, "t0 = (struct Pair_1491){UINT32_C(0xaaaaaaaa),UINT16_C(3)};", "", "SAPO_UNDEFINED({ struct Pair_1491 const sapo_mask = {UINT32_C(0xaaaaaaaa),0}; sapo_undefined_from_mask(&(t0), &sapo_mask, sizeof(t0)); }) ");
    try expect_instrumented(arena, &function, "t6 = (struct arr_2){{UINT32_C(7),UINT32_C(0xaaaaaaaa)}}.array[a1];", "SAPO_UNDEFINED({ struct arr_2 const sapo_mask = {{0,UINT32_C(0xaaaaaaaa)}}; " ++
        "sapo_undefined_from_mask(&(t6), &(sapo_mask.array[a1]), sizeof(t6)); } sapo_undefined_check(t6, \"undefined|7|a read of undefined memory\");) ", "");
    try expect_instrumented(arena, &function, "t0 = (struct arr_1){{{UINT32_C(0xaaaaaaaa),UINT16_C(3)}}}.array[a1];", "", "SAPO_UNDEFINED({ struct arr_1 const sapo_mask = {{{UINT32_C(0xaaaaaaaa),0}}}; " ++
        "sapo_undefined_from_mask(&(t0), &(sapo_mask.array[a1]), sizeof(t0)); }) ");
    try expect_instrumented(arena, &function, "t0 = (struct arr_1){{{UINT32_C(1),UINT16_C(3)}}}.array[a1];", "", "SAPO_UNDEFINED(sapo_undefined_set(t0, 0);) ");
    try expect_instrumented(arena, &function, "return t0;", "SAPO_UNDEFINED(sapo_undefined_copy(sapo_undefined_holder_0, t0);) ", "");
    try expect_instrumented(arena, &function, "if (a1) {", "", "");
    try expect_instrumented(arena, &function, "goto zig_block_0;", "", "");
    try expect_instrumented(arena, &function, "return a1 ? t5 : t6;", "SAPO_UNDEFINED(sapo_undefined_check_when(a1, t5, \"undefined|7|a read of undefined memory\");) ", "");
    try expect_instrumented(arena, &function, "t6 = a1 ? t5 : t0.a;", "SAPO_UNDEFINED(sapo_undefined_check_when(a1, t5, \"undefined|7|a read of undefined memory\"); " ++
        "sapo_undefined_check_when(!(a1), t0.a, \"undefined|7|a read of undefined memory\");) ", "");
}

test "instrument moves marks across a call, and clears what a helper of zig.h writes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var program = try undefined_program.read(arena, sample);
    var function, _ = try Function.begin(arena, &program, "entry__9", "void entry__9(void) {");
    try function.add_local(arena, .{ .name = "t0", .type_name = "struct Pair_1491" });
    try function.add_local(arena, .{ .name = "t1", .type_name = "struct slice_u8_51" });
    try function.add_local(arena, .{ .name = "t3", .type_name = "struct tuple_2" });
    try expect_instrumented(arena, &function, "t0 = make__3(t1, true);", "SAPO_UNDEFINED(sapo_undefined_copy(sapo_undefined_holder_1, t1);) ", "SAPO_UNDEFINED(sapo_undefined_set(sapo_undefined_holder_1, 0); sapo_undefined_copy(t0, sapo_undefined_holder_0); sapo_undefined_set(sapo_undefined_holder_0, 0);) ");
    try expect_instrumented(arena, &function, "(void)make__3(t1, false);", "SAPO_UNDEFINED(sapo_undefined_copy(sapo_undefined_holder_1, t1);) ", "SAPO_UNDEFINED(sapo_undefined_set(sapo_undefined_holder_1, 0); sapo_undefined_set(sapo_undefined_holder_0, 0);) ");
    try expect_instrumented(arena, &function, "t0.a = zig_addo_u32(&t0.b, t0.a, UINT32_C(1));", "SAPO_UNDEFINED(sapo_undefined_check(t0.a, \"undefined|7|a read of undefined memory\");) ", "SAPO_UNDEFINED(sapo_undefined_set(t0.b, 0); sapo_undefined_set(t0.a, 0);) ");
    try expect_instrumented(arena, &function, "memcpy(&t0, &t1, 6);", "", "SAPO_UNDEFINED(sapo_undefined_copy_range(&t0, &t1, 6);) ");
    try expect_instrumented(arena, &function, "if (t1.len != 0) memcpy(t1.ptr, t2, t1.len * sizeof(uint8_t));", "SAPO_UNDEFINED(sapo_undefined_check(t1.len, " ++
        "\"undefined|7|a read of undefined memory\"); sapo_undefined_check(t1.len, \"undefined|7|a read of undefined memory\");) ", "SAPO_UNDEFINED(sapo_undefined_copy_range(t1.ptr, t2, t1.len * sizeof(uint8_t));) ");
}
