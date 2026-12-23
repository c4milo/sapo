//! Reads the safety checks that Zig's LLVM backend writes and its C backend leaves out (decision
//! 63). Zig 0.16.0's C backend cannot test a number against the names of an enum, or an error
//! against a set, so the C holds no check at such a place, and no sign that one is missing. The
//! build compiles the proofs to LLVM IR too, which holds each check:
//!
//! - `call fastcc i1 @__zig_is_named_enum_value_<enum>(i8 %2), !dbg !41`, where the function of that
//!   name is a `switch` over the legal numbers.
//! - `switch i16 %3, label %Invalid [`, a line `i16 <error>, label %Valid` for each error of the set,
//!   and `], !dbg !41`.
//!
//! The metadata gives the place of each check, and the name of each error's number.

const std = @import("std");
const Allocator = std.mem.Allocator;
const llvm_ir_types = @import("llvm_ir_types.zig");

/// The deepest chain of scopes from a place to its function.
const scopes_max = 1024;

const named_prefix = "__zig_is_named_enum_value_";

/// The kind of the metadata of a function.
pub const function_kind = "!DISubprogram(";

pub const Error = error{IrMalformed} || Allocator.Error;

/// A place in a Zig function, as the C backend writes it in `/* file:<line>:<column> */`.
pub const Place = struct {
    /// The fully qualified name of the function, such as `text.word.kind_of`.
    function: []const u8,
    /// The line, counted from 1 at the line that declares the function.
    line: u32,
    column: u32,
};

/// The legal numbers of an enum, each as the bits of its tag, which has `bits` bits.
pub const Names = struct {
    values: []const u128,
    bits: u16,
};

/// A check that a value of the enum `type_name` has a name.
pub const EnumCheck = struct {
    place: Place,
    type_name: []const u8,
    names: Names,
};

/// A check that an error is one of `errors`, their names.
pub const ErrorCheck = struct {
    place: Place,
    errors: []const []const u8,
};

pub const Checks = struct {
    enums: []const EnumCheck = &.{},
    errors: []const ErrorCheck = &.{},
    /// The fully qualified names of the functions of the IR. LLVM drops a function that no proof
    /// reaches.
    functions: []const []const u8 = &.{},
    /// The Zig types of those functions.
    types: llvm_ir_types.Types = .{},
};

/// The checks of `text`, the LLVM IR of a proof build.
pub fn read(arena: Allocator, text: []const u8) Error!Checks {
    var reader: Reader = .{ .arena = arena, .lines = std.mem.splitScalar(u8, text, '\n') };
    while (reader.lines.next()) |line| try reader.read_line(line);
    if (reader.functions == 0) return error.IrMalformed;
    return reader.checks();
}

/// A check as its instruction gives it: the number of its place, and what the metadata completes.
const EnumCall = struct { type_name: []const u8, place: u32 };
const ErrorSwitch = struct { numbers: []const u128, place: u32 };

