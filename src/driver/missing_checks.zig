//! Places the safety checks that the C leaves out at their statements in the C (decision 63).
//!
//! `llvm_ir.zig` gives each check that Zig puts in the program, at a function, a line and a
//! column. The C backend writes `/* file:<line>:<column> */` for the same place, so the two
//! compiles join there, and an enum joins by its name too, which the C holds in the comment of its
//! typedef. The statement at the place tells what Zig checks:
//!
//! - `t1 = a0;` or `t1 = (enum__a_Day_5)a0;`, where `t1` is a local of the enum: the number of an
//!   `@enumFromInt`. The check follows the statement.
//! - `zig_tagName_a_Day__7(t1)`: the value of a `@tagName`.
//! - `switch (t1) {`, and `goto zig_switch_4_loop;` of a `continue` to a labeled switch: the value
//!   of a `switch` with an `else`, which has no other sign in the C that some values are corrupt.
//! - `t2 = t1;` of two errors, or `memcpy(&t2, &t1, 4);` of two error unions: an `@errorCast`.
//!
//! A check whose statement this file does not find must not pass in silence. It becomes a check
//! that fails, at its place in the C, or at the start of its function where the C lacks the place.
//! A function of the C that the IR lacks gets one too. LLVM drops a function that no proof reaches,
//! so a proof that reaches the check reaches code whose checks sapo does not know.

const std = @import("std");
const Allocator = std.mem.Allocator;
const c_text = @import("c_text.zig");
const llvm_ir = @import("llvm_ir.zig");
const names = @import("missing_checks_names.zig");
const marks = @import("marks.zig");
const conditions = @import("missing_checks_condition.zig");
const statement_reader = @import("missing_checks_statement.zig");
const Site = @import("missing_checks_site.zig").Site;

/// A property to put at a statement: its C condition, its check name and its message.
pub const Check = struct {
    condition: []const u8,
    name: []const u8,
    message: []const u8,
};

/// The checks to put before and after one line of the C.
pub const Placed = struct {
    before: []const Check = &.{},
    after: []const Check = &.{},
};

/// The checks by the index of their line in the C, counted from 0.
pub const Placement = std.AutoHashMapUnmanaged(usize, Placed);

const invalid_enum_value = "invalid_enum_value";
const invalid_error_code = "invalid_error_code";
const corrupt_switch = "corrupt_switch";
/// The check of a function of the C that the IR lacks.
const missing_checks = "missing_checks";

/// The functions that the C backend writes itself, which no Zig source holds: the `@tagName` of an
/// enum, and the wrapper of a `@call` with `.never_inline` or `.never_tail`, which only calls its
/// function. So none of them lacks a check.
const backend_prefixes = [_][]const u8{ "zig_tagName_", "zig_never_inline_", "zig_never_tail_" };

/// Where the checks of `found` go in `text`, the C of the same proof build.
pub fn place(arena: Allocator, text: []const u8, found: llvm_ir.Checks) Allocator.Error!Placement {
    var placer: Placer = .{ .arena = arena };
    for (found.functions) |name| _ = try placer.functions.sites_of(arena, name);
    try placer.add_sites(found);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| : (placer.index += 1) try placer.read_line(line);
    try placer.fail_the_rest();
    return placer.placement;
}

/// The C of `checks`, each followed by a space, at the Zig column `column`.
pub fn properties(arena: Allocator, checks: []const Check, column: u32) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (checks) |check| {
        try out.print(arena, "__CPROVER_assert({s}, \"{s}|{d}|{s}\"); __CPROVER_assume({s}); ", .{ check.condition, check.name, column, check.message, check.condition });
    }
    return out.items;
}

fn is_of_backend(name: []const u8) bool {
    for (backend_prefixes) |prefix| {
        if (std.mem.startsWith(u8, name, prefix)) return true;
    }
    return false;
}

/// An inline block of the C: the id of the label that ends it, and the place of its call.
const Frame = struct { block_id: u32, call: marks.Place };

