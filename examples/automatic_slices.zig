//! Automatic proofs of functions whose arguments hold slices (decision 62). Each slice inside an
//! argument points to new memory, of any length up to `.slice_len_max`.

const sapo = @import("sapo");
const headers = @import("automatic_slices_headers.zig");

pub const headers_proofs = sapo.automatic(headers, .{ .slice_len_max = 2 });

test "replay automatic_pseudo_count" {
    sapo.replay(headers_proofs.proof("pseudo_count"), &.{ 0x3a, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1 });
}
