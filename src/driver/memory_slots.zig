//! The slots of memory that every run of Sapo's driver shares (decision 20). Each driver keeps the
//! memory limits of its own runs within `--memory-total`, but it does not see the runs of another
//! driver. So before a run starts, its driver locks one slot file for each `slot_mib` of the run's
//! limit, in a directory that every build of the user shares. The driver unlocks the slots when
//! the run ends, and the kernel unlocks them when the driver dies.
//!
//! A lock belongs to the open file, not to the process: two runs of one driver exclude each other
//! as two drivers do. Zig takes the lock with `O_EXLOCK` on macOS and with `flock` on Linux.

const std = @import("std");
const Io = std.Io;

/// The MiB of memory that one slot stands for.
pub const slot_mib = 1024;

/// The most slots of a total: 1 TiB of memory.
pub const slots_max = 1024;

/// The most MiB that `--memory-total` may give, which `slots_max` slots hold.
pub const memory_total_mib_max = slots_max * slot_mib;

/// The bytes of the name of a slot file: `slot-` and at most four digits.
const name_len_max = 16;

/// The tries to open one slot file. On a new macOS runner, an open that made a slot file gave
/// FileNotFound while other drivers made the same file. Each try after the first makes the
/// directory again and opens it again.
const open_tries_max = 3;

pub const OpenError = Io.Dir.CreateDirPathError || Io.Dir.OpenError;

pub const TakeError = Io.File.OpenError || OpenError;

/// The slots of a memory total, in a directory that every driver shares.
pub const Slots = struct {
    dir: Io.Dir,
    /// The path of `dir`, which the slots open again when a slot file is not found.
    path: []const u8,
    /// The slots of the total. A driver locks slots `0..count` alone, so two drivers with other
    /// totals share the slots below the smaller total.
    count: u32,

    /// Opens the directory `path`, and makes it first where it is missing. `path` stays the
    /// caller's while the slots are open.
    pub fn open(io: Io, path: []const u8, total_mib: u32) OpenError!Slots {
        std.debug.assert(total_mib > 0);
        std.debug.assert(total_mib <= memory_total_mib_max);
        return .{ .dir = try open_directory(io, path), .path = path, .count = slots_of(total_mib) };
    }

    pub fn close(slots: *Slots, io: Io) void {
        slots.dir.close(io);
    }

    /// Locks `held.len` free slots into `held`, or none: true when it locked them all.
    pub fn take(slots: *Slots, io: Io, held: []Io.File) TakeError!bool {
        std.debug.assert(held.len > 0);
        std.debug.assert(held.len <= slots.count);
        var taken: usize = 0;
        for (0..slots.count) |slot| {
            if (taken == held.len) break;
            var name_buffer: [name_len_max]u8 = undefined;
            const name = std.fmt.bufPrint(&name_buffer, "slot-{d}", .{slot}) catch unreachable;
            const file = slots.lock(io, name) catch |failure| {
                Io.File.closeMany(io, held[0..taken]);
                return failure;
            };
            held[taken] = file orelse continue;
            taken += 1;
        }
        if (taken == held.len) return true;
        Io.File.closeMany(io, held[0..taken]);
        return false;
    }

    /// Opens and locks the slot file `name`, or gives null when another run holds it.
    fn lock(slots: *Slots, io: Io, name: []const u8) TakeError!?Io.File {
        const options: Io.Dir.CreateFileOptions = .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true };
        for (0..open_tries_max) |tries| {
            if (tries > 0) try slots.open_again(io);
            return slots.dir.createFile(io, name, options) catch |failure| switch (failure) {
                error.WouldBlock => return null,
                error.FileNotFound => continue,
                else => return failure,
            };
        }
        return error.FileNotFound;
    }

    /// Makes the directory again where it is missing, and opens it again.
    fn open_again(slots: *Slots, io: Io) OpenError!void {
        const dir = try open_directory(io, slots.path);
        slots.dir.close(io);
        slots.dir = dir;
    }
};

fn open_directory(io: Io, path: []const u8) OpenError!Io.Dir {
    try Io.Dir.cwd().createDirPath(io, path);
    return Io.Dir.cwd().openDir(io, path, .{});
}

/// The slots that `memory_mib` takes, rounded up.
pub fn slots_of(memory_mib: u32) u32 {
    std.debug.assert(memory_mib > 0);
    return std.math.divCeil(u32, memory_mib, slot_mib) catch unreachable;
}

// Tests.

const testing = std.testing;

test "slots_of rounds a memory limit up to whole slots" {
    try testing.expectEqual(1, slots_of(1));
    try testing.expectEqual(1, slots_of(slot_mib));
    try testing.expectEqual(2, slots_of(slot_mib + 1));
    try testing.expectEqual(4, slots_of(4096));
}

test "take locks all the slots it asks for or none, and two opens of one directory share them" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena_state.allocator());
    const path = try std.fs.path.join(arena_state.allocator(), &.{ root, "slots" });
    // Two opens of one directory stand for two drivers.
    var first: Slots = try .open(testing.io, path, 3 * slot_mib);
    defer first.close(testing.io);
    var second: Slots = try .open(testing.io, path, 3 * slot_mib);
    defer second.close(testing.io);
    try testing.expectEqual(3, first.count);

    var first_held: [2]Io.File = undefined;
    try testing.expect(try first.take(testing.io, &first_held));
    var second_held: [2]Io.File = undefined;
    // One slot is free, and a run of two slots takes none.
    try testing.expect(!try second.take(testing.io, &second_held));
    var one: [1]Io.File = undefined;
    try testing.expect(try second.take(testing.io, &one));
    var another: [1]Io.File = undefined;
    try testing.expect(!try second.take(testing.io, &another));
    Io.File.closeMany(testing.io, &first_held);
    try testing.expect(try second.take(testing.io, &second_held));
    Io.File.closeMany(testing.io, &second_held);
    Io.File.closeMany(testing.io, &one);
}

test "take makes the directory again when another program removed it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena_state.allocator());
    const path = try std.fs.path.join(arena_state.allocator(), &.{ root, "slots" });
    var slots: Slots = try .open(testing.io, path, slot_mib);
    defer slots.close(testing.io);
    // The open directory has no name now, so a file made in it is not found.
    try tmp.dir.deleteTree(testing.io, "slots");
    var one: [1]Io.File = undefined;
    try testing.expect(try slots.take(testing.io, &one));
    var other: Slots = try .open(testing.io, path, slot_mib);
    defer other.close(testing.io);
    var another: [1]Io.File = undefined;
    // The slot is in the directory that the path names, so a second driver sees the lock.
    try testing.expect(!try other.take(testing.io, &another));
    Io.File.closeMany(testing.io, &one);
}