const Placer = struct {
    arena: Allocator,
    placement: Placement = .empty,
    sites: std.ArrayList(Site) = .empty,
    /// The functions of the IR, with the indices of the sites of each one.
    functions: names.Functions = .{},
    enums: std.StringHashMapUnmanaged(names.EnumType) = .empty,
    /// The errors that the C names, as `zig_error_One`.
    errors: conditions.Errors = .empty,
    /// The index of the line that the placer reads.
    index: usize = 0,
    in_function: bool = false,
    /// The sites of the function that the placer is in, and of each function inlined in it.
    held: std.ArrayList(usize) = .empty,
    variables: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The operand of each labeled switch of the function, by its label, and the label that waits
    /// for its switch.
    loops: std.StringHashMapUnmanaged([]const u8) = .empty,
    label: ?[]const u8 = null,
    at: marks.Place = .{},
    frames: std.ArrayList(Frame) = .empty,
    /// One past the largest id of a block that the function named so far.
    block_id_next: u32 = 0,

    fn add_sites(placer: *Placer, found: llvm_ir.Checks) Allocator.Error!void {
        for (found.enums) |check| try placer.add_site(check.place, .{ .names = .{
            .type_name = try names.without_numbers(placer.arena, check.type_name),
            .values = check.names,
        } });
        for (found.errors) |check| try placer.add_site(check.place, .{ .errors = check.errors });
    }

    fn add_site(placer: *Placer, at: llvm_ir.Place, values: Site.Legal) Allocator.Error!void {
        const sites = try placer.functions.sites_of(placer.arena, at.function);
        const place_in_function: marks.Place = .{ .line = at.line, .column = at.column };
        for (sites.items) |known| {
            const site = &placer.sites.items[known];
            if (!site.is_same(place_in_function, values)) continue;
            site.count += 1;
            return;
        }
        try sites.append(placer.arena, placer.sites.items.len);
        try placer.sites.append(placer.arena, .{ .at = place_in_function, .legal = values });
    }

    fn read_line(placer: *Placer, line: []const u8) Allocator.Error!void {
        if (!placer.in_function) {
            if (c_text.function_name(line)) |name| return placer.begin_function(line, name);
            return placer.read_declaration(line);
        }
        if (std.mem.eql(u8, line, "}")) {
            placer.in_function = false;
            return;
        }
        if (c_text.local_of_line(line)) |local| return placer.variables.put(placer.arena, local.name, local.type_name);
        const text = std.mem.trimStart(u8, line, " ");
        if (!try placer.read_mark(text)) try placer.read_statement(text);
    }

    /// Reads the typedef of an enum, `typedef uint8_t enum__a_Day_5; /* a.Day */`, or the value of
    /// an error, ` zig_error_One = 1u,`.
    fn read_declaration(placer: *Placer, line: []const u8) Allocator.Error!void {
        const error_prefix = " zig_error_";
        if (std.mem.startsWith(u8, line, error_prefix)) {
            const end = std.mem.indexOf(u8, line, " = ") orelse return;
            return placer.errors.put(placer.arena, line[1..end], {});
        }
        const given = try names.enum_of_typedef(placer.arena, line) orelse return;
        try placer.enums.put(placer.arena, given.c_name, given);
    }

    fn begin_function(placer: *Placer, line: []const u8, name: []const u8) Allocator.Error!void {
        placer.in_function = true;
        placer.held.clearRetainingCapacity();
        placer.variables.clearRetainingCapacity();
        placer.loops.clearRetainingCapacity();
        placer.frames.clearRetainingCapacity();
        placer.at = .{};
        placer.block_id_next = 0;
        const sites = try placer.functions.sites_of_c_name(placer.arena, name);
        if (sites == null and !is_of_backend(name)) {
            try placer.put(placer.index, .after, .{ .condition = "0", .name = missing_checks, .message = "sapo cannot read the safety checks of this function" });
        }
        try placer.hold(sites orelse &.{});
        const parameters = try c_text.parameters(placer.arena, .{ .name = name, .definition = line, .lines = &.{} });
        for (parameters) |parameter| try placer.variables.put(placer.arena, parameter.name, parameter.type_name);
    }

    /// Adds `sites`, those of the C function that the placer is in or of one inlined in it.
    fn hold(placer: *Placer, sites: []const usize) Allocator.Error!void {
        for (sites) |site| {
            if (std.mem.indexOfScalar(usize, placer.held.items, site) != null) continue;
            try placer.held.append(placer.arena, site);
            try placer.sites.items[site].functions.append(placer.arena, placer.index);
        }
    }

    /// Reads a comment or a label that moves the place, and returns whether `text` is one. The rules
    /// of an inline block are those of `lines.Mapper`.
    fn read_mark(placer: *Placer, text: []const u8) Allocator.Error!bool {
        const mark = marks.read(text) orelse {
            if (marks.goto_id(text)) |id| placer.block_id_next = @max(placer.block_id_next, id + 1);
            return false;
        };
        switch (mark) {
            .place => |at| try placer.move(at),
            .inline_block => |name| {
                try placer.frames.append(placer.arena, .{ .block_id = placer.block_id_next, .call = placer.at });
                placer.block_id_next += 1;
                const sites = placer.functions.map.get(try names.of_function(placer.arena, name));
                if (sites) |list| try placer.hold(list.items);
            },
            .label => |id| placer.end_blocks(id),
            .malformed => {},
        }
        return true;
    }

    /// Moves to the place `at`, and notes it for each of its sites.
    fn move(placer: *Placer, at: marks.Place) Allocator.Error!void {
        placer.at = at;
        for (placer.held.items) |held| {
            const site = &placer.sites.items[held];
            if (site.is_at(at)) try site.add_place(placer.arena, placer.index);
        }
    }

    /// Ends the inline blocks that the label of block `id` ends.
    fn end_blocks(placer: *Placer, id: u32) void {
        placer.block_id_next = @max(placer.block_id_next, id + 1);
        while (placer.frames.getLastOrNull()) |frame| {
            if (id > frame.block_id) return;
            placer.at = frame.call;
            _ = placer.frames.pop();
            if (id == frame.block_id) return;
        }
    }

    fn read_statement(placer: *Placer, text: []const u8) Allocator.Error!void {
        const statement = statement_reader.read(text) orelse return;
        switch (statement) {
            .switch_label => |label| placer.label = label,
            .switch_start => |operand| {
                if (placer.label) |label| try placer.loops.put(placer.arena, label, operand);
                placer.label = null;
                try placer.check_enum(operand, corrupt_switch, .before);
            },
            .switch_again => |label| try placer.check_enum(placer.loops.get(label) orelse return, corrupt_switch, .before),
            .tag_name => |operand| try placer.check_enum(operand, invalid_enum_value, .before),
            .copy => |given| try placer.read_copy(given.target, given.source),
        }
    }

    /// Reads a copy of `source`, or of an expression with no name, to the local `target`. A copy of
    /// an enum to the same enum makes no value, so it takes no check.
    fn read_copy(placer: *Placer, target: []const u8, source: []const u8) Allocator.Error!void {
        const type_name = placer.variables.get(target) orelse return;
        if (!placer.enums.contains(type_name)) return placer.check_error(target, type_name);
        const from = placer.variables.get(source) orelse "";
        if (!std.mem.eql(u8, from, type_name)) try placer.check_enum(target, invalid_enum_value, .after);
    }

    const Side = enum { before, after };

    /// Puts the check of an enum at the statement, when the IR has one here for the type of
    /// `operand`. Two sites of one place and one type name can differ in their values, since the
    /// name lacks the numbers of the type: then neither is placed, and both fail.
    fn check_enum(placer: *Placer, operand: []const u8, name: []const u8, side: Side) Allocator.Error!void {
        const type_name = placer.variables.get(operand) orelse return;
        const enum_type = placer.enums.get(type_name) orelse return;
        var here: std.ArrayList(*Site) = .empty;
        for (placer.held.items) |held| {
            const site = &placer.sites.items[held];
            if (site.is_at(placer.at) and is_of(site, enum_type)) try here.append(placer.arena, site);
        }
        if (here.items.len != 1) return;
        const values = here.items[0].legal.names.values;
        const condition = try conditions.of_enum(placer.arena, operand, values, enum_type.is_signed) orelse return;
        try here.items[0].check_place(placer.arena, placer.index);
        const message = if (std.mem.eql(u8, name, corrupt_switch)) "switch on corrupt value" else "invalid enum value";
        try placer.put(placer.index, side, .{ .condition = condition, .name = name, .message = message });
    }

    /// Puts the check of an `@errorCast` after the copy of an error or of an error union to `target`.
    /// C keeps an error in a `uint16_t`, as it keeps a `u16`, so a copy of a `u16` at the place of an
    /// `@errorCast` gets the check too: it can fail there with no fault, and never passes one.
    fn check_error(placer: *Placer, target: []const u8, type_name: []const u8) Allocator.Error!void {
        const is_union = std.mem.startsWith(u8, type_name, "struct errunion_");
        if (!is_union and !std.mem.eql(u8, type_name, "uint16_t")) return;
        for (placer.held.items) |held| {
            const site = &placer.sites.items[held];
            if (!site.is_at(placer.at) or site.legal != .errors) continue;
            const code = if (is_union) try std.mem.concat(placer.arena, u8, &.{ target, ".error" }) else target;
            const condition = try conditions.of_errors(placer.arena, code, is_union, site.legal.errors, &placer.errors);
            try site.check_place(placer.arena, placer.index);
            try placer.put(placer.index, .after, .{ .condition = condition, .name = invalid_error_code, .message = "invalid error code" });
        }
    }

    /// Puts a check that fails at each place of a site where no statement took the check.
    fn fail_the_rest(placer: *Placer) Allocator.Error!void {
        for (placer.sites.items) |*site| {
            const check: Check = switch (site.legal) {
                .names => .{ .condition = "0", .name = invalid_enum_value, .message = "sapo cannot check that a value here is one that the enum names" },
                .errors => .{ .condition = "0", .name = invalid_error_code, .message = "sapo cannot check that an error here is one of its set" },
            };
            for (try site.unchecked_lines(placer.arena)) |line| try placer.put(line, .after, check);
        }
    }

    fn put(placer: *Placer, line: usize, side: Side, check: Check) Allocator.Error!void {
        const entry = try placer.placement.getOrPutValue(placer.arena, line, .{});
        const checks = switch (side) {
            .before => &entry.value_ptr.before,
            .after => &entry.value_ptr.after,
        };
        for (checks.*) |known| {
            if (std.mem.eql(u8, known.condition, check.condition) and std.mem.eql(u8, known.name, check.name)) return;
        }
        checks.* = try std.mem.concat(placer.arena, Check, &.{ checks.*, &.{check} });
    }
};

