//! Proof files that sapo refuses when it compiles them (decision 15). `zig build test` compiles
//! the proof file of each case on its own, and expects the error that `build.zig` names.

const sapo = @import("sapo");
const case = @import("refused").case;

comptime {
    _ = sapo.manifest(@field(cases, case));
}

fn twice(value: u8) u8 {
    return value *% 2;
}

fn same(value: u8) u8 {
    return value;
}

inline fn twice_inline(value: u8) u8 {
    return value *% 2;
}

const twice_contract = sapo.Contract(twice, struct {
    pub fn ensures(result: u8, value: u8) bool {
        return result == value *% 2;
    }
});

const cases = struct {
    pub const memory_zero = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .memory_mib = 0 };
    };

    pub const proofs_and_file = struct {
        pub fn proof_a() void {}
        pub const proofs = struct {
            pub fn proof_b() void {}
        };
    };

    pub const proofs_not_struct = struct {
        pub const proofs: u8 = 1;
    };

    pub const proofs_not_struct_type = struct {
        pub const proofs = u8;
    };

    pub const stub_twice = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{
            .stubs = &.{ sapo.stub(twice, same), sapo.stub(twice, same) },
        };
    };

    pub const contract_unchecked = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{twice_contract.stub} };
    };

    pub const spec_empty = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(twice, struct {}).stub} };
    };

    pub const spec_other = struct {
        const Spec = struct {
            pub fn require(value: u8) bool {
                return value < 100;
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(twice, Spec).stub} };
    };

    pub const stub_inline = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.stub(twice_inline, twice_inline)} };
    };
};
