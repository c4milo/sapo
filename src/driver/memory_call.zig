//! Reads a statement of the C that sets or copies memory: a `memset`, a `memcpy` or a `memmove`,
//! alone or under the `if` that the C backend writes for a slice. The marks of undefined bytes
//! (decision 58) and the copies of a free length (decision 65) read it.

const std = @import("std");
const undefined_literal = @import("undefined_literal.zig");
const undefined_statement = @import("undefined_statement.zig");

/// What a call does. A `move` takes items that can overlap, as `memmove` does.
pub const Kind = enum { set, copy, move };

/// A call of `memset`, `memcpy` or `memmove`, whose arguments are text of the C.
pub const MemoryCall = struct {
    kind: Kind,
    target: []const u8,
    /// The byte of a `memset`, or the source of a copy.
    value: []const u8,
    len: []const u8,
};

/// The `memset`, `memcpy` or `memmove` that `statement` is, alone or under the `if` of a length
/// that is not 0, as in `if (t6.len != 0) memcpy(t6.ptr, t8, t6.len * sizeof(uint8_t));`, or
/// null. The marks of a copy of no bytes change nothing, so they need no `if`.
pub fn read(statement: []const u8) ?MemoryCall {
    const call = undefined_statement.call_of(without_condition(statement)) orelse return null;
    const kind: Kind = if (std.mem.eql(u8, call.name, "memset"))
        .set
    else if (std.mem.eql(u8, call.name, "memcpy"))
        .copy
    else if (std.mem.eql(u8, call.name, "memmove"))
        .move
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
