//! `sapo under <pid> <program> [argument]...`: how the driver starts each program on Linux, so that
//! the program ends with the driver (decision 75).
//!
//! The driver starts itself with these arguments. That process asks the kernel for a SIGTERM when its
//! parent ends, checks that the driver is still its parent, and becomes the program. The program keeps
//! the process id, so the limits of `cbmc_process.zig` hold for it. CBMC passes the signal on to the
//! solver that it started.
//!
//! The kernel sends the signal when the thread that started the process ends, not the process alone.
//! `cbmc_process.run` starts the program and waits for it, so that thread lives as long as the program.
//!
//! macOS has no such request. `running.zig` stops the programs there.

const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const linux = std.os.linux;

/// The driver's first argument for this start.
pub const command = "under";

/// Whether the system can tell a process that its parent ended.
const is_supported = builtin.os.tag == .linux;

/// The driver's own program. A unit test is another program, so the build gives it the driver.
const own_program = if (builtin.is_test) @import("test_programs").driver else "/proc/self/exe";

/// The exit status when the program does not start, as a shell's.
pub const exit_not_started = 127;

/// What comes before the name of the error on stderr when the program does not start.
const failure_prefix = "sapo under: ";

/// The least arguments after `under`: the process id and the program.
const arguments_min = 2;

/// The bytes of a process id in decimal digits, with room to spare.
const pid_digits_max = 20;

pub const Failure = std.process.ReplaceError;

/// `argv` as the driver starts it: through itself where the system supports it, else as it is.
pub fn argv_of(arena: Allocator, argv: []const []const u8) Allocator.Error![]const []const u8 {
    if (!is_supported) return argv;
    const pid = try std.fmt.allocPrint(arena, "{d}", .{linux.getpid()});
    return std.mem.concat(arena, []const u8, &.{ &.{ own_program, command, pid }, argv });
}

/// Becomes the program that `given` names, the arguments after `under`. Returns the exit status when it
/// cannot, after it wrote why to `errors`.
pub fn run(io: Io, errors: *Io.Writer, given: []const []const u8) Io.Writer.Error!u8 {
    if (!is_supported or given.len < arguments_min) return refuse(errors, error.OperationUnsupported);
    const driver = std.fmt.parseInt(linux.pid_t, given[0], 10) catch return refuse(errors, error.OperationUnsupported);
    _ = linux.prctl(@intFromEnum(linux.PR.SET_PDEATHSIG), @intFromEnum(linux.SIG.TERM), 0, 0, 0);
    // The driver can end before the request. Then the kernel sends nothing, and this process has another parent.
    if (linux.getppid() != driver) return exit_not_started;
    return refuse(errors, std.process.replace(io, .{ .argv = given[1..] }));
}

fn refuse(errors: *Io.Writer, failure: Failure) Io.Writer.Error!u8 {
    try errors.print("{s}{s}\n", .{ failure_prefix, @errorName(failure) });
    return exit_not_started;
}

/// The error of a program that did not start, from the `stderr` of its process, or null for a program
/// that did. `run` of `cbmc_process.zig` then gives the error that a start with no `under` gives.
pub fn failure_of(stderr: []const u8) ?Failure {
    if (!std.mem.startsWith(u8, stderr, failure_prefix)) return null;
    const name = std.mem.trimEnd(u8, stderr[failure_prefix.len..], "\n");
    inline for (@typeInfo(Failure).error_set.?) |one| {
        if (std.mem.eql(u8, name, one.name)) return @field(Failure, one.name);
    }
    return null;
}

// Tests. `under_test.zig` holds those that stop a driver.

const testing = std.testing;

test "argv_of puts the driver, the command and the process id before the arguments on Linux" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const argv = try argv_of(arena, &.{ "cbmc", "--version" });
    if (!is_supported) return testing.expectEqual(2, argv.len);
    var digits: [pid_digits_max]u8 = undefined;
    const pid = try std.fmt.bufPrint(&digits, "{d}", .{linux.getpid()});
    try testing.expectEqualDeep(&[_][]const u8{ own_program, "under", pid, "cbmc", "--version" }, argv);
}

test "run refuses arguments with no program, and a parent that is not the driver" {
    if (!is_supported) return error.SkipZigTest;
    var buffer: [128]u8 = undefined;
    var errors: Io.Writer = .fixed(&buffer);
    try testing.expectEqual(exit_not_started, try run(testing.io, &errors, &.{"12"}));
    try testing.expectEqualStrings("sapo under: OperationUnsupported\n", errors.buffered());
    errors.end = 0;
    // This process is not its own parent. A run that went on would become a program that does not exist.
    var digits: [pid_digits_max]u8 = undefined;
    const pid = try std.fmt.bufPrint(&digits, "{d}", .{linux.getpid()});
    try testing.expectEqual(exit_not_started, try run(testing.io, &errors, &.{ pid, "/no/such/program" }));
    try testing.expectEqualStrings("", errors.buffered());
}

test "failure_of gives the error that the process wrote, and none for a program's own text" {
    try testing.expectEqual(error.FileNotFound, failure_of("sapo under: FileNotFound\n").?);
    try testing.expectEqual(error.AccessDenied, failure_of("sapo under: AccessDenied\n").?);
    try testing.expectEqual(null, failure_of("sapo under: NoSuchError\n"));
    try testing.expectEqual(null, failure_of("cbmc: FileNotFound\n"));
    try testing.expectEqual(null, failure_of(""));
}

test {
    _ = @import("running.zig");
    _ = @import("parents.zig");
    _ = @import("under_test.zig");
}
