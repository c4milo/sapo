//! The memory of a CBMC run, which the driver reads to stop a run past its limit and to report its
//! peak (decision 19). macOS ignores RLIMIT_AS and RLIMIT_DATA, so the driver reads the memory of
//! each run and stops the run itself.
//!
//! - macOS: `proc_pid_rusage` gives the physical footprint of the process, now and at its peak.
//!   The footprint counts the pages that macOS compressed, which the resident size leaves out.
//! - Linux: `/proc/<pid>/status` gives the resident size, now as `VmRSS` and at its peak as
//!   `VmHWM`.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;

/// The bytes of a mebibyte, the unit of each memory limit and of the report.
pub const mib_bytes: u64 = 1024 * 1024;

/// The bytes of `/proc/<pid>/status` that the driver reads. The file is about 1.5 KiB on Linux 6,
/// and `VmHWM` and `VmRSS` come in its first half.
const status_len_max = 4096;

/// The bytes of a `/proc/<pid>/status` path: the prefix, the digits of a pid and the suffix.
const status_path_len_max = 32;

/// The memory of a process now and at its peak, in bytes.
pub const Usage = struct {
    current_bytes: u64,
    peak_bytes: u64,
};

/// Reads the memory of process `pid`. Null when the process is gone, or when the system does not
/// say.
pub fn read(io: Io, pid: std.process.Child.Id) ?Usage {
    return switch (builtin.os.tag) {
        .macos => read_macos(pid),
        .linux => read_linux(io, pid),
        else => @compileError("sapo reads the memory of a CBMC run on macOS and Linux alone"),
    };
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

fn read_macos(pid: std.process.Child.Id) ?Usage {
    var info: RusageInfoV4 = undefined;
    if (proc_pid_rusage(pid, rusage_info_v4, &info) != 0) return null;
    return .{ .current_bytes = info.phys_footprint, .peak_bytes = info.lifetime_max_phys_footprint };
}

fn read_linux(io: Io, pid: std.process.Child.Id) ?Usage {
    var path_buffer: [status_path_len_max]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/proc/{d}/status", .{pid}) catch unreachable;
    var buffer: [status_len_max]u8 = undefined;
    const text = Io.Dir.cwd().readFile(io, path, &buffer) catch return null;
    return parse_status(text);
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

fn current_pid() std.process.Child.Id {
    return switch (builtin.os.tag) {
        .linux => std.os.linux.getpid(),
        else => std.c.getpid(),
    };
}
