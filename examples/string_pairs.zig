//! A message of strings that the code walks twice. Each string ends at a zero byte, so each walk
//! searches for one. The stub of a contract may give each search another result, and then the second
//! walk is not the walk that the first one checked. Here ghost state holds the result of each search.

const std = @import("std");
const sapo = @import("sapo");
const find_byte = sapo.std_contracts.find_byte;

/// Whether the payload is a list of settings: a name and a value, each with a zero byte at its end,
/// up to an empty name in the last byte.
pub fn is_valid(payload: []const u8) bool {
    var at: usize = 0;
    while (at < payload.len) {
        const name_end = std.mem.findScalarPos(u8, payload, at, 0) orelse return false;
        if (name_end == at) return at + 1 == payload.len;
        const value_end = std.mem.findScalarPos(u8, payload, name_end + 1, 0) orelse return false;
        at = value_end + 1;
    }
    return false;
}

pub const Setting = struct { name: []const u8, value: []const u8 };

/// The settings of a payload that `is_valid` took. `next` trusts that each string has its end.
pub const Settings = struct {
    payload: []const u8,
    at: usize = 0,

    pub fn next(settings: *Settings) ?Setting {
        const name = settings.string();
        if (name.len == 0) return null;
        return .{ .name = name, .value = settings.string() };
    }

    fn string(settings: *Settings) []const u8 {
        const start = settings.at;
        const end = std.mem.findScalarPos(u8, settings.payload, start, 0).?;
        settings.at = end + 1;
        return settings.payload[start..end];
    }
};

/// The count of the settings.
pub fn count(payload: []const u8) usize {
    var settings: Settings = .{ .payload = payload };
    var total: usize = 0;
    while (settings.next()) |_| total += 1;
    return total;
}

/// The most bytes of a payload in the proofs.
const payload_len_max = 24;

/// Ghost state: whether the settings from each position to the end of the payload are valid.
var rest_valid: [payload_len_max + 1]bool = undefined;

/// Ghost state: the first zero byte from each position on, or the length when there is none.
var zero_at: [payload_len_max + 1]u8 = undefined;

fn first_zero(payload: []const u8, at: usize) usize {
    if (at == payload.len or payload[at] == 0) return at;
    return zero_at[at + 1];
}

fn is_rest_valid(payload: []const u8, at: usize) bool {
    const name_end: usize = zero_at[at];
    if (name_end >= payload.len) return false;
    if (name_end == at) return at + 1 == payload.len;
    const value_end: usize = zero_at[name_end + 1];
    return name_end < value_end and value_end < payload.len and rest_valid[value_end + 1];
}

/// What the ghost state holds at a position. It reads later positions alone, so each payload has
/// exactly one ghost state that agrees with it.
fn agrees(payload: []const u8, at: usize) bool {
    const zero: usize = zero_at[at];
    return at <= zero and zero <= payload.len and zero == first_zero(payload, at) and
        rest_valid[at] == is_rest_valid(payload, at);
}

/// Any payload, with the ghost state that agrees with it.
fn any_payload(storage: *[payload_len_max]u8) []const u8 {
    const payload: []const u8 = sapo.any_slice(u8, storage);
    zero_at = sapo.any([payload_len_max + 1]u8);
    rest_valid = sapo.any([payload_len_max + 1]bool);
    sapo.assume(sapo.forall(zero_at.len, payload.len + 1, payload, agrees));
    return payload;
}

/// The search for a zero byte of the payload, from the ghost state. Two searches from one position
/// give one result.
fn find_zero(payload: []const u8, start: usize, value: u8) ?usize {
    sapo.assert(value == 0, "each search is for a zero byte");
    if (start >= payload.len or zero_at[start] == payload.len) return null;
    return zero_at[start];
}

const search = sapo.stub_private("mem.findScalarPos", find_zero);

/// Holds before each pass of the check: the rest is valid where the whole payload is.
fn is_valid_holds(at: usize, payload: []const u8) bool {
    return at <= payload.len and rest_valid[at] == rest_valid[0];
}

