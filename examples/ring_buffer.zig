//! A bounded queue in a ring of slots, as a network buffer, a log or a queue between two parts of
//! a program holds its items. The index arithmetic wraps at the end of the slots, and an
//! off-by-one in the check of a full ring writes over the oldest item.
//!
//! The technique: compare the ring with a model, a queue that is slow and easy to read. A proof
//! makes any sequence of pushes and pops on both, with any items, and requires the same answer
//! from each after each step. Eight steps are enough for the start of the ring to wrap.

const sapo = @import("sapo");

/// The slots of the ring.
const capacity = 3;

/// The operations of each proof: enough for the start of the ring to pass the last slot twice.
const steps = 2 * capacity + 2;

const Ring = struct {
    items: [capacity]u8 = undefined,
    /// The slot of the oldest item.
    head: usize = 0,
    /// The items that the ring holds.
    count: usize = 0,
};

fn push(ring: *Ring, item: u8) error{Full}!void {
    if (ring.count == capacity) return error.Full;
    ring.items[(ring.head + ring.count) % capacity] = item;
    ring.count += 1;
}

/// A slip: `>` in place of `==`. A push to a full ring writes over the oldest item.
fn push_over_full(ring: *Ring, item: u8) error{Full}!void {
    if (ring.count > capacity) return error.Full;
    ring.items[(ring.head + ring.count) % capacity] = item;
    ring.count += 1;
}

fn pop(ring: *Ring) ?u8 {
    if (ring.count == 0) return null;
    const item = ring.items[ring.head];
    ring.head = (ring.head + 1) % capacity;
    ring.count -= 1;
    return item;
}

/// The queue that the ring must act as: the oldest item is always in the first slot, and a pop
/// moves each other item down one slot.
const Model = struct {
    items: [capacity]u8 = undefined,
    count: usize = 0,

    fn push(model: *Model, item: u8) error{Full}!void {
        if (model.count == capacity) return error.Full;
        model.items[model.count] = item;
        model.count += 1;
    }

    fn pop(model: *Model) ?u8 {
        if (model.count == 0) return null;
        const item = model.items[0];
        for (1..model.count) |index| model.items[index - 1] = model.items[index];
        model.count -= 1;
        return item;
    }
};

/// Makes `steps` operations, each a push of any item or a pop, on a ring and on the model.
fn run_against_the_model(comptime push_into: fn (*Ring, u8) error{Full}!void) void {
    var ring: Ring = .{};
    var model: Model = .{};
    for (0..steps) |_| {
        if (sapo.any(bool)) {
            const item = sapo.any(u8);
            const pushed = if (push_into(&ring, item)) true else |_| false;
            const model_pushed = if (model.push(item)) true else |_| false;
            sapo.assert(pushed == model_pushed, "the ring refuses a push when the model does");
        } else {
            sapo.assert(pop(&ring) == model.pop(), "a pop gives the item that the model gives");
        }
        sapo.assert(ring.count == model.count, "the ring holds as many items as the model");
    }
    sapo.cover(ring.count == capacity and ring.head != 0, "the items of a full ring can wrap past the last slot");
}

pub fn proof_ring_acts_as_the_model() void {
    run_against_the_model(push);
}

pub const proof_ring_acts_as_the_model_options: sapo.Options = .{ .unwind = steps + 1 };

pub fn proof_ring_over_full_loses_an_item() void {
    run_against_the_model(push_over_full);
}

pub const proof_ring_over_full_loses_an_item_options: sapo.Options = .{
    .unwind = steps + 1,
    .should_fail = true,
};
