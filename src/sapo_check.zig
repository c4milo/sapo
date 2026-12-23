//! The C symbol of a check. `sapo.assert`, `sapo.cover` and the clauses of a contract call a C
//! function whose name holds the message in hexadecimal. The driver turns each call into one CBMC
//! property at the call site, and reads the message back from the name (decision 4).

const std = @import("std");
const sapo = @import("sapo.zig");

/// The prefix of the symbol of `sapo.assert`.
pub const assert_prefix = "sapo_assert_";
/// The prefix of the symbol of an assert of Sapo's own code, such as `sapo.allocator`'s. The driver
/// writes it as an assert that takes no reach check (decision 38).
pub const library_assert_prefix = "sapo_library_assert_";
/// The prefix of the symbol of `sapo.cover`.
pub const cover_prefix = "sapo_cover_";
/// The prefix of the symbol that checks the `requires` of a contract, in its stub.
pub const requires_prefix = "sapo_requires_";
/// The prefix of the symbol that checks the `ensures` of a contract, in its `check`.
pub const ensures_prefix = "sapo_ensures_";
/// The prefix of the symbol that checks the `decreases` of a contract, at an inner call.
pub const decreases_prefix = "sapo_decreases_";
/// The prefix of the symbol that checks the rule of a type after a call (decision 32).
pub const invariant_prefix = "sapo_invariant_";

/// The C symbol of a check: `prefix`, then `message` in hexadecimal.
pub fn symbol(comptime prefix: []const u8, comptime message: []const u8) [:0]const u8 {
    comptime {
        if (message.len == 0) @compileError("sapo: a check needs a message");
        if (message.len > sapo.message_len_max) @compileError("sapo: a check message is longer than message_len_max");
        const digits = "0123456789abcdef";
        var hex: [message.len * 2]u8 = undefined;
        for (message, 0..) |byte, index| {
            hex[index * 2] = digits[byte >> 4];
            hex[index * 2 + 1] = digits[byte & 0x0f];
        }
        const name = prefix ++ hex ++ "";
        return name;
    }
}

test "symbol writes the message in hexadecimal after the prefix" {
    try std.testing.expectEqualStrings("sapo_assert_6869", comptime symbol(assert_prefix, "hi"));
}