/// Whether `site` checks a value of `enum_type`.
fn is_of(site: *const Site, enum_type: names.EnumType) bool {
    return site.legal == .names and std.mem.eql(u8, site.legal.names.type_name, enum_type.type_name);
}

const testing = std.testing;

/// The C of functions that hold each kind of statement, one function to a kind.
const fixture =
    \\typedef uint8_t enum__a_Day_5; /* a.Day */
    \\typedef int8_t enum__a_Neg_6; /* a.Neg */
    \\enum {
    \\ zig_error_One = 1u,
    \\ zig_error__37z = 2u,
    \\};
    \\static uint8_t a_conv__10(uint8_t const a0) {
    \\ enum__a_Day_5 t0;
    \\ enum__a_Day_5 t1;
    \\ /* file:2:9 */
    \\ t1 = a0;
    \\ t0 = t1;
    \\ /* file:2:30 */
    \\ t1 = a0;
    \\ /* file:3:5 */
    \\ t1 = a0;
    \\}
    \\static uint8_t a_again__anon_77__11(enum__a_Day_5 const a0) {
    \\ enum__a_Day_5 t0;
    \\ /* file:2:12 */
    \\ zig_switch_4_loop:
    \\ switch (a0) {
    \\  /* file:4:7 */
    \\  t0 = a0;
    \\  goto zig_switch_4_loop;
    \\ }
    \\ /* file:6:3 */
    \\ t1 = zig_tagName_a_Day__7(a0);
    \\}
    \\static uint16_t a_cast__12(uint8_t const a0) {
    \\ struct errunion_u8_3 t0;
    \\ struct errunion_u8_3 t1;
    \\ uint16_t t2;
    \\ uint16_t t3;
    \\ /* file:2:9 */
    \\ /* inline:a.wide */
    \\ /* file:1:4 */
    \\ t2 = zig_error_One;
    \\ goto zig_block_0;
    \\zig_block_0:;
    \\ t3 = t2;
    \\ /* file:3:9 */
    \\ memcpy(&t1, &t0, 4);
    \\}
