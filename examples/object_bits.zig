//! Object bits (decisions 10 and 57). CBMC gives each object of a proof a number in the high bits
//! of a pointer, so a proof with 10 object bits holds 1024 objects. A proof with a contract or
//! loop invariants starts at 10 bits. When CBMC runs out of objects, sapo runs the proof again at
//! 12 bits, then at 16, and the report names the bits of the run that it gives.

const sapo = @import("sapo");

const cells_len = 1100;

/// A pointer to each value from 0 to `cells_len - 1`. Each value is a constant of its own, so the
/// table points at 1100 objects.
const cells: [cells_len]*const u32 = blk: {
    @setEvalBranchQuota(4 * cells_len);
    var pointers: [cells_len]*const u32 = undefined;
    for (&pointers, 0..) |*pointer, index| {
        const value: u32 = index;
        pointer.* = &value;
    }
    break :blk pointers;
};

fn cell_at(index: usize) u32 {
    return cells[index].*;
}

const cell_contract = sapo.Contract(cell_at, struct {
    pub fn requires(index: usize) bool {
        return index < cells_len;
    }
    pub fn ensures(result: u32, index: usize) bool {
        return result == index;
    }
});

/// The run at 10 bits stops at "too many addressed objects", and the run at 12 bits proves the
/// contract. The report ends the proof's line with ", at 12 object bits".
pub fn proof_cell_contract() void {
    cell_contract.check(.{sapo.any(usize)});
}

pub const proof_cell_contract_options: sapo.Options = .{ .contract = cell_contract.checked };

/// The same proof with the bits that the mark names: one run, and no mark.
pub fn proof_cell_contract_at_12_bits() void {
    cell_contract.check(.{sapo.any(usize)});
}

pub const proof_cell_contract_at_12_bits_options: sapo.Options = .{ .contract = cell_contract.checked, .object_bits = 12 };
