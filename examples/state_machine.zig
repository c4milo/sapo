//! The state machine of a connection, as a protocol such as TLS defines it: a handshake first,
//! then data, then a close. A state machine that accepts a message in the wrong state lets a
//! peer skip a step, such as sending data before the handshake ends.
//!
//! The technique: feed any sequence of events to the machine, and keep ghost state beside it.
//! Ghost state is a value that only the proof keeps, here which events the machine has accepted.
//! Each property then reads the ghost state: "data only after the handshake", and "nothing after
//! a close". `sapo.any(Event)` gives each named event, and no other value.

const sapo = @import("sapo");

/// The events of each proof: enough to reach each state and leave it.
const steps = 6;

const State = enum { idle, handshake, open, closed };

const Event = enum { start, handshake_done, send, close };

/// The state after `event`, or an error when `state` does not accept `event`.
fn next(state: State, event: Event) error{Refused}!State {
    return switch (state) {
        .idle => switch (event) {
            .start => .handshake,
            .close => .closed,
            else => error.Refused,
        },
        .handshake => switch (event) {
            .handshake_done => .open,
            .close => .closed,
            else => error.Refused,
        },
        .open => switch (event) {
            .send => .open,
            .close => .closed,
            else => error.Refused,
        },
        .closed => error.Refused,
    };
}

/// A slip: the handshake state accepts data, as a server that takes early data does.
fn next_early_send(state: State, event: Event) error{Refused}!State {
    if (state == .handshake and event == .send) return .handshake;
    return next(state, event);
}

/// The events that the machine has accepted. Only the proof keeps this state.
const Ghost = struct {
    handshake_done: bool = false,
    closed: bool = false,
};

/// Feeds `steps` events to the machine, and checks each event that it accepts against the ghost
/// state.
fn run_any_events(comptime step: fn (State, Event) error{Refused}!State) void {
    var state: State = .idle;
    var ghost: Ghost = .{};
    var sent = false;
    for (0..steps) |_| {
        const event = sapo.any(Event);
        state = step(state, event) catch continue;
        sapo.assert(!ghost.closed, "a closed connection accepts no event");
        if (event == .send) {
            sapo.assert(ghost.handshake_done, "data comes only after the handshake");
            sent = true;
        }
        if (event == .handshake_done) ghost.handshake_done = true;
        if (event == .close) ghost.closed = true;
    }
    sapo.cover(sent and ghost.closed, "a connection can send data and then close");
}

pub fn proof_connection_keeps_its_order() void {
    run_any_events(next);
}

pub fn proof_connection_early_send_skips_the_handshake() void {
    run_any_events(next_early_send);
}

pub const proof_connection_early_send_skips_the_handshake_options: sapo.Options = .{ .should_fail = true };
