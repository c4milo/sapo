//! Automatic proofs (decision 31): one declaration proves each public function of a module, for
//! each value of its arguments. The proof of `average` finds its slip, and the report names
//! each input after its argument. The proof of `at` checks its contract (decision 39).

const sapo = @import("sapo");
const bytes_module = @import("automatic_bytes.zig");

/// The contract of `at`: the caller gives an index below the length.
const at_contract = sapo.Contract(bytes_module.at, struct {
    pub fn requires(items: []const u8, index: usize) bool {
        return index < items.len;
    }
    pub fn ensures(result: u8, items: []const u8, index: usize) bool {
        return result == items[index];
    }
});

/// A proof of each public function of `automatic_bytes.zig`. The proof of `at` assumes the
/// `requires` of its contract, and checks its `ensures`.
pub const bytes = sapo.automatic(bytes_module, .{ .contracts = &.{at_contract.checked} });

test "replay automatic_average" {
    sapo.replay(bytes.proof("average"), &.{ 0x80, 0x80 });
}
