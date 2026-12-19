//! Contracts in automatic proofs (decision 39). The proof of a function whose contract the set
//! lists in `.contracts` assumes its `requires`, and checks its `modifies` and its `ensures`.

const std = @import("std");
const sapo = @import("sapo");
const buffers = @import("automatic_contracts_buffers.zig");

/// `copy` writes the target alone, and the target then starts with the source.
const copy_contract = sapo.Contract(buffers.copy, struct {
    pub fn requires(target: []u8, source: []const u8) bool {
        return target.len >= source.len;
    }
    pub fn modifies(target: []u8, _: []const u8) struct { []u8 } {
        return .{target};
    }
    pub fn ensures(_: void, target: []u8, source: []const u8) bool {
        return std.mem.eql(u8, target[0..source.len], source);
    }
});

/// `last` gives the last byte. Its `ensures` finds the slip of the module.
const last_contract = sapo.Contract(buffers.last, struct {
    pub fn requires(items: []const u8) bool {
        return items.len > 0;
    }
    pub fn ensures(result: u8, items: []const u8) bool {
        return result == items[items.len - 1];
    }
});

/// The slip: a header is 8 bytes, and the set gives slices of 4 bytes at most. No input meets
/// `requires`, so the proof of `header_sum` fails as VACUOUS.
const header_contract = sapo.Contract(buffers.header_sum, struct {
    pub fn requires(packet: []const u8) bool {
        return packet.len >= buffers.header_len;
    }
});

/// A proof of each function of `automatic_contracts_buffers.zig` under its contract.
pub const set = sapo.automatic(buffers, .{
    .contracts = &.{ copy_contract.checked, last_contract.checked, header_contract.checked },
});

/// A proof of a caller of `copy`, which reasons about the contract of `copy` in place of its body.
/// The set checks the contract, so the proof may use its stub.
pub fn proof_copy_into_a_frame() void {
    var frame: [6]u8 = @splat(0);
    const payload = sapo.any([4]u8);
    buffers.copy(&frame, &payload);
    sapo.assert(std.mem.eql(u8, frame[0..4], &payload), "the frame starts with the payload");
}

pub const proof_copy_into_a_frame_options: sapo.Options = .{ .stubs = &.{copy_contract.stub} };

test "replay automatic_last" {
    sapo.replay(set.proof("last"), &.{ 1, 2, 0, 0, 2 });
}
