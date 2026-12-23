//! The values of the composite types that `sapo.any` makes, and the marks that give the report
//! the shape of each value (decision 46). A mark is a call of an extern function that takes no
//! argument. Its name holds a kind and a name in hexadecimal, as the name of a check holds its
//! message (decision 4). The driver gives each mark an empty body, and reads the marks in the trace
//! of a failure to write each input as a Zig value. A replay makes no mark, so it reads the same
//! values. The driver maps an inline function of this file to the line of its caller, as it maps
//! one of `sapo.zig`, so an input keeps the line of the proof's call.

const std = @import("std");
const sapo = @import("sapo.zig");
const sapo_type = @import("sapo_type.zig");
const proof_build = @import("sapo_replay.zig").proof_build;

/// The prefix of the name of each mark.
pub const mark_prefix = "sapo_input_";
/// The prefix of the mark before the value of each field of a struct. The field's name follows in
/// hexadecimal.
pub const field_prefix = mark_prefix ++ "field_";
/// The prefix of the mark of the name of an enum's tag or of an error. The name follows in
/// hexadecimal.
pub const name_prefix = mark_prefix ++ "name_";
/// The name of the mark that ends the value of the last begin mark that has no end.
pub const end_name = mark_prefix ++ "end";

/// The kind of a value between a begin mark and its end mark. The name of a begin mark is
/// `sapo_input_<kind>_`, then the name of the value's type in hexadecimal.
pub const Kind = enum {
    /// A struct: a field mark, then the value of the field, for each field.
    @"struct",
    /// An array, a vector or a tuple: the value of each element.
    list,
    /// An array of `u8`: the value of each byte.
    bytes,
    /// A slice: the value of each element of its storage, then its length.
    slice,
    /// A slice of `u8`: the value of each byte of its storage, then its length.
    byte_slice,
    /// An optional: a bool, then the payload when the bool is true.
    optional,
    /// An error union: a bool, then the payload when the bool is true, and the error when it is
    /// false.
    error_union,
    /// An error: its index in its set, then the mark of its name.
    error_set,
    /// An enum: its tag, then the mark of its name when the tag names a field.
    @"enum",
    /// A tagged union: its tag, then the payload of the field that the tag names.
    @"union",
    /// A packed struct: its backing integer.
    @"packed",
    /// A type that declares `sapo_any`: the values that its `sapo_any` takes.
    custom,
};

/// The C name of a mark: `prefix`, then the bytes of `text` in hexadecimal.
pub fn symbol(comptime prefix: []const u8, comptime text: []const u8) [:0]const u8 {
    comptime {
        @setEvalBranchQuota(1000 + text.len * 8);
        const digits = "0123456789abcdef";
        var hex: [text.len * 2]u8 = undefined;
        for (text, 0..) |byte, index| {
            hex[index * 2] = digits[byte >> 4];
            hex[index * 2 + 1] = digits[byte & 0x0f];
        }
        const name = prefix ++ hex ++ "";
        return name;
    }
}

/// The name of a mark, in a declaration of its own. Zig counts the branches of each declaration
/// apart, so the names of an enum of many tags do not add up to its limit in the caller.
fn Mark(comptime prefix: []const u8, comptime text: []const u8) type {
    return struct {
        const name = symbol(prefix, text);
    };
}

/// Calls the mark named `prefix`, then `text` in hexadecimal. A replay calls nothing.
inline fn mark(comptime prefix: []const u8, comptime text: []const u8) void {
    if (!proof_build) return;
    const call = @extern(*const fn () callconv(.c) void, .{ .name = Mark(prefix, text).name });
    call();
}

/// Marks the field `name` of a struct, before its value.
pub inline fn mark_field(comptime name: []const u8) void {
    mark(field_prefix, name);
}

/// Starts the value of a `T` of the kind `kind`.
pub inline fn begin(comptime kind: Kind, comptime T: type) void {
    mark(mark_prefix ++ @tagName(kind) ++ "_", @typeName(T));
}

/// Ends the value of the last `begin` that has no end.
pub inline fn end() void {
    if (!proof_build) return;
    const call = @extern(*const fn () callconv(.c) void, .{ .name = end_name });
    call();
}

/// The kind of a slice of `T`.
pub fn slice_kind(comptime T: type) Kind {
    return if (T == u8) .byte_slice else .slice;
}

/// A struct with any value in each field that is not comptime. A packed struct is any value of
/// its backing integer.
pub inline fn any_struct(comptime T: type) T {
    const info = @typeInfo(T).@"struct";
    var value: T = undefined;
    if (info.backing_integer) |Backing| {
        begin(.@"packed", T);
        value = @bitCast(sapo.any(Backing));
    } else {
        begin(if (info.is_tuple) .list else .@"struct", T);
        inline for (info.fields) |field| {
            if (field.is_comptime) continue;
            if (!info.is_tuple) mark_field(field.name);
            @field(value, field.name) = sapo.any(field.type);
        }
    }
    end();
    sapo_type.assume_invariant(T, value);
    return value;
}