;

fn enum_check(function: []const u8, line: u32, column: u32, type_name: []const u8, values: []const u128) llvm_ir.EnumCheck {
    return .{ .place = .{ .function = function, .line = line, .column = column }, .type_name = type_name, .names = .{ .values = values, .bits = 8 } };
}

/// Places `enums` and `errors` in the fixture, whose functions the IR holds.
fn place_in_fixture(arena: Allocator, enums: []const llvm_ir.EnumCheck, errors: []const llvm_ir.ErrorCheck) !Placement {
    return place(arena, fixture, .{ .enums = enums, .errors = errors, .functions = &.{ "a.conv", "a.again__anon_4242", "a.cast" } });
}

/// The index of the line `text` of the fixture, after the line `after`.
fn line_of(after: []const u8, text: []const u8) usize {
    const from = std.mem.indexOf(u8, fixture, after).?;
    const at = std.mem.indexOfPos(u8, fixture, from, text).?;
    return std.mem.count(u8, fixture[0..at], "\n");
}

test "place puts the check of a conversion after it, and only at its place" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const placement = try place_in_fixture(arena, &.{enum_check("a.conv", 2, 9, "a.Day", &.{ 3, 1, 2, 9 })}, &.{});
    try testing.expectEqual(1, placement.count());
    const placed = placement.get(line_of("a_conv", " t1 = a0;")).?;
    try testing.expectEqual(0, placed.before.len);
    try testing.expectEqualStrings(
        "__CPROVER_assert(((t1 >= 1LL && t1 <= 3LL) || (t1 >= 9LL && t1 <= 9LL)), \"invalid_enum_value|9|invalid enum value\"); " ++
            "__CPROVER_assume(((t1 >= 1LL && t1 <= 3LL) || (t1 >= 9LL && t1 <= 9LL))); ",
        try properties(arena, placed.after, 9),
    );
}