const Reader = struct {
    arena: Allocator,
    lines: std.mem.SplitIterator(u8, .scalar),
    /// The functions that the IR defines.
    functions: usize = 0,
    names: std.StringHashMapUnmanaged(Names) = .empty,
    calls: std.ArrayList(EnumCall) = .empty,
    switches: std.ArrayList(ErrorSwitch) = .empty,
    /// The text of each `!<number> = <text>`.
    metadata: std.AutoHashMapUnmanaged(u32, []const u8) = .empty,
    /// The names of the errors by number, once the reader needs them.
    errors: std.AutoHashMapUnmanaged(u128, []const u8) = .empty,
    types: llvm_ir_types.Types = .{},

    fn read_line(reader: *Reader, line: []const u8) Error!void {
        if (std.mem.startsWith(u8, line, "!")) return reader.read_metadata(line);
        if (std.mem.startsWith(u8, line, "@")) return llvm_ir_types.read_pointer(reader.arena, &reader.types, line);
        const is_definition = std.mem.startsWith(u8, line, "define ");
        if (is_definition) reader.functions += 1;
        if (std.mem.indexOf(u8, line, named_prefix)) |at| {
            const type_name = try symbol_at(reader.arena, line, at);
            const name = type_name[named_prefix.len..];
            if (is_definition) return reader.names.put(reader.arena, name, try reader.read_names());
            return reader.calls.append(reader.arena, .{ .type_name = name, .place = try place_of(line) });
        }
        if (std.mem.indexOf(u8, line, ", label %Invalid") == null) return;
        if (!std.mem.startsWith(u8, std.mem.trimStart(u8, line, " "), "switch i")) return;
        const cases = try reader.read_cases();
        try reader.switches.append(reader.arena, .{ .numbers = cases.values, .place = try place_of(cases.last) });
    }

    /// `!<number> = <text>`. A line of another form, such as `!llvm.ident = !{!0}`, holds no number.
    fn read_metadata(reader: *Reader, line: []const u8) Error!void {
        const split = std.mem.indexOf(u8, line, " = ") orelse return;
        const number = std.fmt.parseInt(u32, line[1..split], 10) catch return;
        try reader.metadata.put(reader.arena, number, line[split + " = ".len ..]);
    }

    /// The legal numbers that the body of a function of an enum's names holds.
    fn read_names(reader: *Reader) Error!Names {
        const head = std.mem.trimStart(u8, reader.lines.next() orelse return error.IrMalformed, " ");
        if (!std.mem.startsWith(u8, head, "switch i")) return error.IrMalformed;
        const bits = between(head, "switch i", " ") orelse return error.IrMalformed;
        const cases = try reader.read_cases();
        return .{ .values = cases.values, .bits = std.fmt.parseInt(u16, bits, 10) catch return error.IrMalformed };
    }

    const Cases = struct { values: []const u128, last: []const u8 };

    /// The numbers of the lines `i8 <number>, label %2` up to the line that starts with `]`, and
    /// that line. The IR writes a number with its sign, and the bits of `i128` keep it.
    fn read_cases(reader: *Reader) Error!Cases {
        var values: std.ArrayList(u128) = .empty;
        while (reader.lines.next()) |line| {
            const case = std.mem.trimStart(u8, line, " ");
            if (std.mem.startsWith(u8, case, "]")) return .{ .values = values.items, .last = case };
            const number = between(case, " ", ",") orelse return error.IrMalformed;
            try values.append(reader.arena, try value_of(number));
        }
        return error.IrMalformed;
    }

    fn checks(reader: *Reader) Error!Checks {
        const enums = try reader.arena.alloc(EnumCheck, reader.calls.items.len);
        for (enums, reader.calls.items) |*check, call| check.* = .{
            .place = try reader.place(call.place),
            .type_name = call.type_name,
            .names = reader.names.get(call.type_name) orelse return error.IrMalformed,
        };
        const errors = try reader.arena.alloc(ErrorCheck, reader.switches.items.len);
        for (errors, reader.switches.items) |*check, given| check.* = .{
            .place = try reader.place(given.place),
            .errors = try reader.error_names(given.numbers),
        };
        var functions: std.ArrayList([]const u8) = .empty;
        var texts = reader.metadata.valueIterator();
        while (texts.next()) |text| {
            if (std.mem.indexOf(u8, text.*, function_kind) != null) try functions.append(reader.arena, try function_name(reader.arena, text.*));
        }
        reader.types.metadata = reader.metadata;
        return .{ .enums = enums, .errors = errors, .functions = functions.items, .types = reader.types };
    }

    /// The place of `!DILocation(line: 7, column: 22, scope: !40)`: the scope is a block of a
    /// function, a block inside it, or the function.
    fn place(reader: *Reader, number: u32) Error!Place {
        const location = reader.metadata.get(number) orelse return error.IrMalformed;
        var scope = try field_number(location, "scope: !");
        for (0..scopes_max) |_| {
            const text = reader.metadata.get(scope) orelse return error.IrMalformed;
            if (std.mem.indexOf(u8, text, function_kind) == null) {
                scope = try field_number(text, "scope: !");
                continue;
            }
            const name = try function_name(reader.arena, text);
            const line = try field_number(location, "line: ");
            const first = try field_number(text, "line: ");
            if (line < first) return error.IrMalformed;
            return .{ .function = name, .line = line - first + 1, .column = try field_number(location, "column: ") };
        }
        return error.IrMalformed;
    }

    /// The names of the errors of `numbers`. The IR lists each error of the build as a value of the
    /// enumeration `anyerror`, as `!DIEnumerator(name: "error.One", value: 1, isUnsigned: true)`.
    fn error_names(reader: *Reader, numbers: []const u128) Error![]const []const u8 {
        if (reader.errors.count() == 0) try reader.read_errors();
        const names = try reader.arena.alloc([]const u8, numbers.len);
        for (names, numbers) |*name, number| name.* = reader.errors.get(number) orelse return error.IrMalformed;
        return names;
    }

    fn read_errors(reader: *Reader) Error!void {
        var texts = reader.metadata.valueIterator();
        const elements = while (texts.next()) |text| {
            if (std.mem.indexOf(u8, text.*, "tag: DW_TAG_enumeration_type, name: \"anyerror\",") != null) break try field_number(text.*, "elements: !");
        } else return error.IrMalformed;
        const list = reader.metadata.get(elements) orelse return error.IrMalformed;
        var parts = std.mem.splitScalar(u8, std.mem.trim(u8, list, "!{}"), ',');
        while (parts.next()) |part| {
            const number = std.fmt.parseInt(u32, std.mem.trim(u8, part, " !"), 10) catch return error.IrMalformed;
            const element = reader.metadata.get(number) orelse return error.IrMalformed;
            const name = try field_text(reader.arena, element, "name: \"") orelse return error.IrMalformed;
            const prefix = "error.";
            if (!std.mem.startsWith(u8, name, prefix)) continue;
            try reader.errors.put(reader.arena, try field_number(element, "value: "), try bare_name(reader.arena, name[prefix.len..]));
        }
    }
};