/// An array with any value in each element.
pub inline fn any_array(comptime T: type) T {
    const child = @typeInfo(T).array.child;
    begin(if (child == u8) .bytes else .list, T);
    var value: T = undefined;
    fill(child, &value);
    end();
    return value;
}

/// A vector with any value in each element.
pub inline fn any_vector(comptime T: type) T {
    const vector = @typeInfo(T).vector;
    begin(.list, T);
    var elements: [vector.len]vector.child = undefined;
    fill(vector.child, &elements);
    end();
    return elements;
}

/// Gives each element of `storage` any value. It is a function and not inline, so the driver finds
/// its loop by its name and gives the loop a bound of its own: a fill runs each pass, whatever
/// `.unwind` says (decision 53).
///
/// In a proof, an integer of 8, 16, 32 or 64 bits takes no loop: each value of its bits is legal, so
/// one write gives all of them (decision 67). CBMC keeps a version of the storage for each write, so
/// a loop costs the square of the length. The driver writes the body of the function that is named
/// for the type, as `sapo_nondet_fill_i16`.
pub fn fill(comptime T: type, storage: []T) void {
    if (comptime fills_in_one_step(T)) {
        const info = @typeInfo(T).int;
        const name = "sapo_nondet_fill_" ++ @typeName(@Int(info.signedness, info.bits));
        const call = @extern(*const fn ([*]T, usize) callconv(.c) void, .{ .name = name });
        return call(storage.ptr, storage.len);
    }
    for (storage) |*element| element.* = sapo.any(T);
}

/// Whether each value of the bits that hold a `T` is a value of `T`. A replay takes one value for
/// each element, so it runs the loop.
fn fills_in_one_step(comptime T: type) bool {
    if (!proof_build or @typeInfo(T) != .int) return false;
    return switch (@typeInfo(T).int.bits) {
        8, 16, 32, 64 => true,
        else => false,
    };
}

/// Null, or any value of the payload.
pub inline fn any_optional(comptime T: type) T {
    begin(.optional, T);
    defer end();
    if (sapo.any(bool)) return sapo.any(@typeInfo(T).optional.child);
    return null;
}

/// Any value of the payload, or any error of the set.
pub inline fn any_error_union(comptime T: type) T {
    const error_union = @typeInfo(T).error_union;
    begin(.error_union, T);
    defer end();
    if (sapo.any(bool)) return sapo.any(error_union.payload);
    return any_error(error_union.error_set);
}

/// Any value of the tag type. An exhaustive enum gives only its named values.
pub inline fn any_enum(comptime T: type) T {
    const info = @typeInfo(T).@"enum";
    begin(.@"enum", T);
    const tag = sapo.any(info.tag_type);
    var named = false;
    inline for (info.fields) |field| {
        if (tag == field.value) {
            named = true;
            mark(name_prefix, field.name);
        }
    }
    if (info.is_exhaustive) sapo.assume(named);
    end();
    const value: T = @enumFromInt(tag);
    sapo_type.assume_invariant(T, value);
    return value;
}

/// Any tag, and any value of the payload of the field that the tag names.
pub inline fn any_union(comptime T: type) T {
    const info = @typeInfo(T).@"union";
    const Tag = info.tag_type orelse @compileError("sapo.any: an untagged union has no tag to choose " ++
        "a field by: " ++ @typeName(T));
    begin(.@"union", T);
    const tag = sapo.any(Tag);
    inline for (info.fields) |field| {
        if (tag == @field(Tag, field.name)) {
            const value = @unionInit(T, field.name, sapo.any(field.type));
            end();
            sapo_type.assume_invariant(T, value);
            return value;
        }
    }
    unreachable;
}

/// Any error of `Set`.
pub inline fn any_error(comptime Set: type) Set {
    const errors = @typeInfo(Set).error_set orelse @compileError("sapo.any: anyerror has no list " ++
        "of errors to choose from");
    if (errors.len == 0) @compileError("sapo.any: an empty error set has no value");
    begin(.error_set, Set);
    const index = sapo.any(usize);
    sapo.assume(index < errors.len);
    inline for (errors, 0..) |error_value, at| {
        if (index == at) {
            mark(name_prefix, error_value.name);
            end();
            return @field(Set, error_value.name);
        }
    }
    unreachable;
}

/// A value that the `sapo_any` of `T` makes.
pub inline fn any_custom(comptime T: type) T {
    begin(.custom, T);
    const value = sapo_type.make(T);
    end();
    return value;
}

test "symbol writes the text in hexadecimal after the prefix" {
    try std.testing.expectEqualStrings("sapo_input_field_78", comptime symbol(field_prefix, "x"));
    try std.testing.expectEqualStrings("sapo_input_struct_702e51", comptime symbol(mark_prefix ++ "struct_", "p.Q"));
}