/// Holds before each pass of the second walk: the rest is valid.
fn count_holds(settings: Settings, total: usize, payload: []const u8) bool {
    return settings.at < payload.len and rest_valid[settings.at] and total <= settings.at / 3;
}

fn count_left(settings: Settings, _: usize, payload: []const u8) usize {
    return payload.len - settings.at;
}

/// The second walk stays inside each payload of up to 24 bytes that the first walk took, and ends.
pub fn proof_count_of_a_valid_payload() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = any_payload(&storage);
    if (!is_valid(payload)) return;
    const total = count(payload);
    sapo.assert(total <= payload.len / 3, "a setting takes three bytes at least");
    sapo.cover(total == 3, "three settings");
}

pub const proof_count_of_a_valid_payload_options: sapo.Options = .{
    .stubs = &.{search},
    .loop_invariants = &.{
        sapo.loop_invariant(is_valid, is_valid_holds, .{ .values = &.{ "at", "payload" } }),
        sapo.loop_invariant(count, count_holds, .{
            .values = &.{ "settings", "total", "payload" },
            .modifies = &.{"settings.at"},
            .decreases = count_left,
        }),
    },
};

/// Makes the ghost state of a payload from its end, so each position reads one that is done.
fn make_ghost_state(payload: []const u8, zeros: []u8, rest: []bool) void {
    var left: usize = payload.len + 1;
    while (left > 0) : (left -= 1) {
        zeros[left - 1] = @intCast(first_zero(payload, left - 1));
        rest[left - 1] = is_rest_valid(payload, left - 1);
    }
}

/// Any position. The proof takes each one, so a fact about this one holds for all.
var position: usize = 0;

fn make_holds(left: usize, payload: []const u8) bool {
    if (left > payload.len + 1) return false;
    if (left <= payload.len and (zero_at[left] < left or zero_at[left] > payload.len)) return false;
    return position < left or position > payload.len or agrees(payload, position);
}

/// The first proof assumes a ghost state that agrees at each position. Each payload has one, so the
/// assumption leaves out no payload.
pub fn proof_each_payload_has_a_ghost_state() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload: []const u8 = sapo.any_slice(u8, &storage);
    position = sapo.any(usize);
    make_ghost_state(payload, &zero_at, &rest_valid);
    if (position <= payload.len) sapo.assert(agrees(payload, position), "the ghost state agrees at each position");
}

pub const proof_each_payload_has_a_ghost_state_options: sapo.Options = .{
    .loop_invariants = &.{sapo.loop_invariant(make_ghost_state, make_holds, .{
        .values = &.{ "left", "payload" },
        .modifies = &.{ "zeros", "rest" },
    })},
};

/// `find_zero` gives what the search of `std.mem` gives. The contract says that no byte before the
/// result holds a zero, for the byte at `find_byte.index`. So `index` is the result of `find_zero`.
pub fn proof_find_zero_is_the_search() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = any_payload(&storage);
    const start = sapo.any(usize);
    const expected = find_zero(payload, start, 0);
    find_byte.index = expected orelse 0;
    const found = std.mem.findScalarPos(u8, payload, start, 0);
    sapo.assert((found == null) == (expected == null), "both find a zero byte, or none does");
    if (found) |at| sapo.assert(at == expected.?, "both find the same zero byte");
}

pub const proof_find_zero_is_the_search_options: sapo.Options = .{
    .unwind = payload_len_max + 2,
    .stubs = &.{find_byte.stub},
};

/// Checks the contract of the search for each slice as long as a payload.
pub fn proof_search_contract() void {
    var storage: [payload_len_max]u8 = undefined;
    find_byte.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize), sapo.any(u8) });
}

pub const proof_search_contract_options: sapo.Options = .{
    .unwind = 17,
    .contract = find_byte.checked,
    .loop_invariants = find_byte.loop_invariants,
};

/// The slip: the second walk of a payload that no first walk checked.
pub fn proof_count_of_any_payload_slip() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = any_payload(&storage);
    sapo.assume(payload.len <= 4);
    _ = count(payload);
}

pub const proof_count_of_any_payload_slip_options: sapo.Options = .{ .unwind = 6, .stubs = &.{search}, .should_fail = true };
