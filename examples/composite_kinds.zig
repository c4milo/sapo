//! An input of each composite kind in the report (decision 46). Each proof fails at one value of
//! each of its inputs alone, so the report of each proof shows the form of each kind.

const sapo = @import("sapo");

const Pair = struct { u8, bool };

const Open = enum(u8) { closed, _ };

const Shape = union(enum) { circle: u8, none };

const Fault = error{ Full, ReadOnly };

const Flags = packed struct(u8) { sync: bool, compress: bool, level: u6 };

/// A range whose low end is at most its high end.
const Range = struct {
    low: u8,
    high: u8,

    pub fn sapo_any() Range {
        const low = sapo.any(u8);
        const high = sapo.any(u8);
        sapo.assume(low <= high);
        return .{ .low = low, .high = high };
    }
};

pub const proof_lists_options: sapo.Options = .{ .should_fail = true };
pub fn proof_lists() void {
    const pair = sapo.any(Pair);
    const lanes = sapo.any(@Vector(2, u16));
    var storage: [3]i8 = undefined;
    const deltas = sapo.any_slice(i8, &storage);
    const at_pair = pair[0] == 1 and pair[1];
    const at_lanes = lanes[0] == 1 and lanes[1] == 300;
    const at_deltas = deltas.len == 2 and deltas[0] == -1 and deltas[1] == 4;
    sapo.assert(!(at_pair and at_lanes and at_deltas), "fails at one value of each list");
}

pub const proof_tags_options: sapo.Options = .{ .should_fail = true };
pub fn proof_tags() void {
    const open = sapo.any(Open);
    const circle = sapo.any(Shape);
    const none = sapo.any(Shape);
    const at_circle = circle == .circle and circle.circle == 3;
    sapo.assert(!(@intFromEnum(open) == 7 and at_circle and none == .none), "fails at one value of each tag");
}

pub const proof_optionals_options: sapo.Options = .{ .should_fail = true };
pub fn proof_optionals() void {
    const size = sapo.any(?u8);
    const written = sapo.any(Fault!u8);
    const done = sapo.any(?void);
    const at_written = if (written) |_| false else |fault| fault == error.Full;
    sapo.assert(!(size == null and at_written and done != null), "fails at one value of each optional");
}

pub const proof_packed_and_custom_options: sapo.Options = .{ .should_fail = true };
pub fn proof_packed_and_custom() void {
    const flags = sapo.any(Flags);
    const range = sapo.any(Range);
    const at_flags = @as(u8, @bitCast(flags)) == 5;
    sapo.assert(!(at_flags and range.low == 3 and range.high == 9), "fails at one value of each input");
}
