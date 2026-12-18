//! Runs CBMC on a proof with loop invariants (decision 21), or one that checks a contract (decision
//! 22). CBMC puts a contract only on a goto program, so the run has these steps:
//!
//! 1. `cbmc --preprocess` writes the C after the preprocessor, with the macros that CBMC itself
//!    gives the C for the architecture of the proof build, as `--arch x86_64 --os linux`.
//! 2. `goto-cc --target=<architecture>-linux-gnu` compiles that C to a goto program. The target
//!    gives the goto program that architecture: `char` is signed on x86-64 and unsigned on
//!    aarch64. CBMC reads the architecture from a goto program, not from its own `--arch`.
//! 3. `goto-instrument --function-inline` inlines each call that a function `holds` makes, one
//!    function `holds` in each step. DFCC gives a function that the proof calls a parameter for its write
//!    set, and the call of `holds` in a contract cannot pass one. Without this step, a call
//!    from `holds` to such a function gets a nondeterministic write set.
//! 4. `goto-instrument --dfcc` puts the contracts on their loops, and checks each write of a loop
//!    against the places of its contract. `--enforce-contract` checks each write of the function
//!    of a contract against its places. Each static variable keeps its first value.
//! 5. CBMC proves the goto program.
//!
//! Each step runs under the proof's memory limit, and the steps share the proof's time limit
//! (decisions 11 and 19).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_process = @import("cbmc_process.zig");
const invariants = @import("invariants.zig");
const invariants_json = @import("invariants_json.zig");
const memory = @import("memory.zig");

/// The loop of CBMC's contract library that walks the places of a write set. The driver unwinds
/// it once more than the most places of one contract, with an unwinding assertion.
pub const write_set_loop = "__CPROVER_contracts_write_set_check_assigns_clause_inclusion.0";

/// A pattern that no C name matches: `--nondet-static-matching` then gives no static variable
/// any value.
pub const static_none = "^$";

/// The most lines of a step's output that the error of a failed step holds.
pub const error_lines_max = 8;

/// The check that the report gives a failed property of a loop invariant.
pub const invariant_check = "invariant";
/// The check that the report gives a write that a contract does not allow.
pub const modifies_check = "modifies";
/// The check that the report gives a proof that DFCC cannot check against its contract.
pub const contract_check = "contract";

/// The check and the message that the report gives each class of property that DFCC adds. CBMC's
/// own descriptions name C locals, which mean nothing in the Zig code.
const named_classes = [_]struct { class: []const u8, check: []const u8, message: []const u8 }{
    .{ .class = "loop_invariant_base", .check = invariant_check, .message = "the loop invariant does not hold when the loop starts" },
    .{ .class = "loop_invariant_step", .check = invariant_check, .message = "a pass of the loop breaks the loop invariant" },
    .{ .class = "loop_step_unwinding", .check = invariant_check, .message = "CBMC did not unwind the pass of the loop that checks the loop invariant" },
    .{ .class = "assigns", .check = modifies_check, .message = "the code writes memory that modifies does not name" },
    .{ .class = "loop_assigns", .check = modifies_check, .message = "the loop may write memory that its function may not write" },
    .{ .class = "single_top_level_call", .check = contract_check, .message = "the proof calls the function under its contract more than once; check one call in each proof" },
    .{ .class = "no_recursive_call", .check = contract_check, .message = "the function under the contract calls itself, and sapo cannot check a recursive call" },
};

/// The prefix of each function of CBMC's contract library.
const library_prefix = "__CPROVER_contracts_";

/// The program `name` of CBMC's suite, such as `goto-cc`: in the directory of `cbmc_program`
/// when that is a path, else a name on PATH.
pub fn suite_program(arena: Allocator, cbmc_program: []const u8, name: []const u8) Allocator.Error![]const u8 {
    const directory = std.fs.path.dirname(cbmc_program) orelse return name;
    return std.fs.path.join(arena, &.{ directory, name });
}

/// The most places of one loop contract, which sets the unwinding of CBMC's write-set loop. That
/// loop walks the write set of a loop. DFCC unwinds its loops over the places of a function
/// contract itself, so those places do not count.
pub fn targets_max(contracts: []const invariants.Contract) u32 {
    var most: u32 = 0;
    for (contracts) |contract| most = @max(most, contract.targets);
    return most;
}

/// Gives a property of DFCC the check and the message of sapo's report.
pub fn rename(property: *cbmc.Property) void {
    for (named_classes) |named| {
        if (!std.mem.eql(u8, property.check, named.class)) continue;
        property.check = named.check;
        property.message = named.message;
        return;
    }
    if (std.mem.eql(u8, property.check, "unwind") and std.mem.startsWith(u8, property.id, library_prefix)) {
        property.check = modifies_check;
        property.message = "CBMC's write set holds more places than sapo unwound its loop for; report this to sapo";
    }
}

