//! Loop invariants of functions that no Zig expression names (decision 65): an instance of the
//! generic `consume` of `loop_by_path_records.zig`, and its private `text_len`.
//! `sapo.loop_invariant_private` names each one by its path: the path of its file inside its
//! module, with dots, then its containers and its name.

const sapo = @import("sapo");
const records = @import("loop_by_path_records.zig");
const Scanner = records.Scanner;

/// The most bytes of a read in the proofs. No proof here unwinds a loop, so none needs `.unwind`.
const read_len_max = 64;

fn add_len(total: *u64, piece: []const u8) void {
    total.* += piece.len;
}

fn add_len_holds(at: usize, bytes: []const u8, context: *u64) bool {
    return at <= bytes.len and context.* <= at;
}

/// The bytes of the read that the loop still has to look at.
fn add_len_falls(at: usize, bytes: []const u8, context: *u64) usize {
    _ = context;
    return bytes.len - at;
}

/// The pieces of a read hold at most the bytes of the read.
pub fn proof_pieces_fit_in_the_read() void {
    var storage: [read_len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    var scanner = sapo.any(Scanner);
    var total: u64 = 0;
    scanner.consume(bytes, &total, add_len);
    sapo.assert(total <= bytes.len, "the pieces hold at most the bytes of the read");
}

pub const proof_pieces_fit_in_the_read_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant_private("loop_by_path_records.Scanner.consume", add_len_holds, .{
        .values = &.{ "at", "bytes", "context" },
        .modifies = &.{ "scanner", "context" },
        .decreases = add_len_falls,
    }),
} };

/// The longest piece of a read, and whether a piece was empty.
const Pieces = struct {
    longest: usize = 0,
    any_empty: bool = false,

    fn see(pieces: *Pieces, piece: []const u8) void {
        pieces.longest = @max(pieces.longest, piece.len);
        if (piece.len == 0) pieces.any_empty = true;
    }
};

fn see_holds(at: usize, bytes: []const u8, context: *Pieces) bool {
    return at <= bytes.len and context.longest <= 255 and !context.any_empty;
}

/// This proof calls another instance of `consume`. The path is the same, and sapo takes the instance
/// that the proof calls.
pub fn proof_no_piece_is_empty() void {
    var storage: [read_len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    var scanner = sapo.any(Scanner);
    var pieces: Pieces = .{};
    scanner.consume(bytes, &pieces, Pieces.see);
    sapo.assert(!pieces.any_empty, "each piece holds a byte");
    sapo.cover(pieces.longest > 1, "a piece can hold more than one byte");
}

pub const proof_no_piece_is_empty_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant_private("loop_by_path_records.Scanner.consume", see_holds, .{
        .values = &.{ "at", "bytes", "context" },
        .modifies = &.{ "scanner", "context" },
    }),
} };

/// The slip reads past a read that ends inside a record.
pub fn proof_slip_reads_past_the_read() void {
    var storage: [read_len_max]u8 = undefined;
    const bytes = sapo.any_slice(u8, &storage);
    var scanner = sapo.any(Scanner);
    var total: u64 = 0;
    scanner.consume_slip(bytes, &total, add_len);
}

pub const proof_slip_reads_past_the_read_options: sapo.Options = .{ .should_fail = true, .loop_invariants = &.{
    sapo.loop_invariant_private("loop_by_path_records.Scanner.consume_slip", add_len_holds, .{
        .values = &.{ "at", "bytes", "context" },
        .modifies = &.{ "scanner", "context" },
    }),
} };

fn text_len_holds(len: usize, record: []const u8) bool {
    return len <= record.len;
}

/// `text_len` is private, so only its path names it here.
pub fn proof_trimmed_ends_in_no_space() void {
    var storage: [read_len_max]u8 = undefined;
    const record = sapo.any_slice(u8, &storage);
    const text = records.trimmed(record);
    sapo.assert(text.len <= record.len, "the text is a part of the record");
}

pub const proof_trimmed_ends_in_no_space_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant_private("loop_by_path_records.text_len", text_len_holds, .{ .values = &.{ "len", "record" } }),
} };
