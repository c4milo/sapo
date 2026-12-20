//! A stub of an extern C function (decision 52). The proof's C holds `device_read` as a declaration
//! with no body, since no proof links the C library. A proof that calls it with no stub fails at
//! `[no-body]`. A stub states what the C function may do, and the proof checks the Zig code under
//! it.

const sapo = @import("sapo");

/// A C function that writes up to `len` bytes of a device to `buffer`, and gives the count of
/// bytes, or -1 for an error.
extern fn device_read(buffer: [*]u8, len: usize) isize;

/// The bytes that the device gave, as a part of `buffer`, or null for an error.
fn received(buffer: []u8) ?[]u8 {
    const count = device_read(buffer.ptr, buffer.len);
    if (count < 0) return null;
    return buffer[0..@intCast(count)];
}

/// `received` with a slip: it takes -1 as a count.
fn received_slip(buffer: []u8) []u8 {
    const count = device_read(buffer.ptr, buffer.len);
    return buffer[0..@intCast(count)];
}

/// Any result of `device_read`: -1, or a count of at most `len`. The buffer of each proof already
/// holds any bytes, so the stub writes none. It takes C's calling convention, as the original does.
fn device_read_any(buffer: [*]u8, len: usize) callconv(.c) isize {
    _ = buffer;
    const count = sapo.any(isize);
    sapo.assume(count == -1 or (count >= 0 and @as(usize, @intCast(count)) <= len));
    return count;
}

/// The longest buffer of the proofs.
const buffer_len_max = 16;

/// `received` gives a part of the buffer for each result of the device.
pub fn proof_received_fits() void {
    var storage: [buffer_len_max]u8 = undefined;
    const buffer = sapo.any_slice(u8, &storage);
    const bytes = received(buffer) orelse return;
    sapo.assert(bytes.len <= buffer.len, "the bytes are a part of the buffer");
}

pub const proof_received_fits_options: sapo.Options = .{ .stubs = &.{sapo.stub(device_read, device_read_any)} };

/// `received_slip` fails when the device gives -1.
pub fn proof_received_slip_fails_on_an_error() void {
    var storage: [buffer_len_max]u8 = undefined;
    _ = received_slip(sapo.any_slice(u8, &storage));
}

pub const proof_received_slip_fails_on_an_error_options: sapo.Options = .{
    .stubs = &.{sapo.stub(device_read, device_read_any)},
    .should_fail = true,
};

/// With no stub, CBMC has no body for `device_read`, and the proof fails at the call.
pub fn proof_received_needs_a_stub() void {
    var storage: [buffer_len_max]u8 = undefined;
    _ = received(sapo.any_slice(u8, &storage));
}

pub const proof_received_needs_a_stub_options: sapo.Options = .{ .should_fail = true };