/// The fully qualified name of the function of `text`, its `!DISubprogram(`.
pub fn function_name(arena: Allocator, text: []const u8) Error![]const u8 {
    return try field_text(arena, text, "linkageName: \"") orelse
        try field_text(arena, text, "name: \"") orelse error.IrMalformed;
}

/// The bits of a number of the IR, which writes a number of one bit as `true` or `false`.
fn value_of(number: []const u8) Error!u128 {
    if (std.mem.eql(u8, number, "true")) return 1;
    if (std.mem.eql(u8, number, "false")) return 0;
    return @bitCast(std.fmt.parseInt(i128, number, 10) catch return error.IrMalformed);
}

/// The name of the symbol that starts at `at` in `line`: `@name(` or `@"name"(`, whose quoted form
/// holds `\22` for a byte.
fn symbol_at(arena: Allocator, line: []const u8, at: usize) Error![]const u8 {
    if (at > 0 and line[at - 1] == '"') return unquoted(arena, line[at..]);
    const end = std.mem.indexOfScalarPos(u8, line, at, '(') orelse return error.IrMalformed;
    return line[at..end];
}

/// The symbol at the start of `text`, after its `@`: a bare name up to a space or a comma, or a
/// quoted one.
pub fn symbol_of(arena: Allocator, text: []const u8) Error![]const u8 {
    if (std.mem.startsWith(u8, text, "\"")) return unquoted(arena, text[1..]);
    return text[0 .. std.mem.indexOfAny(u8, text, " ,") orelse text.len];
}

/// The text up to the closing `"`, with each `\\` as `\` and each other `\<two hexadecimal digits>`
/// as its byte.
fn unquoted(arena: Allocator, text: []const u8) Error![]const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < text.len) : (index += 1) {
        if (text[index] == '"') return bytes.items;
        if (text[index] != '\\') {
            try bytes.append(arena, text[index]);
            continue;
        }
        if (std.mem.startsWith(u8, text[index..], "\\\\")) {
            try bytes.append(arena, '\\');
            index += 1;
            continue;
        }
        if (index + 2 >= text.len) return error.IrMalformed;
        try bytes.append(arena, std.fmt.parseInt(u8, text[index + 1 ..][0..2], 16) catch return error.IrMalformed);
        index += 2;
    }
    return error.IrMalformed;
}

/// `name` without the quotes of Zig: the IR writes an error whose name is no identifier as
/// `error.@"7z"`.
fn bare_name(arena: Allocator, name: []const u8) Error![]const u8 {
    if (!std.mem.startsWith(u8, name, "@\"")) return name;
    return std.zig.string_literal.parseAlloc(arena, name[1..]) catch |failure| switch (failure) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidLiteral => error.IrMalformed,
    };
}

/// The number of the place of an instruction, from its `!dbg !<number>`.
fn place_of(line: []const u8) Error!u32 {
    return field_number(line, "!dbg !");
}

/// The number after the first `field` of `text`.
pub fn field_number(text: []const u8, field: []const u8) Error!u32 {
    const start = (std.mem.indexOf(u8, text, field) orelse return error.IrMalformed) + field.len;
    var end = start;
    while (end < text.len and std.ascii.isDigit(text[end])) end += 1;
    return std.fmt.parseInt(u32, text[start..end], 10) catch error.IrMalformed;
}

/// The string after the first `field` of `text`, which ends with its opening `"`, or null.
pub fn field_text(arena: Allocator, text: []const u8, field: []const u8) Error!?[]const u8 {
    const start = std.mem.indexOf(u8, text, field) orelse return null;
    return try unquoted(arena, text[start + field.len ..]);
}