test "place checks a switch, each continue to it, and a tag name before the statement" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The two compiles give the instance of a generic function two numbers.
    const name = "a.again__anon_4242";
    const placement = try place_in_fixture(arena, &.{
        enum_check(name, 2, 12, "a.Day", &.{1}), enum_check(name, 4, 7, "a.Day", &.{1}), enum_check(name, 6, 3, "a.Day", &.{1}),
    }, &.{});
    try testing.expectEqual(3, placement.count());
    for ([_][]const u8{ " switch (a0)", "  goto zig_switch", " t1 = zig_tagName" }, [_][]const u8{ corrupt_switch, corrupt_switch, invalid_enum_value }) |line, check| {
        const placed = placement.get(line_of("a_again", line)).?;
        try testing.expectEqual(0, placed.after.len);
        try testing.expectEqualStrings("((a0 >= 1LL && a0 <= 1LL))", placed.before[0].condition);
        try testing.expectEqualStrings(check, placed.before[0].name);
    }
}

test "place checks an error after an inline call, and an error union, which can hold no error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // The C names no error `Two`: no code of the proofs returns it.
    const errors = [_][]const u8{ "One", "7z", "Two" };
    const placement = try place_in_fixture(arena, &.{}, &.{
        .{ .place = .{ .function = "a.cast", .line = 2, .column = 9 }, .errors = &errors },
        .{ .place = .{ .function = "a.cast", .line = 3, .column = 9 }, .errors = &errors },
    });
    try testing.expectEqual(2, placement.count());
    const single = placement.get(line_of("a_cast", " t3 = t2;")).?.after[0];
    try testing.expectEqualStrings("(0 || t3 == zig_error_One || t3 == zig_error__37z)", single.condition);
    try testing.expectEqualStrings(invalid_error_code, single.name);
    const either = placement.get(line_of("a_cast", " memcpy")).?.after[0];
    try testing.expectEqualStrings("(t1.error == 0 || t1.error == zig_error_One || t1.error == zig_error__37z)", either.condition);
}

