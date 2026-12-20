//! `sapo.private` (decision 51): a proof reads a private declaration of a module that
//! `.private_imports` of `add_proofs` names. The build gives the proof a copy of that module, in
//! which each file ends with an accessor of its own declarations, and the root file with an index
//! of the files. Zig lets only a file read its private declarations, so each accessor reads those
//! of its own file.

const std = @import("std");
const sapo_contract_stub = @import("sapo_contract_stub.zig");

/// The start of each name that `sapo open` adds to a file of the copy. The driver's
/// `open_text.name_prefix` is the same text. The automatic walk passes over these names, so an
/// opened module takes the same automatic proofs as the module.
pub const name_prefix = "sapo_private";

/// Whether `name` is a name that `sapo open` adds to a file of the copy.
pub fn is_added(comptime name: []const u8) bool {
    return std.mem.startsWith(u8, name, name_prefix);
}

/// The declaration of `module` that `path` names: the file's path inside the module, with a `.`
/// for each `/` and no `.zig`, then the declaration's containers and its name, as
/// `"message.message_scan.line_content_len"` (decision 51). The path takes the form of
/// `sapo.stub_private`'s. A method is a declaration of its type: `"message.message_scan.Scanner.step"`.
pub inline fn private(comptime module: type, comptime path: []const u8) @TypeOf(Opened(module, path).sapo_private_value) {
    return Opened(module, path).sapo_private_value;
}

/// The struct whose `sapo_private_value` is the declaration that `path` names in the copy of `module`.
fn Opened(comptime module: type, comptime path: []const u8) type {
    sapo_contract_stub.check_path("sapo.private", "declaration", path);
    if (!@hasDecl(module, "sapo_private")) {
        @compileError("sapo: sapo.private reads only a module that add_proofs opens, and " ++ @typeName(module) ++ " is not one; name its import in .private_imports of add_proofs");
    }
    return module.sapo_private(path);
}

// Tests. A module that the build opens declares `sapo_private`, which `sapo open` writes. This
// stand-in gives the struct that the copy gives, so the test holds `private` to its contract.

const StandIn = struct {
    fn doubled(value: u8) u8 {
        return value *% 2;
    }

    pub fn sapo_private(comptime path: []const u8) type {
        if (!std.mem.eql(u8, path, "stand_in.doubled")) @compileError("the stand-in holds stand_in.doubled alone");
        return struct {
            pub const sapo_private_value = doubled;
        };
    }
};

test "is_added tells the names of the copy from the module's own names" {
    try std.testing.expect(is_added("sapo_private"));
    try std.testing.expect(is_added("sapo_private_files"));
    try std.testing.expect(!is_added("sapo_any"));
    try std.testing.expect(!is_added("private"));
}

test "private gives the declaration that the copy gives for the path" {
    const doubled = private(StandIn, "stand_in.doubled");
    try std.testing.expectEqual(84, doubled(42));
}
