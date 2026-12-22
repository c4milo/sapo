//! Code can take one branch for LLVM and another for each other backend, as a loop in assembly
//! beside a portable one. sapo reads the safety checks of such code from LLVM IR, and proves the
//! branch that Zig's C backend takes, so both compiles must take that one (decision 63).

const builtin = @import("builtin");
const sapo = @import("sapo");

/// Whether the program takes the loop in assembly. It is false in each proof.
const assembles = builtin.zig_backend == .stage2_llvm;

/// The kinds of a record. No kind has the number 3.
const Kind = enum(u8) { data = 1, ack = 2, reset = 4 };

noinline fn fast_number(byte: u8) u8 {
    return byte & 7;
}

noinline fn portable_number(byte: u8) u8 {
    return byte % 8;
}

noinline fn portable_kind(byte: u8) Kind {
    return @enumFromInt(byte);
}

fn number(byte: u8) u8 {
    return if (assembles) fast_number(byte) else portable_number(byte);
}

fn kind_in_function(byte: u8) Kind {
    return if (assembles) .data else portable_kind(byte);
}

fn kind_in_branch(byte: u8) Kind {
    if (!assembles) {
        const kind: Kind = @enumFromInt(byte);
        return kind;
    }
    return .data;
}

pub fn proof_portable_function_with_no_check() void {
    sapo.assert(number(sapo.any(u8)) < 8, "the number has three bits");
}

pub fn proof_portable_function_makes_no_kind() void {
    _ = kind_in_function(sapo.any(u8));
}
pub const proof_portable_function_makes_no_kind_options: sapo.Options = .{ .should_fail = true };

pub fn proof_portable_branch_makes_no_kind() void {
    _ = kind_in_branch(sapo.any(u8));
}
pub const proof_portable_branch_makes_no_kind_options: sapo.Options = .{ .should_fail = true };
