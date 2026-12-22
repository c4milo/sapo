//! A module of types whose methods `sapo.automatic` proves (decisions 33 and 62): two types that
//! state their rules, and an enum. Three methods have a slip. A last type states no rule.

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

/// An enum needs no rule: each value that `sapo.any` gives it has a name.
pub const Weekday = enum(u8) {
    monday = 1,
    tuesday,
    wednesday,
    thursday,
    friday,
    saturday,
    sunday,

    pub fn is_weekend(day: Weekday) bool {
        return day == .saturday or day == .sunday;
    }

    /// The days until Saturday. The slip: Sunday comes after Saturday, so the subtraction
    /// overflows.
    pub fn until_saturday(day: Weekday) u8 {
        return @intFromEnum(Weekday.saturday) - @intFromEnum(day);
    }
};

/// A type that states no rule. The set proves none of its functions, and the report says so.
pub const Rectangle = struct {
    width: u16,
    height: u16,

    pub fn area(rectangle: Rectangle) u16 {
        return rectangle.width * rectangle.height;
    }

    pub fn perimeter(rectangle: Rectangle) u16 {
        return 2 * (rectangle.width + rectangle.height);
    }
};
