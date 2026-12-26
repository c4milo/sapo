//! Proofs of copies whose length an input decides (decision 65). CBMC's own `memcpy` takes much
//! memory for a copy of a free length. With `.copy_len_max`, Sapo copies up to that many items one
//! by one, and a longer copy fails `[unwind]`.

const sapo = @import("sapo");

/// The bytes of one message, which arrives in pieces of any length.
const Collector = struct {
    const capacity = 32;

    bytes: [capacity]u8,
    len: usize,

    pub fn sapo_invariant(collector: Collector) bool {
        return collector.len <= capacity;
    }

    /// Takes the bytes of `piece` that still fit, and gives the rest of the piece.
    fn feed(collector: *Collector, piece: []const u8) []const u8 {
        const taken = @min(piece.len, collector.bytes.len - collector.len);
        @memcpy(collector.bytes[collector.len..][0..taken], piece[0..taken]);
        collector.len += taken;
        return piece[taken..];
    }

    /// Drops the first `count` bytes, and moves the others to the start.
    fn drop(collector: *Collector, count: usize) void {
        const kept = collector.len - count;
        @memmove(collector.bytes[0..kept], collector.bytes[count..collector.len]);
        collector.len = kept;
    }

    /// Moves the bytes up by `count`, to leave room for a header before them.
    fn reserve_header(collector: *Collector, count: usize) void {
        @memmove(collector.bytes[count..][0..collector.len], collector.bytes[0..collector.len]);
        collector.len += count;
    }

    /// Repeats `piece` until the collector is full.
    fn fill(collector: *Collector, piece: []const u8) void {
        while (collector.len < capacity) _ = collector.feed(piece);
    }
};

/// The most bytes of a piece in the proofs.
const piece_max = 5;

/// A piece of 0 to `piece_max` bytes in `storage`.
fn any_piece(storage: *const [piece_max]u8) []const u8 {
    const len = sapo.any(usize);
    sapo.assume(len <= piece_max);
    return storage[0..len];
}

pub const proof_feed_puts_the_piece_at_the_end_options: sapo.Options = .{ .copy_len_max = piece_max, .paths = true };
pub fn proof_feed_puts_the_piece_at_the_end() void {
    const before = sapo.any(Collector);
    const storage = sapo.any([piece_max]u8);
    const piece = any_piece(&storage);
    var collector = before;
    const rest = collector.feed(piece);
    sapo.assert(collector.len - before.len + rest.len == piece.len, "each byte is taken or given back");
    const index = sapo.any(usize);
    sapo.assume(index < collector.len);
    const expected = if (index < before.len) before.bytes[index] else piece[index - before.len];
    sapo.assert(collector.bytes[index] == expected, "the piece follows the bytes before it");
}

/// A message that arrives in two pieces gives the bytes of one that arrives whole.
pub const proof_a_split_changes_nothing_options: sapo.Options = .{ .copy_len_max = piece_max };
pub fn proof_a_split_changes_nothing() void {
    const before = sapo.any(Collector);
    const storage = sapo.any([piece_max]u8);
    const piece = any_piece(&storage);
    const split = sapo.any(usize);
    sapo.assume(split <= piece.len);
    var whole = before;
    _ = whole.feed(piece);
    var parts = before;
    _ = parts.feed(piece[0..split]);
    _ = parts.feed(piece[split..]);
    sapo.assert(whole.len == parts.len, "both collectors hold as many bytes");
    const index = sapo.any(usize);
    sapo.assume(index < whole.len);
    sapo.assert(whole.bytes[index] == parts.bytes[index], "both collectors hold the same bytes");
}

/// A piece of `piece_max` bytes is one byte longer than the option allows, so the proof fails at the copy.
pub const proof_feed_past_the_limit_options: sapo.Options = .{ .copy_len_max = piece_max - 1, .should_fail = true };
pub fn proof_feed_past_the_limit() void {
    var collector = sapo.any(Collector);
    const storage = sapo.any([piece_max]u8);
    _ = collector.feed(any_piece(&storage));
}

/// The source and the target of a `@memmove` overlap, and the kept bytes stay in their order.
pub const proof_drop_keeps_the_others_options: sapo.Options = .{ .copy_len_max = piece_max };
pub fn proof_drop_keeps_the_others() void {
    const before = sapo.any(Collector);
    const count = sapo.any(usize);
    sapo.assume(count <= before.len and before.len - count <= piece_max);
    var collector = before;
    collector.drop(count);
    const index = sapo.any(usize);
    sapo.assume(index < collector.len);
    sapo.assert(collector.bytes[index] == before.bytes[count + index], "the kept bytes are in order");
}

