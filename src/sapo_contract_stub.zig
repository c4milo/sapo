//! Stubs (decisions 15 and 49): a proof calls one function in place of another. `stub` names the
//! original as a function. `stub_private` names a private function of another file by its path,
//! which no proof outside that file can name in Zig.

const std = @import("std");

/// The most parameters that a stubbed function takes.
pub const parameters_max = 8;

/// The longest path that `stub_private` takes.
pub const path_len_max = 256;

/// One stub of a proof: each call to the original calls `replacement`.
pub const Stub = struct {
    /// The original, or null for a stub that `stub_private` made, whose original is `path`.
    original: ?*const anyopaque,
    replacement: *const anyopaque,
    /// The `check` of the contract that `replacement` stands for, or null for a stub that `stub`
    /// or `stub_private` made. A field of type `type` would make the C backend write a struct of
    /// the wrong size.
    contract: ?*const anyopaque = null,
    /// The path of the original of a stub that `stub_private` made, and empty for each other stub.
    path: []const u8 = "",
};

/// A stub: the proof calls `replacement` in place of each call to `original`. The two take the
/// same parameters and give the same result.
pub fn stub(comptime original: anytype, comptime replacement: @TypeOf(original)) Stub {
    comptime check_function(@TypeOf(original), .stub);
    return .{ .original = @ptrCast(&original), .replacement = @ptrCast(&replacement) };
}

/// A stub of a private function of another file, which `path` names: the file's path inside its
/// module, with a `.` for each `/` and no `.zig`, then the function's containers and its name, as
/// `"message.message_scan.line_content_len"` (decision 49). The driver finds the function's C
/// name from the path, and refuses a replacement whose C types differ from the original's.
pub fn stub_private(comptime path: []const u8, comptime replacement: anytype) Stub {
    comptime check_function(@TypeOf(replacement), .stub);
    comptime check_path("stub_private", "function", path);
    return .{ .original = null, .replacement = @ptrCast(&replacement), .path = path };
}

/// Refuses a path that is not a list of two or more Zig identifiers joined by `.`, or that passes
/// `path_len_max` bytes. `caller` names the call that takes the path, and `kind` what it names:
/// `sapo.private` takes the paths of `stub_private` too (decision 51).
pub fn check_path(comptime caller: []const u8, comptime kind: []const u8, comptime path: []const u8) void {
    const refusal = "sapo: " ++ caller ++ " takes the path of a " ++ kind ++ ", as \"message.message_scan.line_content_len\", not \"" ++ path ++ "\"";
    if (path.len > path_len_max) @compileError("sapo: the path of " ++ caller ++ " is longer than 256 bytes");
    if (std.mem.indexOfScalar(u8, path, '.') == null) @compileError(refusal);
    var parts = std.mem.splitScalar(u8, path, '.');
    while (parts.next()) |part| {
        if (!is_identifier(part)) @compileError(refusal);
    }
}

fn is_identifier(text: []const u8) bool {
    if (text.len == 0 or std.ascii.isDigit(text[0])) return false;
    for (text) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return true;
}

/// What a function is checked for: a stub, which replaces a function with Zig's calling convention
/// or C's (decision 52), or a contract, which states a function with Zig's alone.
pub const Use = enum { stub, contract };

/// Refuses a type that no stub can replace, or that no contract can state.
pub fn check_function(comptime Function: type, comptime use: Use) void {
    const info = switch (@typeInfo(Function)) {
        .@"fn" => |known| known,
        else => @compileError("sapo: a stub replaces a function, not a " ++ @typeName(Function)),
    };
    if (info.is_generic or info.is_var_args) @compileError(switch (use) {
        .stub => "sapo: a stub cannot replace a generic function; name it by its path with sapo.stub_private",
        .contract => "sapo.Contract: a contract takes a generic function by its path, not by its name",
    });
    if (info.params.len > parameters_max) @compileError("sapo: a stub replaces a function of at most 8 parameters");
    // Zig's calling convention costs no more branches: a file can hold 500 stubs in one
    // declaration of options, within Zig's quota.
    if (info.calling_convention != .auto) check_calling_convention(info.calling_convention, use);
    if (info.return_type == null) @compileError("sapo: a stub cannot replace a function whose result type is generic");
}

