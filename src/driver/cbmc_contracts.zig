//! Runs CBMC on a proof with loop invariants (decision 21), or one that checks a contract (decision
//! 22). CBMC puts a contract only on a goto program, so the run has these steps:
//!
//! 1. `gcc -E` writes the C after the preprocessor, with the macros that CBMC gives the C for the
//!    architecture of the proof build, as `preprocess` gives them.
//! 2. `goto-cc --target=<architecture>-linux-gnu` compiles that C to a goto program. The target
//!    gives the goto program that architecture: `char` is signed on x86-64 and unsigned on
//!    aarch64. CBMC reads the architecture from a goto program, not from its own `--arch`.
//! 3. `goto-instrument --function-inline` inlines each call that a function `holds` or a
//!    `.decreases` makes, one function in each step. DFCC gives a function that the proof calls a
//!    parameter for its write set, and the call of `holds` in a contract cannot pass one. Without
//!    this step, a call from `holds` to such a function gets a nondeterministic write set.
//! 4. `goto-instrument --dfcc` puts the contracts on their loops, and checks each write of a loop
//!    against the places of its contract. `--enforce-contract` checks each write of the function
//!    of a contract against its places. Each static variable keeps its first value.
//! 5. CBMC proves the goto program.
//!
//! `cbmc_steps` runs each step under the proof's memory limit, and the steps share the proof's
//! time limit (decisions 11 and 19).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const cbmc = @import("cbmc.zig");
const cbmc_steps = @import("cbmc_steps.zig");
const checks = @import("checks.zig");
const invariants = @import("invariants.zig");
const invariants_json = @import("invariants_json.zig");
const preprocess = @import("preprocess.zig");
const rewrite_remainder = @import("rewrite_remainder.zig");

/// The loop of CBMC's contract library that walks the places of a write set. The driver unwinds
/// it once more than the most places of one contract, with an unwinding assertion.
pub const write_set_loop = "__CPROVER_contracts_write_set_check_assigns_clause_inclusion.0";

/// A pattern that no C name matches: `--nondet-static-matching` then gives no static variable
/// any value.
pub const static_none = "^$";

/// The check that the report gives a failed property of a loop invariant.
pub const loop_invariant_check = checks.loop_invariant_check;
/// The check that the report gives a `.decreases` that does not fall on a pass (decision 47).
pub const loop_decreases_check = checks.loop_decreases_check;
/// The check that the report gives a write that a contract does not allow.
pub const modifies_check = "modifies";
/// The check that the report gives a proof that DFCC cannot check against its contract.
pub const contract_check = "contract";

/// The check and the message that the report gives each class of property that DFCC adds. CBMC's
/// own descriptions name C locals, which mean nothing in the Zig code.
const named_classes = [_]struct { class: []const u8, check: []const u8, message: []const u8 }{
    .{ .class = "loop_invariant_base", .check = loop_invariant_check, .message = "the loop invariant does not hold when the loop starts" },
    .{ .class = "loop_invariant_step", .check = loop_invariant_check, .message = "a pass of the loop breaks the loop invariant" },
    .{ .class = "loop_step_unwinding", .check = loop_invariant_check, .message = "CBMC did not unwind the pass of the loop that checks the loop invariant" },
    .{ .class = "loop_decreases", .check = loop_decreases_check, .message = "a pass of the loop does not lower its decreases value" },
    .{ .class = "assigns", .check = modifies_check, .message = "the code writes memory that modifies does not name" },
    .{ .class = "loop_assigns", .check = modifies_check, .message = "the loop may write memory that its function may not write" },
    .{ .class = "single_top_level_call", .check = contract_check, .message = "the proof calls the function under its contract more than once; check one call in each proof" },
    .{ .class = "no_recursive_call", .check = contract_check, .message = "the function under the contract calls itself in a way that the stand-in of inner calls does not take, such as through a pointer" },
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

/// The bounds that `--unwindset` gives a run, or null: the loop of the write set on a goto program,
/// and each loop of the remainder's bodies when the proof sets `.unwind` (decision 45).
pub fn unwindset(arena: Allocator, options: cbmc.Options) Allocator.Error!?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    if (options.goto_path != null) {
        try parts.append(arena, try std.fmt.allocPrint(arena, "{s}:{d}", .{ write_set_loop, targets_max(options.contracts) + 1 }));
    }
    if (options.unwind != null) try parts.append(arena, rewrite_remainder.unwindset);
    // A fill runs each pass, whatever `.unwind` says (decision 53).
    if (options.unwind != null) try parts.appendSlice(arena, options.fill_loops);
    if (parts.items.len == 0) return null;
    return try std.mem.join(arena, ",", parts.items);
}