pub const proof_reserve_header_keeps_the_bytes_options: sapo.Options = .{ .copy_len_max = piece_max };
pub fn proof_reserve_header_keeps_the_bytes() void {
    const before = sapo.any(Collector);
    const count = sapo.any(usize);
    sapo.assume(before.len <= piece_max and count <= Collector.capacity - before.len);
    var collector = before;
    collector.reserve_header(count);
    const index = sapo.any(usize);
    sapo.assume(index < before.len);
    sapo.assert(collector.bytes[count + index] == before.bytes[index], "the bytes are in order after the header");
}

fn fill_holds(collector: *Collector, piece: []const u8) bool {
    return collector.len <= Collector.capacity and piece.len > 0;
}

/// The bytes that the collector still lacks.
fn fill_falls(collector: *Collector, piece: []const u8) usize {
    _ = piece;
    return Collector.capacity - collector.len;
}

/// The invariant takes any number of pieces, and `.copy_len_max` bounds each one.
pub const proof_fill_ends_options: sapo.Options = .{ .copy_len_max = piece_max, .solver = .cadical, .loop_invariants = &.{
    sapo.loop_invariant(Collector.fill, fill_holds, .{ .values = &.{ "collector", "piece" }, .modifies = &.{"collector"}, .decreases = fill_falls }),
} };
pub fn proof_fill_ends() void {
    var collector = sapo.any(Collector);
    const storage = sapo.any([piece_max]u8);
    const piece = any_piece(&storage);
    sapo.assume(piece.len > 0);
    collector.fill(piece);
    sapo.assert(collector.len == Collector.capacity, "the collector is full");
}

/// Copies the `len` bytes that a C caller gives behind `source`.
fn take_from_c(target: *[piece_max]u8, source: [*]const u8, len: usize) void {
    @memcpy(target[0..len], source[0..len]);
}

/// The slip: the caller counts one byte more than the source holds. Zig has no check for it.
pub const proof_c_source_too_short_options: sapo.Options = .{ .copy_len_max = piece_max, .should_fail = true };
pub fn proof_c_source_too_short() void {
    const source = sapo.any([piece_max - 1]u8);
    var target: [piece_max]u8 = @splat(0);
    const len = sapo.any(usize);
    sapo.assume(len <= source.len + 1);
    take_from_c(&target, &source, len);
}

/// Copies `source` to the room that a C caller gives behind `target`.
fn give_to_c(target: [*]u8, source: []const u8) void {
    @memcpy(target[0..source.len], source);
}

/// The slip: the room of the caller holds one byte less than the source.
pub const proof_c_target_too_short_options: sapo.Options = .{ .copy_len_max = piece_max, .should_fail = true };
pub fn proof_c_target_too_short() void {
    const storage = sapo.any([piece_max]u8);
    var target: [piece_max - 1]u8 = @splat(0);
    give_to_c(&target, any_piece(&storage));
}

/// The slip: a `@memcpy` where the bytes overlap, in a function with no safety checks.
fn drop_first_slip(bytes: *[piece_max]u8, len: usize) void {
    @setRuntimeSafety(false);
    @memcpy(bytes[0..len], bytes[1..][0..len]);
}

pub const proof_overlap_without_safety_options: sapo.Options = .{ .copy_len_max = piece_max, .should_fail = true };
pub fn proof_overlap_without_safety() void {
    var bytes = sapo.any([piece_max]u8);
    const len = sapo.any(usize);
    sapo.assume(len < bytes.len);
    drop_first_slip(&bytes, len);
}

/// A line of a name, with a mark before the name when the message has one.
fn marked(has_mark: bool, mark: *const [4]u8) [12]u8 {
    var line: [12]u8 = @splat(' ');
    const start: []const u8 = if (has_mark) mark else "";
    @memcpy(line[0..start.len], start);
    return line;
}

/// `""` is an object of a single byte. CBMC's own copy from it or from `mark` can give the line any
/// bytes, so this proof fails without `.copy_len_max`.
pub const proof_a_mark_comes_first_options: sapo.Options = .{ .copy_len_max = 4 };
pub fn proof_a_mark_comes_first() void {
    const mark = sapo.any([4]u8);
    const line = marked(true, &mark);
    sapo.assert(line[0] == mark[0] and line[3] == mark[3] and line[4] == ' ', "the mark lies at the start");
    sapo.assert(marked(false, &mark)[0] == ' ', "a message with no mark has none");
    const has_mark = sapo.any(bool);
    sapo.assert(marked(has_mark, &mark)[3] == (if (has_mark) mark[3] else ' '), "the last byte of the mark arrives");
}
