//! What the report writes for a name that Zig's C cuts. The proof here must fail, so that the report
//! writes its failure.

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
