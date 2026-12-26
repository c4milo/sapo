//! The memory of a CBMC run, which the driver reads to stop a run past its limit and to report its
//! peak (decision 19). macOS ignores RLIMIT_AS and RLIMIT_DATA, so the driver reads the memory of
//! each run and stops the run itself.
//!
//! - macOS: `proc_pid_rusage` gives the physical footprint of the process, now and at its peak.
//!   The footprint counts the pages that macOS compressed, which the resident size leaves out.
//! - Linux: `/proc/<pid>/status` gives the resident size, now as `VmRSS` and at its peak as
//!   `VmHWM`.
//!
//! A run is CBMC and the processes that it starts: the C preprocessor, and Kissat, which CBMC runs
//! as a program of its own (decision 13). The memory of a run counts each of them.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const assert = std.debug.assert;

/// The bytes of a mebibyte, the unit of each memory limit and of the report.
pub const mib_bytes: u64 = 1024 * 1024;

/// The bytes of `/proc/<pid>/status` that the driver reads. The file is about 1.5 KiB on Linux 6,
/// and `VmHWM` and `VmRSS` come in its first half.
const status_len_max = 4096;

/// The bytes of a `/proc/<pid>/status` path: the prefix, the digits of a pid and the suffix.
const status_path_len_max = 32;

/// The most child processes of a run that the driver counts and stops. CBMC runs one program at a
/// time: the C preprocessor, or an external SAT solver.
pub const children_max = 16;

/// The bytes of `/proc/<pid>/task/<pid>/children` that the driver reads: room for the digits and
/// the space of `children_max` pids, with room to spare.
const children_text_len_max = 512;

/// The bytes of `/proc/<pid>/stat` that the driver reads to find the parent of a process. The
/// parent is the fourth field, after the name, which Linux holds to 15 bytes.
const stat_len_max = 256;

/// The most entries of `/proc` that the driver reads when it looks for the children of a process
/// without the `children` file: Linux's largest `pid_max`, 2^22, and room for the other entries.
const proc_entries_max = 1 << 23;

/// The most calls of `read` for one file of `/proc`. Linux gives the whole file in one call when
/// the buffer holds it, and each call that reads adds a byte or more.
const proc_read_calls_max = 64;

/// The process id type of the system, which `std.process.Child` holds.
pub const Id = std.process.Child.Id;

/// The memory of a process now and at its peak, in bytes.
pub const Usage = struct {
    current_bytes: u64,
    peak_bytes: u64,
};

/// Reads the memory of process `pid`. Null when the process is gone, or when the system does not
/// say.
pub fn read(io: Io, pid: Id) ?Usage {
    return switch (builtin.os.tag) {
        .macos => read_macos(pid),
        .linux => read_linux(io, pid),
        else => @compileError("Sapo reads the memory of a CBMC run on macOS and Linux alone"),
    };
}

/// Reads the memory of a run: process `pid` and each of its children. `current_bytes` is the sum
/// of their memory now. `peak_bytes` is the larger of that sum and the peak of `pid` alone, since
/// the peaks of two processes need not come at one time. Null when `pid` is gone.
pub fn read_run(io: Io, pid: Id) ?Usage {
    var usage = read(io, pid) orelse return null;
    var buffer: [children_max]Id = undefined;
    for (children(io, pid, &buffer)) |child| {
        const child_usage = read(io, child) orelse continue;
        usage.current_bytes += child_usage.current_bytes;
    }
    usage.peak_bytes = @max(usage.peak_bytes, usage.current_bytes);
    return usage;
}

/// The child processes of `pid`, at most `buffer.len` of them, in `buffer`.
pub fn children(io: Io, pid: Id, buffer: []Id) []Id {
    return switch (builtin.os.tag) {
        .macos => children_macos(pid, buffer),
        .linux => children_linux(io, pid, buffer),
        else => @compileError("Sapo reads the children of a CBMC run on macOS and Linux alone"),
    };
}

extern "c" fn proc_listchildpids(ppid: c_int, buffer: ?*anyopaque, buffer_size: c_int) c_int;

fn children_macos(pid: Id, buffer: []Id) []Id {
    var pids: [children_max]c_int = @splat(0);
    if (proc_listchildpids(pid, &pids, @sizeOf(@TypeOf(pids))) < 0) return buffer[0..0];
    // The driver reads each entry that is not 0, and does not rely on the count the call gives.
    var count: usize = 0;
    for (pids) |child| {
        if (child <= 0) continue;
        if (count == buffer.len) break;
        buffer[count] = child;
        count += 1;
    }
    return buffer[0..count];
}