/// The text between the first `prefix` of `text` and the next `suffix`, or null.
fn between(text: []const u8, prefix: []const u8, suffix: []const u8) ?[]const u8 {
    const start = (std.mem.indexOf(u8, text, prefix) orelse return null) + prefix.len;
    const end = std.mem.indexOfPos(u8, text, start, suffix) orelse return null;
    return text[start..end];
}

const testing = std.testing;

const fixture =
    \\define internal fastcc i8 @text.day(i8 %0) #0 !dbg !5 {
    \\  %2 = call fastcc i1 @"__zig_is_named_enum_value_text.Of(\22a\22)"(i8 %1), !dbg !9
    \\  switch i16 %3, label %Invalid4 [
    \\    i16 2, label %Valid5
    \\    i16 3, label %Valid5
    \\  ], !dbg !10
    \\}
    \\define internal fastcc i1 @"__zig_is_named_enum_value_text.Of(\22a\22)"(i8 %0) #1 {
    \\  switch i8 %0, label %3 [
    \\    i8 -3, label %2
    \\    i8 7, label %2
    \\  ]
    \\}
    \\!llvm.ident = !{!0}
    \\!5 = distinct !DISubprogram(name: "day", linkageName: "text.day", scope: !1, file: !1, line: 4)
    \\!6 = !DILexicalBlock(scope: !5, file: !1, line: 5, column: 3)
    \\!9 = !DILocation(line: 7, column: 22, scope: !6)
    \\!10 = !DILocation(line: 8, column: 5, scope: !5)
    \\!11 = !DICompositeType(tag: DW_TAG_enumeration_type, name: "anyerror", size: 16, elements: !12)
    \\!12 = !{!13, !14, !15, !16}
    \\!13 = !DIEnumerator(name: "null", value: 0, isUnsigned: true)
    \\!14 = !DIEnumerator(name: "error.One", value: 1, isUnsigned: true)
    \\!15 = !DIEnumerator(name: "error.Two", value: 2, isUnsigned: true)
    \\!16 = !DIEnumerator(name: "error.@\22Not \\\22it\22", value: 3, isUnsigned: true)
;

test "read gives the place and the legal values of each check" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const checks = try read(arena_state.allocator(), fixture);
    try testing.expectEqual(1, checks.enums.len);
    const named = checks.enums[0];
    try testing.expectEqualDeep(Place{ .function = "text.day", .line = 4, .column = 22 }, named.place);
    try testing.expectEqualStrings("text.Of(\"a\")", named.type_name);
    try testing.expectEqual(8, named.names.bits);
    try testing.expectEqualSlices(u128, &.{ @bitCast(@as(i128, -3)), 7 }, named.names.values);
    try testing.expectEqual(1, checks.errors.len);
    try testing.expectEqualDeep(Place{ .function = "text.day", .line = 5, .column = 5 }, checks.errors[0].place);
    try testing.expectEqualStrings("Two", checks.errors[0].errors[0]);
    try testing.expectEqual(1, checks.functions.len);
    try testing.expectEqualStrings("text.day", checks.functions[0]);
    try testing.expectEqualStrings("Not \"it", checks.errors[0].errors[1]);
}

test "read takes the numbers of a tag of one bit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const checks = try read(arena_state.allocator(),
        \\define internal fastcc i1 @__zig_is_named_enum_value_a.Bit(i1 %0) #1 {
        \\  switch i1 %0, label %3 [
        \\    i1 true, label %2
        \\    i1 false, label %2
        \\  ]
        \\}
        \\  %2 = call fastcc i1 @__zig_is_named_enum_value_a.Bit(i1 %1), !dbg !2
        \\!1 = distinct !DISubprogram(name: "f", scope: !0, file: !0, line: 4)
        \\!2 = !DILocation(line: 4, column: 2, scope: !1)
    );
    try testing.expectEqualSlices(u128, &.{ 1, 0 }, checks.enums[0].names.values);
    try testing.expectEqualDeep(Place{ .function = "f", .line = 1, .column = 2 }, checks.enums[0].place);
}

test "read refuses an IR that lacks what a check needs" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectError(error.IrMalformed, read(arena, ""));
    try testing.expectEqual(0, (try read(arena, "define void @a() {\n}\n")).enums.len);
    for ([_][]const u8{
        "define internal fastcc i1 @\"__zig", "!5 = ", "!6 = ", "!9 = ", "!10 = ", "!11 = ", "!12 = ", "!16 = ", "    i8 7", "  switch i8",
    }) |line| {
        const at = std.mem.indexOf(u8, fixture, line).?;
        const cut = try std.mem.concat(arena, u8, &.{ fixture[0..at], "x", fixture[at..] });
        try testing.expectError(error.IrMalformed, read(arena, cut));
    }
}
