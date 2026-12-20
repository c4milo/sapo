//! The bodies of the nondet functions that the prelude of the rewrite lacks (decision 44). The
//! library names a function for the signedness and the width of each integer, as `sapo_nondet_i7`,
//! and Zig's C backend declares each one that a proof calls, as `zig_extern uint8_t
//! sapo_nondet_i7(void);`. Each body returns a local of the declared type that the code never sets,
//! which CBMC takes as any value, as the prelude's own nondet functions do. Each mark of an input,
//! as `sapo_input_end`, gets an empty body, so that it is a call in the trace (decision 46).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The text before the type in the C backend's declaration of an extern function.
const declaration_prefix = "zig_extern ";

/// The prefix of the C name of each nondet function.
const nondet_prefix = "sapo_nondet_";

/// The text after the name in the declaration of a function that takes no argument.
const declaration_suffix = "(void);";

/// The text before the name in the declaration of a mark of an input.
const mark_declaration_prefix = "zig_extern void sapo_input_";

/// The index in a mark's declaration where its name starts, after `zig_extern void `.
const mark_name_start = "zig_extern void ".len;

/// A body for each nondet function that `c_text` declares and that `prelude` gives none, once each.
pub fn bodies(arena: Allocator, c_text: []const u8, prelude: []const u8) Allocator.Error![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (std.mem.startsWith(u8, line, mark_declaration_prefix) and std.mem.endsWith(u8, line, declaration_suffix)) {
            const body = try std.fmt.allocPrint(arena, "void {s}(void) {{ }}\n", .{line[mark_name_start .. line.len - declaration_suffix.len]});
            if (std.mem.indexOf(u8, text.items, body) == null) try text.appendSlice(arena, body);
            continue;
        }
        const declared = declaration(line) orelse continue;
        const head = try std.fmt.allocPrint(arena, " {s}(void) {{", .{declared.name});
        if (std.mem.indexOf(u8, prelude, head) != null or std.mem.indexOf(u8, text.items, head) != null) continue;
        try text.print(arena, "{s}{s} {s} value; return value; }}\n", .{ declared.type_name, head, declared.type_name });
    }
    return text.items;
}

/// The C type and the name of a nondet function that `line` declares.
const Declaration = struct {
    type_name: []const u8,
    name: []const u8,
};

/// The nondet function that `line` declares, or null for another line.
fn declaration(line: []const u8) ?Declaration {
    if (!std.mem.startsWith(u8, line, declaration_prefix) or !std.mem.endsWith(u8, line, declaration_suffix)) return null;
    const signature = line[declaration_prefix.len .. line.len - declaration_suffix.len];
    const name_start = std.mem.indexOf(u8, signature, " " ++ nondet_prefix) orelse return null;
    return .{ .type_name = signature[0..name_start], .name = signature[name_start + 1 ..] };
}

const testing = std.testing;

test "bodies gives each mark of an input an empty body, once" {
    // Zig 0.16.0's C backend declares an extern that returns nothing this way (design §3).
    const c_text =
        \\zig_extern void sapo_input_struct_702e51(void);
        \\zig_extern void sapo_input_end(void);
        \\zig_extern void sapo_input_struct_702e51(void);
        \\zig_extern void sapo_input_note(uint8_t);
        \\zig_extern void sapo_assume(bool);
    ;
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        \\void sapo_input_struct_702e51(void) { }
        \\void sapo_input_end(void) { }
        \\
    , try bodies(arena_state.allocator(), c_text, ""));
}

test "bodies gives each nondet function that the prelude lacks a body of its declared type, once" {
    // Zig 0.16.0's C backend declares an extern of a name built at compile time this way (design §3).
    const c_text =
        \\zig_extern uint8_t sapo_nondet_u8(void);
        \\zig_extern uint8_t sapo_nondet_i7(void);
        \\zig_extern uint64_t sapo_nondet_u128(void);
        \\zig_extern uint8_t sapo_nondet_i7(void);
        \\zig_extern void sapo_assume(bool);
        \\zig_extern void sapo_nondet_note(uint8_t);
        \\static uint8_t sapo_nondet_u3(void);
        \\ t0 = sapo_nondet_i7();
    ;
    const prelude = "uint8_t sapo_nondet_u8(void) { uint8_t value; return value; }\n";
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectEqualStrings(
        \\uint8_t sapo_nondet_i7(void) { uint8_t value; return value; }
        \\uint64_t sapo_nondet_u128(void) { uint64_t value; return value; }
        \\
    , try bodies(arena_state.allocator(), c_text, prelude));
}
