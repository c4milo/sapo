//! A proof that passes can check less than it seems: an assume can remove each input of a line.
//! Line coverage shows each line that no input reaches (decision 30). `zig build examples` runs
//! this file with `.coverage = true`.

const std = @import("std");
const sapo = @import("sapo");

const Class = enum { digit, letter, other };

/// The class of an ASCII byte.
fn class_of(byte: u8) Class {
    if (std.ascii.isDigit(byte)) return .digit;
    if (std.ascii.isAlphabetic(byte)) return .letter;
    return .other;
}

/// The proof passes, but its assume removes each byte that is not a digit or a letter. So no
/// input reaches the line that returns `.other`, and the report names that line.
pub fn proof_class_of_an_alphanumeric_byte() void {
    const byte = sapo.any(u8);
    sapo.assume(std.ascii.isAlphanumeric(byte));
    sapo.assert(class_of(byte) != .other, "a digit or a letter has a class");
}

/// With no assume, some byte reaches each line of `class_of`.
pub fn proof_class_of_each_byte() void {
    const byte = sapo.any(u8);
    sapo.assert((class_of(byte) == .digit) == std.ascii.isDigit(byte), "a digit has the class of a digit");
}

/// The value of a digit, from '0' to '9'.
fn digit_value(byte: u8) u8 {
    return byte - '0';
}

const digit_value_contract = sapo.Contract(digit_value, struct {
    pub fn requires(byte: u8) bool {
        return std.ascii.isDigit(byte);
    }
    pub fn ensures(result: u8, byte: u8) bool {
        _ = byte;
        return result <= 9;
    }
});

/// A proof that checks a contract reaches each line of its function.
pub fn proof_digit_value_contract() void {
    digit_value_contract.check(.{sapo.any(u8)});
}

pub const proof_digit_value_contract_options: sapo.Options = .{ .contract = digit_value_contract.checked };

/// The contract takes the place of the body of `digit_value`, so no input reaches that body.
pub fn proof_digit_value_with_its_contract() void {
    const byte = sapo.any(u8);
    sapo.assume(std.ascii.isDigit(byte));
    sapo.assert(digit_value(byte) < 10, "a digit has a value below ten");
}

pub const proof_digit_value_with_its_contract_options: sapo.Options = .{ .stubs = &.{digit_value_contract.stub} };