test "place fails a check that no statement takes, and leaves out one whose function the C lacks" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqual(0, (try place_in_fixture(arena, &.{enum_check("a.gone", 2, 9, "a.Day", &.{1})}, &.{})).count());
    const at_place = line_of("a_conv", " /* file:3:5 */");
    const at_function = line_of("static uint8_t a_conv", "static");
    var wide = enum_check("a.conv", 3, 5, "a.Day", &.{1});
    wide.names.bits = 65;
    for ([_][]const llvm_ir.EnumCheck{
        &.{enum_check("a.conv", 3, 5, "a.Other", &.{1})},
        &.{enum_check("a.conv", 4, 5, "a.Day", &.{1})},
        &.{ enum_check("a.conv", 3, 5, "a.Day", &.{1}), enum_check("a.conv", 3, 5, "a.Day", &.{2}) },
        &.{wide},
    }, [_]usize{ at_place, at_function, at_place, at_place }) |enums, line| {
        const placement = try place_in_fixture(arena, enums, &.{});
        try testing.expectEqual(1, placement.count());
        const placed = placement.get(line).?;
        try testing.expectEqual(1, placed.after.len);
        try testing.expectEqualStrings("0", placed.after[0].condition);
    }
    const wide_errors = try place_in_fixture(arena, &.{}, &.{.{ .place = .{ .function = "a.wide", .line = 1, .column = 4 }, .errors = &.{"One"} }});
    try testing.expectEqualStrings("0", wide_errors.get(line_of("a_cast", " /* file:1:4 */")).?.after[0].condition);
}

test "place fails a function that the IR lacks, and not one that the C backend writes itself" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text = "static void a_kept__1(void) {\n}\nstatic void a_dropped__2(void) {\n}\nstatic struct slice_u8 zig_tagName_a_Day__3(enum__a_Day_5 tag) {\n}\n" ++
        "static zig_never_inline void zig_never_inline_kept__1(void) {\n a_kept__1();\n}\nstatic zig_never_tail void zig_never_tail_kept__1(void) {\n a_kept__1();\n}\n";
    const placement = try place(arena_state.allocator(), text, .{ .functions = &.{"a.kept"} });
    try testing.expectEqual(1, placement.count());
    try testing.expectEqualStrings(missing_checks, placement.get(2).?.after[0].name);
}

test "place fails the copy of an inline function that takes no check, though another copy does" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const text =
        \\typedef uint8_t enum__a_Day_5; /* a.Day */
        \\static void a_two__1(uint8_t const a0) {
        \\ enum__a_Day_5 t0;
        \\ /* file:2:4 */
        \\ /* inline:a.day */
        \\ /* file:1:7 */
        \\ t0 = a0;
        \\zig_block_0:;
        \\ /* inline:a.day */
        \\ /* file:1:7 */
        \\ zig_other_form(&t0, a0);
        \\}
    ;
    const check = enum_check("a.day", 1, 7, "a.Day", &.{1});
    const placement = try place(arena, text, .{ .enums = &.{ check, check }, .functions = &.{"a.two"} });
    try testing.expectEqual(2, placement.count());
    try testing.expectEqualStrings("((t0 >= 1LL && t0 <= 1LL))", placement.get(6).?.after[0].condition);
    try testing.expectEqualStrings("0", placement.get(9).?.after[0].condition);
}