/// Gives a property of DFCC the check and the message of Sapo's report.
pub fn rename(property: *cbmc.Property) void {
    for (named_classes) |named| {
        if (!std.mem.eql(u8, property.check, named.class)) continue;
        property.check = named.check;
        property.message = named.message;
        return;
    }
    if (std.mem.eql(u8, property.check, "unwind") and std.mem.startsWith(u8, property.id, library_prefix)) {
        property.check = modifies_check;
        property.message = "CBMC's write set holds more places than Sapo unwound its loop for; report this to Sapo";
    }
}

/// Runs the steps, and reads CBMC's report.
pub fn run(arena: Allocator, io: Io, options: cbmc.Options) cbmc.RunError!cbmc.Outcome {
    var steps: cbmc_steps.Steps = .start(arena, io, options);
    const base = try std.fmt.allocPrint(arena, "{s}.{s}", .{ options.c_path, options.entry });
    const goto_path = try std.mem.concat(arena, u8, &.{ base, ".goto" });
    const contracts_path = try std.mem.concat(arena, u8, &.{ base, ".contracts.json" });
    const inlined_path = try std.mem.concat(arena, u8, &.{ base, ".inlined.goto" });
    const instrumented_path = try std.mem.concat(arena, u8, &.{ base, ".contracts.goto" });

    // The C contract of a function names the global of its places, so it comes after the C.
    const declaration = if (options.function_contract) |contract| contract.declaration else "";
    const preprocessed_path = try preprocess.write(&steps, declaration) orelse return steps.failed();
    _ = try steps.run(&compile_argv(options, preprocessed_path, goto_path), true) orelse
        return steps.failed();
    const contracted_path = try inline_clauses(&steps, goto_path, inlined_path) orelse return steps.failed();
    if (options.contracts.len > 0) {
        try Io.Dir.cwd().writeFile(io, .{ .sub_path = contracts_path, .data = try invariants_json.json(arena, options.contracts) });
    }
    _ = try steps.run(try instrument_argv(arena, options, contracts_path, contracted_path, instrumented_path), true) orelse
        return steps.failed();

    var goto_options = options;
    goto_options.goto_path = instrumented_path;
    const result = try steps.run_last(try cbmc.argv(arena, goto_options), instrumented_path) orelse return steps.failed();
    var outcome = try cbmc.outcome_of(arena, result, options);
    try steps.keep(result, cbmc.is_kept(outcome));
    outcome.peak_bytes = steps.peak_bytes;
    outcome.program_path = instrumented_path;
    outcome.cached_seconds = steps.cached_seconds;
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

/// Inlines the calls of each function of the contracts' clauses, one function in each step. The
/// steps write `goto_path` and `inlined_path` in turn. Returns the path of the last one, or null
/// when a step fails.
fn inline_clauses(steps: *cbmc_steps.Steps, goto_path: []const u8, inlined_path: []const u8) cbmc.RunError!?[]const u8 {
    var from = goto_path;
    var to = inlined_path;
    for (try clause_functions(steps.arena, steps.options.contracts)) |function| {
        _ = try steps.run(&inline_argv(steps.options, function, from, to), true) orelse return null;
        std.mem.swap([]const u8, &from, &to);
    }
    return from;
}

/// The command that inlines each call that `function` makes. `--add-library` gives the program the
/// bodies of CBMC's library first, so a `memcpy` of `function` is inlined too. DFCC adds a
/// parameter to `memcpy`, the write set of its caller, and does not change a clause. A call that
/// stayed in a clause would pass no write set: CBMC then ran on without end, or failed a write of
/// `memcpy` at `[modifies]`.
fn inline_argv(options: cbmc.Options, function: []const u8, in_path: []const u8, out_path: []const u8) [6][]const u8 {
    return .{ options.goto_instrument, "--add-library", "--function-inline", function, in_path, out_path };
}

/// The C functions that the clauses of `contracts` call, each once: each `holds`, and each
/// `.decreases` (decision 47).
fn clause_functions(arena: Allocator, contracts: []const invariants.Contract) Allocator.Error![]const []const u8 {
    var functions: std.ArrayList([]const u8) = .empty;
    for (contracts) |contract| {
        try append_new(arena, &functions, contract.holds);
        if (contract.decreases) |decreases| try append_new(arena, &functions, decreases.function);
    }
    return functions.items;
}

fn append_new(arena: Allocator, functions: *std.ArrayList([]const u8), function: []const u8) Allocator.Error!void {
    for (functions.items) |known| {
        if (std.mem.eql(u8, known, function)) return;
    }
    try functions.append(arena, function);
}

// Tests.

const testing = std.testing;

test "rename gives each property of DFCC a check and a message of Sapo" {
    var property: cbmc.Property = .{ .id = "f.loop_invariant_step.1", .check = "loop_invariant_step", .column = 0, .message = "Check invariant after step for loop f.0", .path = "", .line = 6, .function = "f", .status = .failure, .trace = &.{} };
    rename(&property);
    try testing.expectEqualStrings("loop_invariant", property.check);
    try testing.expectEqualStrings("a pass of the loop breaks the loop invariant", property.message);
    property.check = "loop_decreases";
    rename(&property);
    try testing.expectEqualStrings(loop_decreases_check, property.check);
    try testing.expectEqualStrings("a pass of the loop does not lower its decreases value", property.message);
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

test "clause_functions names each holds and each decreases once, in their order" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const contracts = [_]invariants.Contract{
        .{ .function = "f", .holds = "h", .goto_id = 0, .invariant = "", .assigns = "", .symbol_map = "", .targets = 0, .decreases = .{ .function = "d", .expression = "" } },
        .{ .function = "f", .holds = "k", .goto_id = 1, .invariant = "", .assigns = "", .symbol_map = "", .targets = 0 },
        .{ .function = "g", .holds = "h", .goto_id = 0, .invariant = "", .assigns = "", .symbol_map = "", .targets = 0, .decreases = .{ .function = "d", .expression = "" } },
    };
    const functions = try clause_functions(arena_state.allocator(), &contracts);
    try testing.expectEqual(3, functions.len);
    try testing.expectEqualStrings("h", functions[0]);
    try testing.expectEqualStrings("d", functions[1]);
    try testing.expectEqualStrings("k", functions[2]);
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

test "unwindset joins the write set of a goto program and the remainder's loops of an .unwind" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const contract: invariants.Contract = .{ .function = "f", .holds = "h", .goto_id = 0, .invariant = "", .assigns = "", .symbol_map = "", .targets = 2 };
    const options: cbmc.Options = .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .features = undefined };
    try testing.expectEqual(null, try unwindset(arena, options));
    var both = options;
    both.goto_path = "p.goto";
    both.contracts = &.{contract};
    try testing.expectEqualStrings(write_set_loop ++ ":3", (try unwindset(arena, both)).?);
    both.unwind = 4;
    try testing.expectEqualStrings(write_set_loop ++ ":3," ++ rewrite_remainder.unwindset, (try unwindset(arena, both)).?);
    var unwound = options;
    unwound.unwind = 4;
    try testing.expectEqualStrings(rewrite_remainder.unwindset, (try unwindset(arena, unwound)).?);
}

test "unwindset gives the loops of the fills their bound with an .unwind alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // With no .unwind, the driver passes no --unwinding-assertions, and a bound would cut a fill
    // with no failure.
    const options: cbmc.Options = .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .fill_loops = &.{"f.0:4097"}, .features = undefined };
    try testing.expectEqual(null, try unwindset(arena, options));
    var unwound = options;
    unwound.unwind = 4;
    try testing.expectEqualStrings(rewrite_remainder.unwindset ++ ",f.0:4097", (try unwindset(arena, unwound)).?);
}

test "inline_argv gives a clause the bodies of CBMC's library before it inlines its calls" {
    const options: cbmc.Options = .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .features = undefined };
    const text = try std.mem.join(testing.allocator, " ", &inline_argv(options, "p_holds__3", "p.goto", "p.inlined.goto"));
    defer testing.allocator.free(text);
    try testing.expectEqualStrings("goto-instrument --add-library --function-inline p_holds__3 p.goto p.inlined.goto", text);
}
