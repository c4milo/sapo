//! The lines that the report writes for the examples of values that no type holds: reads of
//! undefined memory (decision 58), and values that an enum or an error set does not name (decision
//! 63). It also holds those of the copies of a free length (decision 65), and of the casts of vectors
//! (decisions 70 and 71). `checks.zig` reads them.

pub const undefined_reads = [_][]const u8{
    "examples/undefined.zig:36:40: note: [undefined] a read of undefined memory\n",
    "examples/undefined.zig:62:18: note: [undefined] a read of undefined memory\n",
    "examples/undefined.zig:125:21: note: [undefined] a read of undefined memory\n",
    "examples/undefined.zig:229:16: note: [undefined] a read of undefined memory\n",
    "examples/undefined.zig:267:16: note: [undefined] a read of undefined memory\n",
    "examples/undefined.zig:308:17: note: [undefined] a read of undefined memory\n",
};

pub const copies = [_][]const u8{
    "examples/copies.zig:21:66: note: [unwind] a copy here can take more items than the proof's .copy_len_max allows\n",
    "examples/copies.zig:146:35: note: [precondition_instance] memcpy source region readable\n",
    "examples/copies.zig:161:19: note: [precondition_instance] memcpy destination region writeable\n",
    "examples/copies.zig:175:38: note: [precondition_instance] memcpy src/dst overlap\n",
};

/// The cast to a float is not decided, and it is no failure of the code (decision 70).
pub const bit_casts = [_][]const u8{
    "sapo: proof_index_of_finds_the_first: PROVED in ",
    "sapo: proof_items_of_other_widths: PROVED in ",
    "examples/bit_cast.zig:59:16: note: [assert] only the first lane counts\n",
    "sapo: proof_a_cast_to_a_float_is_not_decided: NOT DECIDED in ",
    "examples/bit_cast.zig:95: error: [bit_cast] Sapo cannot write this @bitCast of a vector, which Zig's C gets wrong (not decided)\n",
};

/// A loop with an invariant holds vector operations, and a wrong step breaks the invariant (decision 71).
pub const vector_invariant = [_][]const u8{
    "sapo: proof_search_contract: PROVED in ",
    "sapo: proof_a_pair_holds_no_zero: PROVED in ",
    "examples/vector_invariant.zig:99: note: [loop_invariant] a pass of the loop breaks the loop invariant\n",
};

/// The invariant of a `for` loop names the passes that it finished (decision 72).
pub const for_invariant = [_][]const u8{
    "sapo: proof_escape_fits_in_two_bytes_each: PROVED in ",
    "examples/for_invariant.zig:15:15: note: [index_out_of_bounds] index out of bounds\n",
};

/// An invariant for each list of a message, and the slip that takes the bytes of a null (decision 72).
pub const message_lists = [_][]const u8{
    "sapo: proof_each_item_is_checked: PROVED in ",
    "examples/message_lists.zig:54:38: note: [integer_out_of_bounds] integer does not fit in destination type\n",
    "    in bytes_of_slip at examples/message_lists.zig:54\n    in proof_bytes_of_slip at examples/message_lists.zig:112\n",
};

/// Ghost state tells the second walk of a payload what the first one checked (decision 65).
pub const second_walk = [_][]const u8{
    "sapo: proof_longest_of_a_valid_payload: PROVED in ",
    "sapo: proof_each_payload_has_a_rest_valid: PROVED in ",
    "examples/second_walk.zig:27:36: note: [index_out_of_bounds] index out of bounds\n",
};

/// Ghost state gives two searches from one position one result (decision 65).
pub const string_pairs = [_][]const u8{
    "sapo: proof_count_of_a_valid_payload: PROVED in ",
    "examples/string_pairs.zig:121:15: note: [cover] three settings: SATISFIED\n",
    "sapo: proof_each_payload_has_a_ghost_state: PROVED in ",
    "sapo: proof_find_zero_is_the_search: PROVED in ",
    "examples/string_pairs.zig:37:74: note: [unwrap_null] attempt to use null value\n",
};

/// One call of a scanner from any state covers each way that the reads split a stream (decision 65).
pub const split_reads = [_][]const u8{
    "sapo: proof_next_gives_the_message_of_the_stream: PROVED in ",
    "examples/split_reads.zig:100:15: note: [cover] a read ended in the header, and this one holds more: SATISFIED\n",
    "examples/split_reads.zig:112:16: note: [assert] one of the reads gives the message\n",
};

/// The lines of the operations and of the slip (decision 53).
pub const vector = [_][]const u8{
    "sapo: proof_line_len_finds_the_first_end: PROVED in ",
    "examples/vector.zig:38:42: note: [index_out_of_bounds] index out of bounds\n",
    "    in line_len_slip at examples/vector.zig:38\n",
    "examples/vector.zig:21: note: [unwind] a loop here can run more times than the proof's .unwind allows\n",
    "    in line_len at examples/vector.zig:21\n",
};

/// The failure in the stub's caller, and the call with no stub (decision 52).
pub const extern_stub = [_][]const u8{
    "examples/extern_stub.zig:22:22: note: [integer_out_of_bounds] integer does not fit in destination type\n",
    "    input i64 = -1 (0xffffffffffffffff) at examples/extern_stub.zig:29\n" ++
        "    in received_slip at examples/extern_stub.zig:22\n",
    "examples/extern_stub.zig:14: note: [no-body] no body for callee device_read; give the proof a stub of it with sapo.stub\n",
    "sapo: proof_received_fits: PROVED in ",
};

/// A text with a zero inside, which the slip writes, reads back shorter.
pub const round_trip = [_][]const u8{
    "sapo: proof_text_reads_back: PROVED in ",
    "examples/round_trip.zig:126:16: note: [assert] the text reads back\n",
    "sapo: proof_optional_reads_back: PROVED in ",
    "examples/round_trip.zig:178:15: note: [cover] a setting can fill the buffer: SATISFIED\n",
};

/// CBMC 6.11.0 alone gives the first and the last of these proofs the wrong verdict (decision 74).
pub const pointer_moves = [_][]const u8{
    "sapo: proof_the_write_is_after_the_header: PROVED in ",
    "sapo: proof_trimmed_text_ends_in_no_space: PROVED in ",
    "sapo: proof_the_write_changes_nothing_slip: FAILED, as should_fail expects in ",
    "examples/pointer_moves.zig:37:16: note: [assert] the byte after the header stays\n",
};

pub const enum_values = [_][]const u8{
    "examples/enum_values.zig:19:12: note: [invalid_enum_value] invalid enum value\n    input u8 = ",
    "examples/enum_values.zig:43:20: note: [corrupt_switch] switch on corrupt value\n",
    "examples/enum_values.zig:58:18: note: [invalid_enum_value] invalid enum value\n",
    "examples/enum_values.zig:86:27: note: [invalid_error_code] invalid error code\n    input u8 = 1 (0x1) at ",
};

pub const report_text = [_][]const u8{
    "examples/report_text.zig:15:27: note: [integer_overflow] integer overflow\n",
    "    in index_after at examples/report_text.zig:15\n    in proof_index_after_any_index at examples/report_text.zig:25\n",
    "examples/report_text.zig:34:16: note: [assert] a record starts with \\x1e, and not with \\xff\n",
};

pub const backend_branches = [_][]const u8{
    "examples/backend.zig:23:12: note: [invalid_enum_value] invalid enum value\n    input u8 = ",
    "examples/backend.zig:36:28: note: [invalid_enum_value] invalid enum value\n    input u8 = ",
};