/// Runs the steps, and reads CBMC's report.
pub fn run(arena: Allocator, io: Io, options: cbmc.Options) cbmc.RunError!cbmc.Outcome {
    var steps: Steps = .{ .arena = arena, .io = io, .options = options, .started = Io.Timestamp.now(io, .awake) };
    const base = try std.fmt.allocPrint(arena, "{s}.{s}", .{ options.c_path, options.entry });
    const preprocessed_path = try std.mem.concat(arena, u8, &.{ base, ".i" });
    const goto_path = try std.mem.concat(arena, u8, &.{ base, ".goto" });
    const contracts_path = try std.mem.concat(arena, u8, &.{ base, ".contracts.json" });
    const inlined_path = try std.mem.concat(arena, u8, &.{ base, ".inlined.goto" });
    const instrumented_path = try std.mem.concat(arena, u8, &.{ base, ".contracts.goto" });

    const preprocessed = try steps.run(try preprocess_argv(arena, options), true) orelse return steps.failed();
    // The C contract of a function names the global of its places, so it comes after the C.
    const declaration = if (options.function_contract) |contract| contract.declaration else "";
    const c_text = try std.mem.concat(arena, u8, &.{ without_banner(preprocessed.stdout), "\n", declaration });
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = preprocessed_path, .data = c_text });
    _ = try steps.run(&compile_argv(options, preprocessed_path, goto_path), true) orelse
        return steps.failed();
    const contracted_path = try steps.inline_holds(goto_path, inlined_path) orelse return steps.failed();
    if (options.contracts.len > 0) {
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = contracts_path, .data = try invariants_json.json(arena, options.contracts) });
    }
    _ = try steps.run(try instrument_argv(arena, options, contracts_path, contracted_path, instrumented_path), true) orelse
        return steps.failed();

    var goto_options = options;
    goto_options.goto_path = instrumented_path;
    const result = try steps.run(try cbmc.argv(arena, goto_options), false) orelse return steps.failed();
    var outcome = try cbmc.outcome_of(arena, result, options);
    outcome.peak_bytes = steps.peak_bytes;
    return outcome;
}

/// The command that puts the contracts on their loops, and checks the function of the contract
/// that the proof checks. `--dfcc` gives each static variable any value when the proof starts, as
/// `--nondet-static` does. `--nondet-static-matching` with `static_none` keeps each one at its
/// first value, as in a proof without contracts.
fn instrument_argv(
    arena: Allocator,
    options: cbmc.Options,
    contracts_path: []const u8,
    in_path: []const u8,
    out_path: []const u8,
) Allocator.Error![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    try arguments.appendSlice(arena, &.{ options.goto_instrument, "--dfcc", options.entry, "--nondet-static-matching", static_none });
    if (options.contracts.len > 0) {
        try arguments.appendSlice(arena, &.{
            "--apply-loop-contracts", "--disable-loop-contracts-side-effect-check", "--loop-contracts-file", contracts_path,
        });
    }
    if (options.function_contract) |contract| {
        const pair = try std.mem.concat(arena, u8, &.{ contract.function, "/", contract.contract });
        try arguments.appendSlice(arena, &.{ "--enforce-contract", pair });
    }
    try arguments.appendSlice(arena, &.{ in_path, out_path });
    return arguments.items;
}

/// The command that compiles the preprocessed C at `in_path` to a goto program at `out_path`.
fn compile_argv(options: cbmc.Options, in_path: []const u8, out_path: []const u8) [7][]const u8 {
    return .{ options.goto_cc, options.architecture.goto_cc_target(), "--function", options.entry, in_path, "-o", out_path };
}

/// The command that writes the C after the preprocessor, with the macros of each stub.
fn preprocess_argv(arena: Allocator, options: cbmc.Options) Allocator.Error![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    try arguments.appendSlice(arena, &.{
        options.program,                  options.c_path, "-I",                  options.zig_lib, "--arch",
        options.architecture.cbmc_name(), "--os",         cbmc.operating_system, "--preprocess",
    });
    for (options.defines) |define| try arguments.appendSlice(arena, &.{ "-D", define });
    return arguments.items;
}

/// The preprocessed C without the line that names CBMC's version: the C starts at the first line
/// that starts with `#`.
fn without_banner(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "#")) return text;
    const at = std.mem.indexOf(u8, text, "\n#") orelse return text;
    return text[at + 1 ..];
}

