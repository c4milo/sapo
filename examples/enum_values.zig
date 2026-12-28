//! Zig checks that a value is one that its enum or its error set names, at `@enumFromInt`, at
//! `@tagName`, at a `switch` with an `else`, and at `@errorCast`. The C that Zig writes leaves out
//! these checks, and Sapo puts them back (decision 63).

const std = @import("std");
const sapo = @import("sapo");

/// The kinds of a record, as its format numbers them. No kind has the number 3.
const Kind = enum(u8) { data = 1, ack = 2, reset = 4 };

/// The kind that a byte of a record gives, or null for a byte that no kind has.
fn kind_of(byte: u8) ?Kind {
    return std.enums.fromInt(Kind, byte);
}

/// The slip: 0 and 3 pass the test, and no kind has them.
fn kind_of_slip(byte: u8) ?Kind {
    if (byte > @intFromEnum(Kind.reset)) return null;
    return @enumFromInt(byte);
}

pub fn proof_kind_of_keeps_the_number() void {
    const byte = sapo.any(u8);
    if (kind_of(byte)) |kind| sapo.assert(@intFromEnum(kind) == byte, "the kind has the number of the byte");
}

pub fn proof_kind_of_slip_makes_no_kind() void {
    _ = kind_of_slip(sapo.any(u8));
}
pub const proof_kind_of_slip_makes_no_kind_options: sapo.Options = .{ .should_fail = true };

/// The first bytes of a record, as they come from the network.
const Header = extern struct { kind: Kind, len: u8 };

/// The slip: the cast makes a `Kind` of any byte, and Zig checks the value where the code uses it.
fn header_of(bytes: *const [2]u8) *const Header {
    return @ptrCast(bytes);
}

/// The bytes that follow the header. The `else` is for `ack` and `reset`, and not for a byte that
/// no kind has.
fn payload_len(header: *const Header) u8 {
    return switch (header.kind) {
        .data => header.len,
        else => 0,
    };
}

pub fn proof_payload_of_any_bytes() void {
    const bytes = sapo.any([2]u8);
    const len = payload_len(header_of(&bytes));
    sapo.assert(len <= bytes[1], "the payload is no longer than the header says");
}
pub const proof_payload_of_any_bytes_options: sapo.Options = .{ .should_fail = true };

pub fn proof_name_of_any_bytes() void {
    const bytes = sapo.any([2]u8);
    const name = @tagName(header_of(&bytes).kind);
    sapo.assert(name.len >= 3, "each kind has a name of three letters or more");
}
pub const proof_name_of_any_bytes_options: sapo.Options = .{ .should_fail = true };

const ReadError = error{ Closed, TooLong, Malformed };
const NextError = error{ Closed, TooLong };

noinline fn read(byte: u8) ReadError!u8 {
    return switch (byte) {
        0 => error.Closed,
        1 => error.Malformed,
        2...99 => byte,
        else => error.TooLong,
    };
}

/// The next record. A malformed one gives 0, so the errors that are left are those of `NextError`,
/// and the function needs no cast.
fn next(byte: u8) NextError!u8 {
    return read(byte) catch |failure| switch (failure) {
        error.Malformed => 0,
        else => |left| left,
    };
}

/// The slip: `read` also gives `error.Malformed`, which `NextError` does not hold.
fn next_slip(byte: u8) NextError!u8 {
    return @errorCast(read(byte));
}

pub fn proof_next_gives_its_errors() void {
    const len = next(sapo.any(u8)) catch 0;
    sapo.assert(len < 100, "a record has less than 100 bytes");
}

pub fn proof_next_slip_gives_another_error() void {
    _ = next_slip(sapo.any(u8)) catch {};
}
pub const proof_next_slip_gives_another_error_options: sapo.Options = .{ .should_fail = true };

/// Zig writes a function of its own for a call that it must not inline and for one that it must not
/// make a tail call, and Sapo needs no check of it.
pub fn proof_kind_of_a_call_that_stays() void {
    const byte = sapo.any(u8);
    const kind = @call(.never_inline, kind_of, .{byte});
    const again = @call(.never_tail, kind_of, .{byte});
    sapo.assert(std.meta.eql(kind, again), "two calls give one kind");
}

const Verdict = enum(u8) { keep, drop };

/// A handler of a kind of record. In the C, the typedef of this function type starts with the name
/// of the enum that the function returns.
const Handler = *const fn (len: u8) Verdict;

fn on_data(len: u8) Verdict {
    return if (len > 0) .keep else .drop;
}

/// The handler of the kinds that carry no payload.
fn on_control(len: u8) Verdict {
    return if (len == 0) .keep else .drop;
}

fn handler_of(kind: Kind) Handler {
    return switch (kind) {
        .data => &on_data,
        .ack, .reset => &on_control,
    };
}

pub fn proof_handler_keeps_data_with_a_payload() void {
    const kind = sapo.any(Kind);
    const len = sapo.any(u8);
    const verdict = handler_of(kind)(len);
    sapo.assert((verdict == .keep) == ((kind == .data) == (len > 0)), "data alone has a payload");
}