/// Reads `/proc/<pid>/task/<pid>/children`, which lists the children of a thread. CBMC starts its
/// programs from its first thread, whose id is the pid. A kernel built without the file has
/// `children_scan` read the parent of each process.
fn children_linux(io: Io, pid: Id, buffer: []Id) []Id {
    var path_buffer: [status_path_len_max * 2]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/task/{d}/children", .{ pid, pid }) catch unreachable;
    return children_listed(io, path, pid, buffer);
}

/// The children of `pid` that the `children` file at `path` lists, or that `children_scan` finds
/// when there is no such file.
fn children_listed(io: Io, path: []const u8, pid: Id, buffer: []Id) []Id {
    var text_buffer: [children_text_len_max]u8 = undefined;
    const text = read_proc(io, path, &text_buffer) catch |failure| switch (failure) {
        error.FileNotFound => return children_scan(io, pid, buffer),
        error.ProcessGone, error.Unreadable => return buffer[0..0],
    };
    return parse_children(text, buffer);
}

/// The pids of the text of a `children` file, each followed by a space. A pid that the read cut
/// has no space after it, and the driver leaves it out.
pub fn parse_children(text: []const u8, buffer: []Id) []Id {
    var count: usize = 0;
    var start: usize = 0;
    for (text, 0..) |byte, index| {
        if (byte != ' ') continue;
        if (count == buffer.len) break;
        if (std.fmt.parseInt(Id, text[start..index], 10)) |child| {
            buffer[count] = child;
            count += 1;
        } else |_| {}
        start = index + 1;
    }
    return buffer[0..count];
}

/// The children of `pid`, from the parent that `/proc/<n>/stat` names for each process `n`.
pub fn children_scan(io: Io, pid: Id, buffer: []Id) []Id {
    var proc = Io.Dir.cwd().openDir(io, "/proc", .{ .iterate = true }) catch return buffer[0..0];
    defer proc.close(io);
    var iterator = proc.iterate();
    var count: usize = 0;
    for (0..proc_entries_max) |_| {
        const entry = (iterator.next(io) catch break) orelse break;
        if (count == buffer.len) break;
        const process = std.fmt.parseInt(Id, entry.name, 10) catch continue;
        if (parent_linux(io, process) != pid) continue;
        buffer[count] = process;
        count += 1;
    }
    return buffer[0..count];
}

/// The parent of process `pid`, or null when the process is gone, or when the system does not say.
pub fn parent_of(io: Io, pid: Id) ?Id {
    return switch (builtin.os.tag) {
        .macos => parent_macos(pid),
        .linux => parent_linux(io, pid),
        else => @compileError("Sapo reads the parent of a process on macOS and Linux alone"),
    };
}

/// The flavor of `proc_pidinfo` whose struct is `ShortInfo`, `PROC_PIDT_SHORTBSDINFO`.
const short_info = 13;

/// `struct proc_bsdshortinfo` of macOS's `<sys/proc_info.h>`.
const ShortInfo = extern struct {
    pid: u32,
    ppid: u32,
    pgid: u32,
    status: u32,
    comm: [16]u8,
    flags: u32,
    uid: u32,
    gid: u32,
    ruid: u32,
    rgid: u32,
    svuid: u32,
    svgid: u32,
    rfu: u32,
};

extern "c" fn proc_pidinfo(pid: c_int, flavor: c_int, arg: u64, buffer: ?*anyopaque, buffer_size: c_int) c_int;

fn parent_macos(pid: Id) ?Id {
    var info: ShortInfo = undefined;
    if (proc_pidinfo(pid, short_info, 0, &info, @sizeOf(ShortInfo)) != @sizeOf(ShortInfo)) return null;
    return @intCast(info.ppid);
}

/// The parent that `/proc/<pid>/stat` names.
fn parent_linux(io: Io, pid: Id) ?Id {
    var path_buffer: [status_path_len_max]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/stat", .{pid}) catch unreachable;
    var buffer: [stat_len_max]u8 = undefined;
    const text = read_proc(io, path, &buffer) catch return null;
    return parse_stat_parent(text);
}

/// The parent of the text of `/proc/<pid>/stat`: `<pid> (<name>) <state> <parent> ...`. The name
/// can hold spaces and parentheses, so the fields start after its last `)`.
pub fn parse_stat_parent(text: []const u8) ?Id {
    const name_end = std.mem.lastIndexOfScalar(u8, text, ')') orelse return null;
    var fields = std.mem.tokenizeScalar(u8, text[name_end + 1 ..], ' ');
    _ = fields.next() orelse return null;
    return std.fmt.parseInt(Id, fields.next() orelse return null, 10) catch null;
}

/// The flavor of `proc_pid_rusage` whose struct holds the peak footprint, `RUSAGE_INFO_V4`.
const rusage_info_v4 = 4;

