//! Proofs of a module that another module imports (decision 50). The proofs import `checksum`,
//! which imports `digits`. The report names the line of `digits` that fails, and each call to it.

const sapo = @import("sapo");
const checksum = @import("checksum");

/// The longest text of the proofs.
const text_len_max = 4;
/// The largest value of a decimal digit.
const digit_max = 9;

/// The sum of up to 4 digits is at most 36.
pub fn proof_sum_fits() void {
    var storage: [text_len_max]u8 = undefined;
    const text = sapo.any_slice(u8, &storage);
    if (checksum.sum(text)) |total| sapo.assert(total <= digit_max * text_len_max, "the sum of the digits fits");
}

pub const proof_sum_fits_options: sapo.Options = .{ .unwind = text_len_max + 1 };

/// `sum_slip` overflows in `digits` at a byte below `'0'`.
pub fn proof_sum_slip_overflows() void {
    var storage: [text_len_max]u8 = undefined;
    _ = checksum.sum_slip(sapo.any_slice(u8, &storage));
}

pub const proof_sum_slip_overflows_options: sapo.Options = .{ .unwind = text_len_max + 1, .should_fail = true };
