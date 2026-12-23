//! A contract of a function by its path (decision 65). A path names a private function of another
//! file, or a generic function, which no Zig expression of a proof names. `ensures` gives the
//! types of the function, and the driver takes the instance of those types.

const sapo = @import("sapo");
const messages = @import("contract_by_path_messages.zig");
const Reader = messages.Reader;

/// `Reader.int` of a `u16` takes two bytes, or none when fewer are left.
const int_contract = sapo.Contract("contract_by_path_messages.Reader.int", struct {
    pub fn requires(reader: *Reader) bool {
        return reader.at <= reader.bytes.len;
    }
    pub fn old(reader: *Reader) usize {
        return reader.at;
    }
    pub fn ensures(result: ?u16, before: usize, reader: *Reader) bool {
        if (result == null) return reader.at == before and reader.bytes.len - before < 2;
        return reader.at == before + 2 and reader.at <= reader.bytes.len;
    }
    pub fn modifies(reader: *Reader) struct { *usize } {
        return .{&reader.at};
    }
});

/// The most bytes of the messages of these proofs.
const len_max = 16;

/// A reader at any place of any bytes, also after their end, which `requires` leaves out.
fn any_reader(storage: *[len_max]u8) Reader {
    return .{ .bytes = sapo.any_slice(u8, storage), .at = sapo.any(usize) };
}

/// Checks the contract for each reader that meets `requires`.
pub fn proof_int_contract() void {
    var storage: [len_max]u8 = undefined;
    var reader = any_reader(&storage);
    int_contract.check(.{&reader});
}

pub const proof_int_contract_options: sapo.Options = .{ .contract = int_contract.checked };

/// The contract stands in the place of `Reader.int`.
pub fn proof_payload_is_in_the_bytes() void {
    var storage: [len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    const total = messages.payload_len(bytes) catch return;
    sapo.assert(total <= bytes.len, "the payload is in the bytes");
}

pub const proof_payload_is_in_the_bytes_options: sapo.Options = .{
    .unwind = len_max / 2 + 1,
    .stubs = &.{int_contract.stub},
};

/// A contract that does not hold: a length takes two bytes, not one.
const one_byte_contract = sapo.Contract("contract_by_path_messages.Reader.int", struct {
    pub fn requires(reader: *Reader) bool {
        return reader.at <= reader.bytes.len;
    }
    pub fn old(reader: *Reader) usize {
        return reader.at;
    }
    pub fn ensures(_: ?u16, before: usize, reader: *Reader) bool {
        return reader.at <= before + 1;
    }
    pub fn modifies(reader: *Reader) struct { *usize } {
        return .{&reader.at};
    }
});

pub fn proof_int_takes_one_byte_fails() void {
    var storage: [len_max]u8 = undefined;
    var reader = any_reader(&storage);
    one_byte_contract.check(.{&reader});
}

pub const proof_int_takes_one_byte_fails_options: sapo.Options = .{ .should_fail = true, .contract = one_byte_contract.checked };

/// A contract that leaves out what the function writes.
const silent_contract = sapo.Contract("contract_by_path_messages.Reader.int", struct {
    pub fn requires(reader: *Reader) bool {
        return reader.at <= reader.bytes.len;
    }
    pub fn ensures(_: ?u16, reader: *Reader) bool {
        return reader.at <= reader.bytes.len;
    }
});

pub fn proof_int_writes_nothing_fails() void {
    var storage: [len_max]u8 = undefined;
    var reader = any_reader(&storage);
    silent_contract.check(.{&reader});
}

pub const proof_int_writes_nothing_fails_options: sapo.Options = .{ .should_fail = true, .contract = silent_contract.checked };
