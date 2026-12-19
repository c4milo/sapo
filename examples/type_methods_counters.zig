//! A module of two types that state their rules (decision 33). `sapo.automatic` over the module
//! proves each method of both types. Two methods have a slip.

const sapo = @import("sapo");

/// A counter that stays at most its limit.
pub const Counter = struct {
    count: u8,
    limit: u8,

    pub fn sapo_invariant(counter: Counter) bool {
        return counter.count <= counter.limit;
    }

    pub fn init(limit: u8) Counter {
        return .{ .count = 0, .limit = limit };
    }

    /// The slip: the count can pass the limit.
    pub fn add(counter: *Counter, amount: u8) void {
        counter.count +|= amount;
    }

    /// The counts left. The rule keeps the subtraction from an overflow.
    pub fn left(counter: Counter) u8 {
        return counter.limit - counter.count;
    }
};

/// A window of a slice of bytes. Its start is at most its end, and its end at most the length.
pub const Window = struct {
    bytes: []const u8,
    start: usize,
    end: usize,

    pub fn sapo_any() Window {
        return .{ .bytes = sapo.any_new_slice(u8, 4), .start = sapo.any(usize), .end = sapo.any(usize) };
    }

    pub fn sapo_invariant(window: *const Window) bool {
        return window.start <= window.end and window.end <= window.bytes.len;
    }

    pub fn init(bytes: []const u8) Window {
        return .{ .bytes = bytes, .start = 0, .end = bytes.len };
    }

    /// The first byte of the window, or null when it is empty.
    pub fn first(window: Window) ?u8 {
        if (window.start == window.end) return null;
        return window.bytes[window.start];
    }

    /// The slip: the start can pass the end.
    pub fn drop(window: *Window, count: usize) void {
        window.start +|= count;
    }
};
