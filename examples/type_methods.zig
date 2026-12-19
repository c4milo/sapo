//! Automatic proofs of the methods of a type (decision 33). One set over the module proves each
//! function of each type that the module declares and that states a rule.

const sapo = @import("sapo");
const counters = @import("type_methods_counters.zig");

pub const counters_proofs = sapo.automatic(counters, .{});

test "replay automatic_Counter_add" {
    sapo.replay(counters_proofs.proof("Counter.add"), &.{ 0x40, 0x80, 0xcc });
}
