//! Proof files whose spec of a contract sapo refuses (decisions 22 and 56). `zig build test`
//! compiles each case through `src/sapo_refused_test.zig`, and expects the error that `build.zig`
//! names.

const sapo = @import("sapo");

fn twice(value: u8) u8 {
    return value *% 2;
}

pub const cases = struct {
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

    pub const spec_decreases_signed = struct {
        const Spec = struct {
            pub fn decreases(value: u8) i8 {
                return @intCast(value / 2);
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(twice, Spec).stub} };
    };

    pub const spec_decreases_tuple = struct {
        const Spec = struct {
            pub fn decreases(value: u8) struct { u8, bool } {
                return .{ value, value > 3 };
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(twice, Spec).stub} };
    };

    pub const spec_decreases_count = struct {
        const Spec = struct {
            pub fn decreases(value: u8, depth: u8) u8 {
                return value +| depth;
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(twice, Spec).stub} };
    };
};
