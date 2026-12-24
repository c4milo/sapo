//! A message that the code walks twice. The first walk checks each length. The second one, an
//! iterator over the same bytes, trusts it. An invariant of one loop cannot name what the other
//! loop saw, so ghost state holds it: whether the rest of the payload is valid from each position.

const sapo = @import("sapo");

/// Whether the payload is a list of records: a length, then that many bytes, up to a length of 0
/// in the last byte.
pub fn is_valid(payload: []const u8) bool {
    var at: usize = 0;
    while (at < payload.len) {
        const len = payload[at];
        if (len == 0) return at + 1 == payload.len;
        at += 1;
        if (len > payload.len - at) return false;
        at += len;
    }
    return false;
}

/// The records of a payload that `is_valid` took. `next` checks no length again.
pub const Records = struct {
    payload: []const u8,
    at: usize = 0,

    pub fn next(records: *Records) ?[]const u8 {
        const len = records.payload[records.at];
        if (len == 0) return null;
        const start = records.at + 1;
        records.at = start + len;
        return records.payload[start..records.at];
    }
};

/// The length of the longest record.
pub fn longest(payload: []const u8) usize {
    var records: Records = .{ .payload = payload };
    var most: usize = 0;
    while (records.next()) |record| most = @max(most, record.len);
    return most;
}

/// The most bytes of a payload in the proofs.
const payload_len_max = 64;

/// Ghost state: whether the records from each position to the end of the payload are valid.
var rest_valid: [payload_len_max + 1]bool = undefined;

/// What `rest_valid` holds at a position. It reads `rest_valid` at a later position alone, so each
/// payload has exactly one `rest_valid` that agrees with it.
fn is_rest_valid(payload: []const u8, at: usize) bool {
    if (at >= payload.len) return false;
    const len = payload[at];
    if (len == 0) return at + 1 == payload.len;
    const start = at + 1;
    return len <= payload.len - start and rest_valid[start + len];
}

fn agrees(payload: []const u8, at: usize) bool {
    return rest_valid[at] == is_rest_valid(payload, at);
}

/// Holds before each pass of the check: the rest is valid where the whole payload is.
fn is_valid_holds(at: usize, payload: []const u8) bool {
    return at <= payload.len and rest_valid[at] == rest_valid[0];
}

/// Holds before each pass of the second walk: the rest is valid.
fn longest_holds(records: Records, most: usize, payload: []const u8) bool {
    return records.at < payload.len and rest_valid[records.at] and most < payload.len;
}

fn longest_left(records: Records, _: usize, payload: []const u8) usize {
    return payload.len - records.at;
}

/// The second walk stays inside each payload of up to 64 bytes that the first walk took, and ends.
pub fn proof_longest_of_a_valid_payload() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = sapo.any_slice(u8, &storage);
    rest_valid = sapo.any([payload_len_max + 1]bool);
    sapo.assume(sapo.forall(rest_valid.len, payload.len + 1, payload, agrees));
    if (!is_valid(payload)) return;
    sapo.assert(longest(payload) < payload.len, "a record is shorter than the payload");
}

pub const proof_longest_of_a_valid_payload_options: sapo.Options = .{
    .memory_mib = 3072,
    .loop_invariants = &.{
        sapo.loop_invariant(is_valid, is_valid_holds, .{ .values = &.{ "at", "payload" } }),
        sapo.loop_invariant(longest, longest_holds, .{
            .values = &.{ "records", "most", "payload" },
            .modifies = &.{"records.at"},
            .decreases = longest_left,
        }),
    },
};

/// Makes the `rest_valid` of a payload from its end, so each position reads one that is done.
fn make_rest_valid(payload: []const u8, rest: []bool) void {
    var left: usize = payload.len + 1;
    while (left > 0) : (left -= 1) rest[left - 1] = is_rest_valid(payload, left - 1);
}

/// Any position. The proof takes each one, so a fact about this one holds for all.
var position: usize = 0;

fn make_holds(left: usize, payload: []const u8) bool {
    return left <= payload.len + 1 and (position < left or position > payload.len or agrees(payload, position));
}

/// The proof above assumes a `rest_valid` that agrees at each position. Each payload has one, so
/// the assumption leaves out no payload.
pub fn proof_each_payload_has_a_rest_valid() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = sapo.any_slice(u8, &storage);
    position = sapo.any(usize);
    make_rest_valid(payload, &rest_valid);
    if (position <= payload.len) sapo.assert(agrees(payload, position), "rest_valid agrees at each position");
}

pub const proof_each_payload_has_a_rest_valid_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(make_rest_valid, make_holds, .{
        .values = &.{ "left", "payload" },
        .modifies = &.{"rest"},
    })},
};

/// The slip: the second walk of a payload that no first walk checked.
pub fn proof_longest_of_any_payload_slip() void {
    var storage: [4]u8 = undefined;
    _ = longest(sapo.any_slice(u8, &storage));
}

pub const proof_longest_of_any_payload_slip_options: sapo.Options = .{ .unwind = 6, .should_fail = true };