/// `struct rusage_info_v4` of macOS's `<sys/resource.h>`.
const RusageInfoV4 = extern struct {
    uuid: [16]u8,
    user_time: u64,
    system_time: u64,
    pkg_idle_wkups: u64,
    interrupt_wkups: u64,
    pageins: u64,
    wired_size: u64,
    resident_size: u64,
    phys_footprint: u64,
    proc_start_abstime: u64,
    proc_exit_abstime: u64,
    child_user_time: u64,
    child_system_time: u64,
    child_pkg_idle_wkups: u64,
    child_interrupt_wkups: u64,
    child_pageins: u64,
    child_elapsed_abstime: u64,
    diskio_bytesread: u64,
    diskio_byteswritten: u64,
    cpu_time_qos_default: u64,
    cpu_time_qos_maintenance: u64,
    cpu_time_qos_background: u64,
    cpu_time_qos_utility: u64,
    cpu_time_qos_legacy: u64,
    cpu_time_qos_user_initiated: u64,
    cpu_time_qos_user_interactive: u64,
    billed_system_time: u64,
    serviced_system_time: u64,
    logical_writes: u64,
    lifetime_max_phys_footprint: u64,
    instructions: u64,
    cycles: u64,
    billed_energy: u64,
    serviced_energy: u64,
    interval_max_phys_footprint: u64,
    runnable_time: u64,
};

extern "c" fn proc_pid_rusage(pid: c_int, flavor: c_int, buffer: *RusageInfoV4) c_int;

fn read_macos(pid: Id) ?Usage {
    var info: RusageInfoV4 = undefined;
    if (proc_pid_rusage(pid, rusage_info_v4, &info) != 0) return null;
    return .{ .current_bytes = info.phys_footprint, .peak_bytes = info.lifetime_max_phys_footprint };
}

fn read_linux(io: Io, pid: Id) ?Usage {
    var path_buffer: [status_path_len_max]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/status", .{pid}) catch unreachable;
    var buffer: [status_len_max]u8 = undefined;
    const text = read_proc(io, path, &buffer) catch return null;
    return parse_status(text);
}

/// The ways that a read of a file of `/proc` fails.
const ProcError = error{
    /// The file is not there: the process is gone, or the kernel has no such file.
    FileNotFound,
    /// The process exited after the open, and its parent reaped it. Linux then fails the read of
    /// its `status` and its `stat` with ESRCH.
    ProcessGone,
    /// The open or the read failed in another way.
    Unreadable,
};

/// Reads the file of `/proc` at `path` into `buffer`, up to the end of the file or of `buffer`.
/// The read of `std.Io` maps no ESRCH, and in a Debug build it prints a stack trace for an errno
/// that it does not map. So the driver reads the file with `read` itself.
fn read_proc(io: Io, path: []const u8, buffer: []u8) ProcError![]u8 {
    const file = Io.Dir.cwd().openFile(io, path, .{}) catch |failure| switch (failure) {
        error.FileNotFound => return error.FileNotFound,
        else => return error.Unreadable,
    };
    defer file.close(io);
    return read_opened(file.handle, buffer);
}

/// Reads the file that `handle` names into `buffer`, up to the end of the file or of `buffer`.
fn read_opened(handle: std.posix.fd_t, buffer: []u8) ProcError![]u8 {
    assert(buffer.len > 0);
    var len: usize = 0;
    for (0..proc_read_calls_max) |_| {
        if (len == buffer.len) break;
        const result = std.posix.system.read(handle, buffer[len..].ptr, buffer.len - len);
        switch (std.posix.errno(result)) {
            .SUCCESS => {
                if (result == 0) break;
                len += @intCast(result);
            },
            .INTR => continue,
            .SRCH => return error.ProcessGone,
            else => return error.Unreadable,
        }
    }
    assert(len <= buffer.len);
    return buffer[0..len];
}

/// Reads `VmRSS` and `VmHWM` from the text of `/proc/<pid>/status`. Null when one of them is not
/// there: a process that exited keeps no memory, and its status names neither.
pub fn parse_status(text: []const u8) ?Usage {
    var current: ?u64 = null;
    var peak: ?u64 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (kibibytes_of(line, "VmRSS:")) |value| current = value;
        if (kibibytes_of(line, "VmHWM:")) |value| peak = value;
    }
    const kib = 1024;
    return .{ .current_bytes = (current orelse return null) * kib, .peak_bytes = (peak orelse return null) * kib };
}

/// The number of a status line `<name>  <n> kB`, or null when the line names something else.
fn kibibytes_of(line: []const u8, name: []const u8) ?u64 {
    if (!std.mem.startsWith(u8, line, name)) return null;
    const value = std.mem.trim(u8, line[name.len..], " \t");
    const digits = std.mem.sliceTo(value, ' ');
    return std.fmt.parseInt(u64, digits, 10) catch null;
}

/// The memory of the machine, in bytes.
pub fn machine_bytes() ?u64 {
    return std.process.totalSystemMemory() catch null;
}

