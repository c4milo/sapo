//! The writer of the rewrite's output: each line, and the `#line` before each mapped line.

const std = @import("std");
const Allocator = std.mem.Allocator;
const lines = @import("lines.zig");

pub const Writer = struct {
    arena: Allocator,
    text: std.ArrayList(u8) = .empty,
    /// The line of the output that the next write starts.
    line_number: u32 = 1,

    pub fn line(writer: *Writer, text: []const u8) !void {
        try writer.text.appendSlice(writer.arena, text);
        try writer.text.append(writer.arena, '\n');
        writer.line_number += 1;
    }

    pub fn print(writer: *Writer, comptime format: []const u8, arguments: anytype) !void {
        try writer.text.print(writer.arena, format ++ "\n", arguments);
        writer.line_number += 1;
    }

    /// Writes `text` after a `#line` that gives `position`, when the mapper knows it.
    pub fn mapped(writer: *Writer, position: ?lines.Position, text: []const u8) !void {
        if (position) |known| try writer.print("#line {d} \"{f}\"", .{ known.line, escaped(known.path) });
        try writer.line(text);
    }
};

pub const Escaped = struct {
    path: []const u8,

    pub fn format(escaped_path: Escaped, out: *std.Io.Writer) std.Io.Writer.Error!void {
        for (escaped_path.path) |byte| {
            if (byte == '"' or byte == '\\') try out.writeByte('\\');
            try out.writeByte(byte);
        }
    }
};

/// `path` as the body of a C string literal.
pub fn escaped(path: []const u8) Escaped {
    return .{ .path = path };
}