/// Refuses a calling convention other than Zig's, but C's for a stub. It compares the tags alone:
/// the options of C's calling convention change no call.
fn check_calling_convention(comptime calling_convention: std.builtin.CallingConvention, comptime use: Use) void {
    const is_c = std.meta.activeTag(calling_convention) == std.meta.activeTag(std.builtin.CallingConvention.c);
    switch (use) {
        .stub => if (!is_c) @compileError("sapo: a stub replaces a function with Zig's calling convention or C's"),
        .contract => @compileError("sapo.Contract: a contract states a function with Zig's calling convention"),
    }
}

/// A function with the parameters of `Function` that passes its arguments to `body` as a tuple.
pub fn stand_in_of(
    comptime Function: type,
    comptime body: fn (std.meta.ArgsTuple(Function)) @typeInfo(Function).@"fn".return_type.?,
) Function {
    const params = @typeInfo(Function).@"fn".params;
    const R = @typeInfo(Function).@"fn".return_type.?;
    const P = struct {
        fn at(comptime index: usize) type {
            return params[index].type.?;
        }
    };
    return switch (params.len) {
        0 => struct {
            fn call() R {
                return body(.{});
            }
        }.call,
        1 => struct {
            fn call(a0: P.at(0)) R {
                return body(.{a0});
            }
        }.call,
        2 => struct {
            fn call(a0: P.at(0), a1: P.at(1)) R {
                return body(.{ a0, a1 });
            }
        }.call,
        3 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2)) R {
                return body(.{ a0, a1, a2 });
            }
        }.call,
        4 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3)) R {
                return body(.{ a0, a1, a2, a3 });
            }
        }.call,
        5 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4)) R {
                return body(.{ a0, a1, a2, a3, a4 });
            }
        }.call,
        6 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4), a5: P.at(5)) R {
                return body(.{ a0, a1, a2, a3, a4, a5 });
            }
        }.call,
        7 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4), a5: P.at(5), a6: P.at(6)) R {
                return body(.{ a0, a1, a2, a3, a4, a5, a6 });
            }
        }.call,
        8 => struct {
            fn call(a0: P.at(0), a1: P.at(1), a2: P.at(2), a3: P.at(3), a4: P.at(4), a5: P.at(5), a6: P.at(6), a7: P.at(7)) R {
                return body(.{ a0, a1, a2, a3, a4, a5, a6, a7 });
            }
        }.call,
        else => unreachable,
    };
}

// Tests.

fn twice(value: u32) u32 {
    return value *% 2;
}

fn twice_saturated(value: u32) u32 {
    return value *| 2;
}

test "stub_private keeps the path and the replacement, and names no original" {
    const made = comptime stub_private("lines.line_len", twice_saturated);
    try std.testing.expectEqual(null, made.original);
    try std.testing.expectEqualStrings("lines.line_len", made.path);
    try std.testing.expectEqual(@intFromPtr(&twice_saturated), @intFromPtr(made.replacement));
}

test "stub names the original and no path" {
    const made = comptime stub(twice, twice_saturated);
    try std.testing.expectEqual(@intFromPtr(&twice), @intFromPtr(made.original.?));
    try std.testing.expectEqualStrings("", made.path);
}

test "is_identifier takes letters, digits and _, with no digit first" {
    try std.testing.expect(is_identifier("line_content_len"));
    try std.testing.expect(is_identifier("Scanner2"));
    try std.testing.expect(!is_identifier(""));
    try std.testing.expect(!is_identifier("2lines"));
    try std.testing.expect(!is_identifier("line-len"));
}