const Steps = struct {
    arena: Allocator,
    io: Io,
    options: cbmc.Options,
    started: Io.Timestamp,
    peak_bytes: u64 = 0,
    /// Why the last step did not give a result.
    failure: []const u8 = "",

    /// Runs one step in the time that is left. Returns null, and sets `failure`, when the step
    /// passed a limit, or when `must_succeed` and it exited with a status other than 0.
    fn run(steps: *Steps, argv: []const []const u8, must_succeed: bool) cbmc.RunError!?cbmc_process.Result {
        const timeout_seconds = steps.seconds_left() orelse {
            steps.failure = cbmc.timeout_message;
            return null;
        };
        const result = try cbmc_process.run(steps.arena, steps.io, argv, .{
            .timeout_seconds = timeout_seconds,
            .memory_bytes = @as(u64, steps.options.memory_mib) * memory.mib_bytes,
            .output_len_max = cbmc.output_len_max,
        });
        steps.peak_bytes = @max(steps.peak_bytes, result.peak_bytes);
        switch (result.ending) {
            .exited => {},
            .timed_out => steps.failure = cbmc.timeout_message,
            .memory_passed => steps.failure = try std.fmt.allocPrint(steps.arena, cbmc.memory_message, .{steps.options.memory_mib}),
        }
        if (result.ending != .exited) return null;
        if (must_succeed and !result.succeeded) {
            steps.failure = try std.fmt.allocPrint(steps.arena, "{s} failed:\n{s}{s}", .{
                argv[0],
                last_lines(result.stdout, error_lines_max),
                last_lines(result.stderr, error_lines_max),
            });
            return null;
        }
        return result;
    }

    /// Inlines the calls of each function `holds` of the contracts, one function in each step. The
    /// steps write `goto_path` and `inlined_path` in turn. Returns the path of the last one, or
    /// null when a step fails.
    fn inline_holds(steps: *Steps, goto_path: []const u8, inlined_path: []const u8) cbmc.RunError!?[]const u8 {
        const contracts = steps.options.contracts;
        var from = goto_path;
        var to = inlined_path;
        for (contracts, 0..) |contract, index| {
            if (!first_holds(contracts, index)) continue;
            _ = try steps.run(&.{ steps.options.goto_instrument, "--function-inline", contract.holds, from, to }, true) orelse
                return null;
            std.mem.swap([]const u8, &from, &to);
        }
        return from;
    }

    /// The seconds that the proof's time limit leaves, 0 for no limit, or null when none is left.
    fn seconds_left(steps: *const Steps) ?u32 {
        const limit = steps.options.timeout_seconds;
        if (limit == 0) return 0;
        const elapsed: u64 = @intCast(@divFloor(steps.started.untilNow(steps.io, .awake).nanoseconds, std.time.ns_per_s));
        if (elapsed >= limit) return null;
        return limit - @as(u32, @intCast(elapsed));
    }

    fn failed(steps: *const Steps) Allocator.Error!cbmc.Outcome {
        return .{
            .properties = &.{},
            .errors = try steps.arena.dupe([]const u8, &.{steps.failure}),
            .complete = false,
            .peak_bytes = steps.peak_bytes,
        };
    }
};

/// Whether contract `index` is the first of `contracts` with its function `holds`.
fn first_holds(contracts: []const invariants.Contract, index: usize) bool {
    for (contracts[0..index]) |earlier| {
        if (std.mem.eql(u8, earlier.holds, contracts[index].holds)) return false;
    }
    return true;
}

/// The last `count` lines of `text`.
fn last_lines(text: []const u8, count: usize) []const u8 {
    var start = std.mem.trimEnd(u8, text, "\n").len;
    var found: usize = 0;
    while (start > 0 and found < count) {
        start -= 1;
        if (text[start] == '\n') found += 1;
    }
    return if (found == count) text[start + 1 ..] else text;
}

// Tests.

const testing = std.testing;

test "without_banner drops the lines before the C" {
    try testing.expectEqualStrings("# 1 \"p.c\"\nint x;\n", without_banner("CBMC version 6.11.0 64-bit\n# 1 \"p.c\"\nint x;\n"));
    try testing.expectEqualStrings("# 1 \"p.c\"\n", without_banner("# 1 \"p.c\"\n"));
}

test "rename gives each property of DFCC a check and a message of sapo" {
    var property: cbmc.Property = .{ .id = "f.loop_invariant_step.1", .check = "loop_invariant_step", .column = 0, .message = "Check invariant after step for loop f.0", .path = "", .line = 6, .function = "f", .status = .failure, .trace = &.{} };
    rename(&property);
    try testing.expectEqualStrings(invariant_check, property.check);
    try testing.expectEqualStrings("a pass of the loop breaks the loop invariant", property.message);
    property.check = "assigns";
    rename(&property);
    try testing.expectEqualStrings(modifies_check, property.check);
    property.check = "unwind";
    property.message = "unwinding assertion loop 0";
    rename(&property);
    try testing.expectEqualStrings("unwind", property.check);
    property.id = "__CPROVER_contracts_write_set_check_assigns_clause_inclusion.unwind.0";
    rename(&property);
    try testing.expectEqualStrings(modifies_check, property.check);
}

