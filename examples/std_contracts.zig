//! A parser of messages and C strings, proved with the contract that Sapo holds of the search for
//! a byte (decision 65). The search of the standard library compares 16 bytes at a time, then the
//! last bytes one by one. Two proofs run it to check the contract, and the others take its stub.

const sapo = @import("sapo");
const messages = @import("std_contracts_messages.zig");
const Strings = messages.Strings;
const find_byte = sapo.std_contracts.find_byte;

/// Checks the contract for each slice of up to 40 bytes, each start and each value. These slices
/// take each part of the search. The invariants of its loops make the check of longer slices faster.
pub fn proof_search_contract() void {
    var storage: [40]u8 = undefined;
    find_byte.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize), sapo.any(u8) });
    sapo.cover(find_byte.index == 39, "the check takes the last byte too");
}

pub const proof_search_contract_options: sapo.Options = .{
    .unwind = 17,
    .solver = .cadical,
    .contract = find_byte.checked,
    .loop_invariants = find_byte.loop_invariants,
};

/// Checks it for longer slices, where the loop over vectors runs up to 7 times, from the start of
/// the slice alone, with no invariant.
pub fn proof_search_contract_of_long_slices() void {
    var storage: [256]u8 = undefined;
    find_byte.check(.{ sapo.any_slice(u8, &storage), 0, sapo.any(u8) });
}

pub const proof_search_contract_of_long_slices_options: sapo.Options = .{ .unwind = 17, .solver = .cadical, .contract = find_byte.checked };

/// The most bytes of a message in the proofs of the parser.
const len_max = 512;

/// The payload of a message is a part of its bytes, after the header.
pub fn proof_payload_is_in_the_message() void {
    var storage: [len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    const message = messages.parse(bytes) catch return;
    sapo.assert(message.payload.len <= bytes.len - 5, "the payload is in the message");
}

/// A string ends at the first zero byte. `find_byte.index` is any place of it, and holds no zero.
pub fn proof_string_ends_at_its_first_zero() void {
    var storage: [len_max]u8 = undefined;
    const start = sapo.any(usize);
    var strings: Strings = .{ .bytes = sapo.any_slice(u8, &storage), .at = start };
    find_byte.index = sapo.any(usize);
    const string = strings.next() catch return;
    sapo.assert(strings.bytes[start + string.len] == 0, "a zero byte ends the string");
    if (find_byte.index < start or find_byte.index - start >= string.len) return;
    sapo.assert(string[find_byte.index - start] != 0, "the string holds no zero byte");
}

pub const proof_string_ends_at_its_first_zero_options: sapo.Options = .{ .stubs = &.{find_byte.stub} };

/// Holds before each pass. `next` can write each field of `strings`, so it says that the bytes are
/// still the payload. Each setting took three bytes: a name of one byte, and two zero bytes.
fn settings_hold(strings: Strings, count: usize, payload: []const u8) bool {
    return strings.bytes.ptr == payload.ptr and strings.bytes.len == payload.len and
        strings.at <= payload.len and count <= strings.at / 3;
}

/// Each pass takes a byte at least, so the loop ends.
fn bytes_left(strings: Strings, _: usize, payload: []const u8) usize {
    return payload.len - strings.at;
}

const settings_invariant = sapo.loop_invariant(messages.count_settings, settings_hold, .{
    .values = &.{ "strings", "count", "payload" },
    .decreases = bytes_left,
});

pub fn proof_settings_are_in_the_payload() void {
    var storage: [len_max]u8 = undefined;
    const payload = sapo.any_slice(u8, &storage);
    const count = messages.count_settings(payload) catch return;
    sapo.assert(count <= (payload.len - 1) / 3, "each setting takes three bytes of the payload");
}

pub const proof_settings_are_in_the_payload_options: sapo.Options = .{
    .stubs = &.{find_byte.stub},
    .loop_invariants = &.{settings_invariant},
};

/// A payload of one zero byte is an empty name, and holds no setting.
pub fn proof_each_payload_has_a_setting_fails() void {
    var storage: [len_max]u8 = undefined;
    const count = messages.count_settings(sapo.any_slice(u8, &storage)) catch return;
    sapo.assert(count > 0, "each payload has a setting");
}

pub const proof_each_payload_has_a_setting_fails_options: sapo.Options = .{
    .should_fail = true,
    .stubs = &.{find_byte.stub},
    .loop_invariants = &.{settings_invariant},
};
