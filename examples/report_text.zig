//! What the report writes for a name that Zig's C cuts, and for a message whose bytes are no text.
//! Each proof here must fail, so that the report writes its failure.

const sapo = @import("sapo");

const TemperatureMeasurement = struct { celsius: i16 };
const TemperatureMeasurementError = error{ SensorMissing, SensorBusy, SensorOutOfRange };

/// The places of a ring of items. The full name of a function in it holds each argument.
fn Ring(comptime Item: type, comptime ItemError: type, comptime capacity: u8) type {
    return struct {
        items: [capacity]ItemError!Item,

        fn index_after(index: u8) u8 {
            return (index + 1) % capacity;
        }
    };
}

/// The sum passes a `u8` at the index 255. The full name of `index_after` holds both types and the
/// capacity, so it has more than the 100 bytes that Zig's C keeps. The report still gives the
/// function and its line.
pub fn proof_index_after_any_index() void {
    const Measurements = Ring(TemperatureMeasurement, TemperatureMeasurementError, 200);
    sapo.assert(Measurements.index_after(sapo.any(u8)) < 200, "the index is a place of the ring");
}

pub const proof_index_after_any_index_options: sapo.Options = .{ .should_fail = true };

/// A record of a JSON text sequence starts with the byte 0x1e (RFC 7464 §2.2). The message holds
/// that byte and one that no UTF-8 text holds. The report writes both as Zig writes them.
pub fn proof_record_starts_with_any_byte() void {
    const first = sapo.any(u8);
    sapo.assert(first == 0x1e, "a record starts with \x1e, and not with \xff");
}

pub const proof_record_starts_with_any_byte_options: sapo.Options = .{ .should_fail = true };
