//! Finds the Zig function of a C name that the C backend cut. The backend writes at most 100 bytes
//! of a fully qualified name. The LLVM IR of the same proofs holds each name whole (decision 63).
//! It is a piece of `locate.zig`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const locate = @import("locate.zig");
const names = @import("missing_checks_names.zig");

/// The full name of a function, and the name that the C gives it when it cuts nothing.
pub const FullName = struct {
    fqn: []const u8,
    /// The bytes of the C name.
    c_name_len: usize,
    /// The C name less the numbers of the compiler, since two compiles give two numbers.
    numberless: []const u8,
};

pub fn full_names(arena: Allocator, fqns: []const []const u8) Allocator.Error![]const FullName {
    const all = try arena.alloc(FullName, fqns.len);
    for (all, fqns) |*full, fqn| {
        const c_name = try locate.c_ident(arena, fqn);
        full.* = .{ .fqn = fqn, .c_name_len = c_name.len, .numberless = try names.without_numbers(arena, c_name) };
    }
    return all;
}

/// Whether the C backend can have cut `c_name`, and `locator` holds the full names.
pub fn is_cut(locator: *const locate.Locator, c_name: []const u8) bool {
    return locator.full_names.len > 0 and locate.strip_index(c_name).len >= names.c_name_len_max;
}

/// The function that each full name that starts with `c_name` gives. Null when two of them give two
/// functions: a failure at the line of the C is better than one at the line of another function.
pub fn function_of(locator: *locate.Locator, c_name: []const u8) !?locate.Function {
    const written = locate.strip_index(c_name);
    const start = try names.without_numbers(locator.arena, written);
    var found: ?locate.Function = null;
    var is_known = false;
    var is_one = true;
    for (locator.full_names) |full| {
        if (!std.mem.startsWith(u8, full.numberless, start)) continue;
        const function = try locator.of_fqn(full.fqn);
        // The bytes that the full name has with the numbers of the C. Under the limit, the C cuts
        // nothing, so this name is the one, and a longer one such as `appendSlice` is not.
        const is_equal = full.numberless.len == start.len;
        if (is_equal and full.fqn.len + written.len < names.c_name_len_max + full.c_name_len) return function;
        if (is_known) is_one = is_one and is_same(found, function) else found = function;
        is_known = true;
    }
    // LLVM drops a function that no proof reaches, and the C can hold it.
    if (!is_known) return locator.of_fqn(c_name);
    return if (is_one) found else null;
}

fn is_same(left: ?locate.Function, right: ?locate.Function) bool {
    const one = left orelse return right == null;
    const other = right orelse return false;
    return one.node == other.node and std.mem.eql(u8, one.path, other.path);
}

// Tests.

const testing = std.testing;

fn locator_of(arena: Allocator, tmp: *testing.TmpDir, data: []const u8, fqns: []const []const u8) !locate.Locator {
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "a.zig", .data = data });
    var locator: locate.Locator = try .init(arena, testing.io, &.{try tmp.dir.realPathFileAlloc(testing.io, ".", arena)});
    locator.full_names = try full_names(arena, fqns);
    return locator;
}

test "function_of finds the function of a name that the C cuts, and none for a name that two have" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const long = "n" ** 90;
    const fqn = "a." ++ long ++ ".";
    const c_name = "a_" ++ long ++ "_";
    // Byte 100 of a name is byte 7 of the name of its function.
    var locator = try locator_of(arena_state.allocator(), &tmp, "const " ++ long ++ " = struct {\n" ++
        "    fn first_long(T: type) void {}\n    fn same_start_one() void {}\n    fn same_start_two() void {}\n" ++
        "    fn whole_n() void {}\n    fn whole_name() void {}\n    fn short() void {}\n    fn dropped() void {}\n};\n", &.{
        fqn ++ "first_long__anon_31", fqn ++ "first_long__anon_47", fqn ++ "same_start_one", fqn ++ "same_start_two",
        fqn ++ "whole_n",             fqn ++ "whole_name",          fqn ++ "short",
    });
    const first = (try locator.of_c_name(c_name ++ "first_l__12")).?;
    try testing.expectEqualStrings("first_long", first.name);
    try testing.expectEqual(2, first.decl_line);
    try testing.expectEqual(null, try locator.of_c_name(c_name ++ "same_st__13"));
    try testing.expectEqual(null, try locator.of_c_name(c_name ++ "missing__14"));
    // The C gives `whole_n` and `whole_name` the same 100 bytes.
    try testing.expectEqual(null, try locator.of_c_name(c_name ++ "whole_n__16"));
    try testing.expectEqualStrings("short", (try locator.of_c_name(c_name ++ "short__15")).?.name);
    try testing.expectEqualStrings("dropped", (try locator.of_c_name(c_name ++ "dropped__17")).?.name);
    try testing.expectEqualStrings("same_start_two", (try locator.of_fqn(fqn ++ "same_start_two")).?.name);
}

test "function_of takes the function of a whole C name past the limit, beside a longer name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // The C writes `[` and `]` as three bytes each, so 47 bytes of Zig are 106 of C.
    const list = "a.List(" ++ "[]" ** 14 ++ "a.f__struct_7).";
    const c_list = "a_List_28" ++ "_5b_5d" ** 14 ++ "a_f__struct_1234_29_";
    var locator = try locator_of(arena_state.allocator(), &tmp, "fn List(T: type) type {\n    return struct {\n" ++
        "        fn add(_: T) void {}\n        fn add_all(_: T) void {}\n    };\n}\n", &.{ list ++ "add_all", list ++ "add" });
    try testing.expect(is_cut(&locator, c_list ++ "add__5"));
    try testing.expectEqualStrings("add", (try locator.of_c_name(c_list ++ "add__5")).?.name);
    try testing.expectEqualStrings("add_all", (try locator.of_c_name(c_list ++ "add_all__6")).?.name);
    // The C and the IR give the type two numbers, and the C cuts the name after them.
    locator.full_names = try full_names(arena_state.allocator(), &.{"a.List(a.f__struct_7," ++ "[]" ** 40 ++ ").add"});
    try testing.expectEqualStrings("add", (try locator.of_c_name("a_List_28a_f__struct_1234_2c" ++ "_5b_5d" ** 38 ++ "__9")).?.name);
}
