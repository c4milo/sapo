//! The proof files of `src/sapo_refused_test.zig` that read private declarations with
//! `sapo.private` (decision 51), in a file of their own. `zig build test` gives each compile the
//! module of `examples/private_import.zig`, which the build opens, as `text`.

const sapo = @import("sapo");
const text = @import("text");

/// A module that the build does not open: it declares no `sapo_private`.
const Lines = struct {
    fn count(value: u8) u8 {
        return value;
    }
};

pub const cases = struct {
    pub const private_path = struct {
        const value = sapo.private(Lines, "lines/scan.count");
        pub fn proof_a() void {}
        comptime {
            _ = value;
        }
    };

    pub const private_unopened = struct {
        const value = sapo.private(Lines, "lines.count");
        pub fn proof_a() void {}
        comptime {
            _ = value;
        }
    };

    pub const private_no_file = struct {
        const value = sapo.private(text, "words.count");
        pub fn proof_a() void {}
        comptime {
            _ = value;
        }
    };

    pub const private_no_declaration = struct {
        const value = sapo.private(text, "text.word.missing");
        pub fn proof_a() void {}
        comptime {
            _ = value;
        }
    };

    pub const private_not_type = struct {
        const value = sapo.private(text, "text.word.word_len_max.bits");
        pub fn proof_a() void {}
        comptime {
            _ = value;
        }
    };

    pub const private_no_declarations = struct {
        const value = sapo.private(text, "text.word.Place.max");
        pub fn proof_a() void {}
        comptime {
            _ = value;
        }
    };
};