test "a step that fails gives the end of its output as the error" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    var steps: Steps = .{
        .arena = arena_state.allocator(),
        .io = testing.io,
        .options = .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .timeout_seconds = 10, .memory_mib = 64, .features = undefined },
        .started = Io.Timestamp.now(testing.io, .awake),
    };
    try testing.expectEqual(null, try steps.run(&.{ "/bin/sh", "-c", "echo first; echo second; echo third >&2; exit 6" }, true));
    try testing.expectEqualStrings("/bin/sh failed:\nfirst\nsecond\nthird\n", steps.failure);
    try testing.expect((try steps.run(&.{ "/bin/sh", "-c", "exit 10" }, false)) != null);
}

test "suite_program finds goto-cc beside the cbmc that the arguments name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("/opt/cbmc/bin/goto-cc", try suite_program(arena, "/opt/cbmc/bin/cbmc", "goto-cc"));
    try testing.expectEqualStrings("goto-cc", try suite_program(arena, "cbmc", "goto-cc"));
}

test "instrument_argv keeps each static variable at its first value" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const contract: invariants.Contract = .{ .function = "f", .holds = "h", .goto_id = 0, .invariant = "", .assigns = "", .symbol_map = "", .targets = 1 };
    const arguments = try instrument_argv(arena, .{
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .goto_instrument = "goto-instrument",
        .contracts = &.{contract},
        .features = .{},
    }, "p.json", "p.goto", "p.contracts.goto");
    try testing.expectEqualStrings("goto-instrument --dfcc sapo_proof_a --nondet-static-matching ^$ --apply-loop-contracts " ++
        "--disable-loop-contracts-side-effect-check --loop-contracts-file p.json p.goto p.contracts.goto", try std.mem.join(arena, " ", arguments));
}

test "instrument_argv checks the function of a contract against its C contract" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const arguments = try instrument_argv(arena, .{
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .goto_instrument = "goto-instrument",
        .function_contract = .{ .function = "p_fill__4", .contract = "sapo_contract_proof_a", .declaration = "", .places_len = 1 },
        .features = .{},
    }, "p.json", "p.goto", "p.contracts.goto");
    try testing.expectEqualStrings("goto-instrument --dfcc sapo_proof_a --nondet-static-matching ^$ " ++
        "--enforce-contract p_fill__4/sapo_contract_proof_a p.goto p.contracts.goto", try std.mem.join(arena, " ", arguments));
}

test "first_holds marks each function holds once" {
    const contract: invariants.Contract = .{ .function = "f", .holds = "h", .goto_id = 0, .invariant = "", .assigns = "", .symbol_map = "", .targets = 0 };
    var other = contract;
    other.holds = "k";
    const contracts = [_]invariants.Contract{ contract, other, contract };
    try testing.expect(first_holds(&contracts, 0));
    try testing.expect(first_holds(&contracts, 1));
    try testing.expect(!first_holds(&contracts, 2));
}

test "last_lines keeps the end of a long output" {
    try testing.expectEqualStrings("c\nd\n", last_lines("a\nb\nc\nd\n", 2));
    try testing.expectEqualStrings("a\nb\n", last_lines("a\nb\n", 8));
}

test "preprocess_argv asks CBMC for the C after the preprocessor, with each stub" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arguments = try preprocess_argv(arena_state.allocator(), .{
        .c_path = "w/p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .defines = &.{"SAPO_STUB_f__1=g__2"},
        .architecture = .aarch64,
        .features = undefined,
    });
    try testing.expectEqualStrings("--arch", arguments[4]);
    try testing.expectEqualStrings("arm64", arguments[5]);
    try testing.expectEqualStrings("--preprocess", arguments[8]);
    try testing.expectEqualStrings("SAPO_STUB_f__1=g__2", arguments[arguments.len - 1]);
}

test "compile_argv gives goto-cc the architecture of the C, not the host's" {
    const options: cbmc.Options = .{ .c_path = "w/p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .goto_cc = "/b/goto-cc", .features = undefined };
    const x86_64 = compile_argv(options, "w/p.i", "w/p.goto");
    try testing.expectEqualStrings("--target=x86_64-linux-gnu", x86_64[1]);
    var aarch64_options = options;
    aarch64_options.architecture = .aarch64;
    const aarch64 = compile_argv(aarch64_options, "w/p.i", "w/p.goto");
    try testing.expectEqualStrings("--target=aarch64-linux-gnu", aarch64[1]);
    try testing.expectEqualStrings("/b/goto-cc", aarch64[0]);
}
