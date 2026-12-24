//! Proof files whose options Sapo refuses: a limit out of its range (decision 65), or two options
//! that do not go together (decision 58). `zig build test` compiles each case through
//! `src/sapo_refused_test.zig`, and expects the error that `build.zig` names.

const sapo = @import("sapo");

fn count(limit: u8) u8 {
    var index: u8 = 0;
    while (index < limit) : (index += 1) {}
    return index;
}

const count_invariant = sapo.loop_invariant(count, small, .{ .values = &.{"index"} });

fn small(index: u8) bool {
    return index < 100;
}

const count_contract = sapo.Contract(count, struct {
    pub fn ensures(result: u8, limit: u8) bool {
        return result == limit;
    }
});

pub const cases = struct {
    pub const memory_zero = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .memory_mib = 0 };
    };

    pub const undefined_invariants = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .undefined_reads = true, .loop_invariants = &.{count_invariant} };
    };

    pub const undefined_contract = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .undefined_reads = true, .contract = count_contract.checked };
    };

    pub const invariant_passes_type = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{sapo.loop_invariant(count, small, .{ .values = &.{sapo.passes} })} };
    };

    pub const invariant_passes_modifies = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .modifies = &.{sapo.passes} })} };
    };

    pub const invariant_modifies_path = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .loop_invariants = &.{sapo.loop_invariant(count, small, .{ .values = &.{"index"}, .modifies = &.{"records..at"} })} };
    };

    pub const object_bits_zero = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .object_bits = 0 };
    };

    pub const copy_len_zero = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .copy_len_max = 0 };
    };

    pub const copy_len_large = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .copy_len_max = sapo.copy_len_limit + 1 };
    };
};
