//! A writer and a reader of one message format, held to each other: each message that the writer
//! writes reads back as the same values. A proof for each kind of field takes long fields, and one
//! proof of the whole message holds the order of the fields.

const std = @import("std");
const sapo = @import("sapo");

const WriteError = error{ NoSpace, ZeroInText };

/// Writes each field at the front of `rest`, and moves `rest` past it.
const Writer = struct {
    rest: []u8,

    fn int(writer: *Writer, comptime T: type, value: T) WriteError!void {
        if (writer.rest.len < @sizeOf(T)) return error.NoSpace;
        std.mem.writeInt(T, writer.rest[0..@sizeOf(T)], value, .big);
        writer.rest = writer.rest[@sizeOf(T)..];
    }

    fn bytes(writer: *Writer, value: []const u8) WriteError!void {
        if (writer.rest.len < value.len) return error.NoSpace;
        @memcpy(writer.rest[0..value.len], value);
        writer.rest = writer.rest[value.len..];
    }

    /// Writes the text, and a zero after it. So a text that holds a zero cannot be written.
    fn text(writer: *Writer, value: []const u8) WriteError!void {
        if (zero_index(value) != null) return error.ZeroInText;
        try writer.text_slip(value);
    }

    /// The slip: it writes a text that holds a zero, and the reader ends the text there.
    fn text_slip(writer: *Writer, value: []const u8) WriteError!void {
        try writer.bytes(value);
        try writer.int(u8, 0);
    }

    /// Writes the count of the bytes, and then the bytes. A null has the count -1 and no bytes.
    fn optional(writer: *Writer, value: ?[]const u8) WriteError!void {
        const given = value orelse return writer.int(i32, -1);
        try writer.int(i32, @intCast(given.len));
        try writer.bytes(given);
    }
};

const ReadError = error{ TooShort, BadLength };

/// Reads each field at the front of `rest`, and moves `rest` past it.
const Reader = struct {
    rest: []const u8,

    fn bytes(reader: *Reader, len: usize) ReadError![]const u8 {
        if (reader.rest.len < len) return error.TooShort;
        defer reader.rest = reader.rest[len..];
        return reader.rest[0..len];
    }

    fn int(reader: *Reader, comptime T: type) ReadError!T {
        const value = try reader.bytes(@sizeOf(T));
        return std.mem.readInt(T, value[0..@sizeOf(T)], .big);
    }

    fn text(reader: *Reader) ReadError![]const u8 {
        const len = zero_index(reader.rest) orelse return error.TooShort;
        const value = try reader.bytes(len + 1);
        return value[0..len];
    }

    fn optional(reader: *Reader) ReadError!?[]const u8 {
        const len = try reader.int(i32);
        if (len == -1) return null;
        return try reader.bytes(std.math.cast(usize, len) orelse return error.BadLength);
    }
};

fn zero_index(bytes: []const u8) ?usize {
    for (bytes, 0..) |byte, index| if (byte == 0) return index;
    return null;
}

/// A message: a setting of a session, with a value that can be absent.
const Setting = struct {
    id: u16,
    name: []const u8,
    value: ?[]const u8,

    fn write(setting: Setting, writer: *Writer) WriteError!void {
        try writer.int(u16, setting.id);
        try writer.text(setting.name);
        try writer.optional(setting.value);
    }

    fn read(reader: *Reader) ReadError!Setting {
        const id = try reader.int(u16);
        const name = try reader.text();
        return .{ .id = id, .name = name, .value = try reader.optional() };
    }
};

/// Whether the two hold the same bytes. It compares one byte, at an index that has any value.
fn same(left: []const u8, right: []const u8) bool {
    const index = sapo.any(usize);
    return left.len == right.len and (index >= left.len or left[index] == right[index]);
}

/// Whether the reader stopped where the writer did, so that the next field reads back too.
fn level(reader: Reader, writer: Writer) bool {
    return reader.rest.ptr == writer.rest.ptr and reader.rest.len == writer.rest.len;
}

const field_len_max = 64;
/// More than a field takes, so that other bytes can come after it.
const buffer_len_max = field_len_max + 8;

fn check_text(comptime write_text: fn (*Writer, []const u8) WriteError!void) void {
    var text: [field_len_max]u8 = undefined;
    var storage: [buffer_len_max]u8 = undefined;
    const value: []const u8 = sapo.any_slice(u8, &text);
    const buffer = sapo.any_slice(u8, &storage);
    var writer: Writer = .{ .rest = buffer };
    write_text(&writer, value) catch |err| {
        return sapo.assert(err == error.ZeroInText or buffer.len <= value.len, "only a zero or a full buffer is refused");
    };
    var reader: Reader = .{ .rest = buffer };
    const back = reader.text() catch return sapo.assert(false, "the reader takes what the writer wrote");
    sapo.assert(same(back, value), "the text reads back");
    sapo.assert(level(reader, writer), "the reader stops where the writer did");
}

pub fn proof_text_reads_back() void {
    check_text(Writer.text);
}

pub fn proof_text_slip_reads_back() void {
    check_text(Writer.text_slip);
}

pub const proof_text_reads_back_options: sapo.Options = .{ .unwind = buffer_len_max + 1 };
pub const proof_text_slip_reads_back_options: sapo.Options = .{ .unwind = buffer_len_max + 1, .should_fail = true };

pub fn proof_optional_reads_back() void {
    var bytes: [field_len_max]u8 = undefined;
    var storage: [buffer_len_max]u8 = undefined;
    const given: []const u8 = sapo.any_slice(u8, &bytes);
    const value = if (sapo.any(bool)) given else null;
    const buffer = sapo.any_slice(u8, &storage);
    var writer: Writer = .{ .rest = buffer };
    writer.optional(value) catch return sapo.assert(buffer.len < 4 + given.len, "only a full buffer is refused");
    var reader: Reader = .{ .rest = buffer };
    const back = reader.optional() catch return sapo.assert(false, "the reader takes what the writer wrote");
    sapo.assert((back == null) == (value == null), "a null reads back as a null, and an empty value does not");
    if (value) |expected| sapo.assert(same(back.?, expected), "the value reads back");
    sapo.assert(level(reader, writer), "the reader stops where the writer did");
}

const small_len_max = 8;
const setting_len_max = 2 + small_len_max + 1 + 4 + small_len_max;

pub fn proof_setting_reads_back() void {
    var name: [small_len_max]u8 = undefined;
    var bytes: [small_len_max]u8 = undefined;
    var storage: [setting_len_max]u8 = undefined;
    const value: []const u8 = sapo.any_slice(u8, &bytes);
    const setting: Setting = .{
        .id = sapo.any(u16),
        .name = sapo.any_slice(u8, &name),
        .value = if (sapo.any(bool)) value else null,
    };
    var writer: Writer = .{ .rest = &storage };
    setting.write(&writer) catch |err| return sapo.assert(err == error.ZeroInText, "the buffer holds each setting");
    var reader: Reader = .{ .rest = &storage };
    const back = Setting.read(&reader) catch return sapo.assert(false, "the reader takes what the writer wrote");
    sapo.assert(back.id == setting.id, "the id reads back");
    sapo.assert(same(back.name, setting.name), "the name reads back");
    sapo.assert((back.value == null) == (setting.value == null), "a null reads back as a null");
    if (setting.value) |expected| sapo.assert(same(back.value.?, expected), "the value reads back");
    sapo.assert(level(reader, writer), "the reader stops where the writer did");
    sapo.cover(writer.rest.len == 0, "a setting can fill the buffer");
}

pub const proof_setting_reads_back_options: sapo.Options = .{ .unwind = setting_len_max + 1 };