// Tests.

const testing = std.testing;

test "parse_status reads VmRSS and VmHWM in KiB" {
    const text = "Name:\tcbmc\nVmPeak:\t 9000000 kB\nVmHWM:\t  412000 kB\nVmRSS:\t  398000 kB\nThreads:\t1\n";
    const usage = parse_status(text).?;
    try testing.expectEqual(@as(u64, 398000 * 1024), usage.current_bytes);
    try testing.expectEqual(@as(u64, 412000 * 1024), usage.peak_bytes);
}

test "parse_status gives null for a process that keeps no memory" {
    try testing.expectEqual(@as(?Usage, null), parse_status("Name:\tcbmc\nState:\tZ (zombie)\n"));
    try testing.expectEqual(@as(?Usage, null), parse_status("VmHWM:\t 12 kB\n"));
}

test "read gives the memory of this process, and the peak is at least the memory now" {
    const usage = read(testing.io, current_pid()).?;
    try testing.expect(usage.current_bytes > 0);
    try testing.expect(usage.peak_bytes >= usage.current_bytes);
}

fn current_pid() Id {
    return switch (builtin.os.tag) {
        .linux => std.os.linux.getpid(),
        else => std.c.getpid(),
    };
}

test "parse_children reads each pid that a space ends, and leaves out a pid the read cut" {
    var buffer: [children_max]Id = undefined;
    const found = parse_children("812 9013 77", &buffer);
    try testing.expectEqualSlices(Id, &.{ 812, 9013 }, found);
    try testing.expectEqual(0, parse_children("", &buffer).len);
    var small: [1]Id = undefined;
    try testing.expectEqualSlices(Id, &.{812}, parse_children("812 9013 ", &small));
}

test "parse_stat_parent reads the field after the state, past a name with spaces and parentheses" {
    try testing.expectEqual(@as(?Id, 41), parse_stat_parent("97 (cbmc) S 41 97 41 0 -1 4194304"));
    try testing.expectEqual(@as(?Id, 5), parse_stat_parent("98 (a) b (c) R 5 98 5"));
    try testing.expectEqual(@as(?Id, null), parse_stat_parent("98 (a"));
}

test "parent_of gives the parent of this process, and null for a process that is gone" {
    try testing.expectEqual(std.posix.getppid(), parent_of(testing.io, current_pid()).?);
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ "sleep", "10" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    const pid = child.id.?;
    const parent = parent_of(testing.io, pid);
    child.kill(testing.io);
    try testing.expectEqual(current_pid(), parent.?);
    try testing.expectEqual(null, parent_of(testing.io, pid));
}

test "children and children_scan list a child of this process" {
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ "sleep", "10" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    defer child.kill(testing.io);
    var buffer: [children_max]Id = undefined;
    try testing.expect(std.mem.indexOfScalar(Id, children(testing.io, current_pid(), &buffer), child.id.?) != null);
    if (builtin.os.tag != .linux) return;
    try testing.expect(std.mem.indexOfScalar(Id, children_scan(testing.io, current_pid(), &buffer), child.id.?) != null);
    // A kernel without the children file: the driver reads the parent of each process.
    const listed = children_listed(testing.io, "/proc/no-such-process/children", current_pid(), &buffer);
    try testing.expect(std.mem.indexOfScalar(Id, listed, child.id.?) != null);
}

test "read_opened tells a process that its parent reaped after the open of its status" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var child = try std.process.spawn(testing.io, .{ .argv = &.{ "sleep", "10" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore });
    var path_buffer: [status_path_len_max]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, "/proc/{d}/status", .{child.id.?});
    const file = Io.Dir.cwd().openFile(testing.io, path, .{}) catch |failure| {
        child.kill(testing.io);
        return failure;
    };
    defer file.close(testing.io);
    // The kill waits for the child, so its pid is gone before the read.
    child.kill(testing.io);
    var buffer: [status_len_max]u8 = undefined;
    try testing.expectError(error.ProcessGone, read_opened(file.handle, &buffer));
    try testing.expectError(error.FileNotFound, read_proc(testing.io, path, &buffer));
}

test "read_proc stops at the end of the buffer" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var buffer: [5]u8 = undefined;
    try testing.expectEqualStrings("Name:", try read_proc(testing.io, "/proc/self/status", &buffer));
}

test "read_opened reads a file that comes in two reads, up to the end of the buffer" {
    var child = try std.process.spawn(testing.io, .{
        .argv = &.{ "/bin/sh", "-c", "printf abc; sleep 0.2; printf defghi" },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .ignore,
    });
    defer child.kill(testing.io);
    var buffer: [6]u8 = undefined;
    try testing.expectEqualStrings("abcdef", try read_opened(child.stdout.?.handle, &buffer));
}
