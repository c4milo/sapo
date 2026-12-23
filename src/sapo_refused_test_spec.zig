//! Proof files whose spec of a contract Sapo refuses (decisions 22 and 56). `zig build test`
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

    /// The contract of a path takes the types of the function from `ensures` (decision 65).
    pub const spec_path_no_ensures = struct {
        const Spec = struct {
            pub fn requires(value: u8) bool {
                return value < 100;
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract("bytes.twice", Spec).stub} };
    };

    pub const spec_path_no_result = struct {
        const Spec = struct {
            pub fn old() u8 {
                return 0;
            }
            pub fn ensures(result: u8) bool {
                return result > 0;
            }
        };
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract("bytes.twice", Spec).stub} };
    };

    const Doubled = struct {
        pub fn ensures(result: u8, value: u8) bool {
            return result >= value;
        }
    };

    pub const spec_path_name = struct {
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract("twice", Doubled).stub} };
    };

    pub const spec_generic = struct {
        fn wide(value: anytype) @TypeOf(value) {
            return value;
        }
        pub fn proof_a() void {}
        pub const proof_a_options: sapo.Options = .{ .stubs = &.{sapo.Contract(wide, Doubled).stub} };
    };

    /// A set finds the function of each contract by its address, and a path has none.
    pub const spec_path_in_set = struct {
        pub const module = sapo.automatic(struct {
            pub fn plain(value: u8) u8 {
                return value;
            }
        }, .{ .contracts = &.{sapo.Contract("bytes.twice", Doubled).checked} });
    };
};
