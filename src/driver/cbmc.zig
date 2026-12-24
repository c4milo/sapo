//! Runs CBMC on one proof and reads its JSON report (decision 6).

const std = @import("std");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const json = @import("cbmc_json.zig");
const cbmc_process = @import("cbmc_process.zig");
const cbmc_contracts = @import("cbmc_contracts.zig");
const cbmc_steps = @import("cbmc_steps.zig");
const cbmc_trace = @import("cbmc_trace.zig");
const bit_cast_check = @import("bit_casts.zig").check_name;
const checks = @import("checks.zig");
const invariants = @import("invariants.zig");
const lanes = @import("lanes.zig");
const contract_check = @import("contract_check.zig");
const rewrite_remainder = @import("rewrite_remainder.zig");
const preprocess = @import("preprocess.zig");
const cache = @import("cache.zig");
const limits = @import("cbmc_limits.zig");
const CpuFeatures = @import("stdx").platform.CpuFeatures;

/// The most bytes of CBMC's output the driver reads. A trace of a large proof is long.
pub const output_len_max = 1024 * 1024 * 1024;
/// The operating system CBMC models.
pub const operating_system = "linux";

/// The architectures that a proof build targets, by their Zig names (decision 7).
pub const Architecture = @import("cbmc_architecture.zig").Architecture;

pub const Options = struct {
    /// The CBMC program, a name on PATH or a path.
    program: []const u8 = "cbmc",
    /// The preprocessor: the driver's `gcc`, which `preprocess.write_program` writes.
    preprocessor: []const u8 = preprocess.program_name,
    /// The environment of each step, with the directory of the driver's `gcc` first on PATH
    /// (decision 25). Null gives each step the driver's own environment.
    environ_map: ?*const std.process.Environ.Map = null,
    c_path: []const u8,
    /// The directory that holds `zig.h`, which the C includes.
    zig_lib: []const u8,
    /// The architecture the C was built for, which CBMC models.
    architecture: Architecture = .x86_64,
    /// The C function CBMC starts at: `sapo_<proof>`.
    entry: []const u8,
    unwind: ?u32 = null,
    /// The bits of a pointer that CBMC gives to the object number.
    object_bits: u32 = object_bits_default,
    /// Whether the driver runs the proof again at the next object bits when CBMC runs out of
    /// objects (decision 57).
    object_bits_retry: bool = false,
    /// The seconds CBMC may run on the proof before the driver stops it; 0 for no limit.
    timeout_seconds: u32 = timeout_seconds_default,
    /// The MiB of memory CBMC may hold on the proof before the driver stops it (decision 19).
    memory_mib: u32 = memory_mib_default,
    /// The SAT solver CBMC runs.
    solver: Solver = solver_default,
    /// The Kissat program, a name on PATH or a path. CBMC runs it for a proof whose solver is
    /// Kissat (decision 13).
    kissat: []const u8 = "kissat",
    /// The Z3 program, a name on PATH or a path. CBMC runs it for a proof whose solver is Z3
    /// (decision 60).
    z3: []const u8 = "z3",
    /// The macros that the preprocessor defines, as `-D` takes them: one for each stub.
    defines: []const []const u8 = &.{},
    /// The CPU features that the driver read when it started, for stdx's json decoder.
    features: CpuFeatures,
    /// The loop contracts of the proof's invariants (decision 21). A proof with one runs the
    /// steps of `cbmc_contracts`.
    contracts: []const invariants.Contract = &.{},
    /// The C contract of the function whose contract the proof checks (decision 22). A proof with
    /// one runs the steps of `cbmc_contracts` too.
    function_contract: ?contract_check.FunctionContract = null,
    /// The programs of CBMC's suite that a proof with contracts runs.
    goto_cc: []const u8 = "goto-cc",
    goto_instrument: []const u8 = "goto-instrument",
    /// The goto program that CBMC reads in place of the C. `cbmc_contracts` sets it.
    goto_path: ?[]const u8 = null,
    /// Whether a second run of CBMC gives the lines that the proof reaches (decision 30).
    coverage: bool = false,
    /// The cache of results, or null to keep none (decision 36).
    cache: ?*const cache.Cache = null,
    /// The CBMC names of the loops of Sapo's fills, each with its bound (decision 53).
    fill_loops: []const []const u8 = &.{},
    /// Whether CBMC checks each path apart, with `--paths lifo` (decision 55).
    paths: bool = false,
    /// Whether the C of the proof holds the lanes of vectors written out (decision 71).
    lanes_written_out: bool = false,
};

/// The solvers a proof can choose, as Kani's `#[kani::solver]` names them. CBMC 6.11.0 links
/// MiniSat and CaDiCaL, and runs Kissat and Z3 as programs of their own (decisions 13 and 60).
pub const Solver = enum { minisat, cadical, kissat, z3 };

/// The option of CBMC that names the program of an SMT solver.
pub const smt_solver_option = "--external-smt2-solver";

/// The arguments that give CBMC the proof's solver. CBMC writes the formula of an external solver
/// to a file, runs the program on it, and reads the values back for the trace. The file is in
/// DIMACS form for a SAT solver. `--z3` gives it the SMT-LIB form that Z3 reads (decision 60).
fn append_solver(arena: Allocator, arguments: *std.ArrayList([]const u8), options: Options) Allocator.Error!void {
    try arguments.appendSlice(arena, switch (options.solver) {
        .minisat => &.{ "--sat-solver", "minisat2" },
        .cadical => &.{ "--sat-solver", "cadical" },
        .kissat => &.{ "--external-sat-solver", options.kissat },
        .z3 => &.{ "--z3", smt_solver_option, options.z3 },
    });
}

/// The solver of a proof that chooses none: CBMC's own default, MiniSat. On the proofs of stdx's
/// `utf8` module it ran faster than CaDiCaL (decision 13).
pub const solver_default: Solver = .minisat;
pub const RunError = cbmc_process.Error || Io.Dir.WriteFileError;

pub const object_bits_default = limits.object_bits_default;
pub const object_bits_contracts_default = limits.object_bits_contracts_default;
pub const object_bits_contracts_steps = limits.object_bits_contracts_steps;
pub const object_bits_of = limits.object_bits_of;
pub const retries_object_bits = limits.retries_object_bits;
pub const next_object_bits = limits.next_object_bits;
pub const ran_out_of_objects = limits.ran_out_of_objects;
pub const timeout_seconds_default = limits.timeout_seconds_default;
pub const timeout_message = limits.timeout_message;
pub const memory_mib_default = limits.memory_mib_default;

/// The error of a proof of `options` whose run of CBMC passed its memory limit.
pub fn memory_text(arena: Allocator, options: Options) Allocator.Error![]const u8 {
    return limits.memory_text(arena, options.memory_mib, options.paths);
}

/// The command that runs CBMC on one proof: on the preprocessed C of `c_path`, or on the goto
/// program of `goto_path`.
pub fn argv(arena: Allocator, options: Options) Allocator.Error![]const []const u8 {
    var arguments: std.ArrayList([]const u8) = .empty;
    if (options.goto_path) |goto_path| {
        try arguments.appendSlice(arena, &.{ options.program, goto_path });
    } else {
        try arguments.appendSlice(arena, &.{ options.program, options.c_path, "--function", options.entry });
    }
    try arguments.appendSlice(arena, &.{
        "--arch",  options.architecture.cbmc_name(), "--os",                operating_system, "--json-ui",
        "--trace", "--drop-unused-functions",
        // A leak of sapo.allocator's memory fails the proof (decision 26).
               "--memory-leak-check",
    });
    if (options.unwind) |unwind| {
        try arguments.appendSlice(arena, &.{ "--unwind", try std.fmt.allocPrint(arena, "{d}", .{unwind}) });
    }
    if (try cbmc_contracts.unwindset(arena, options)) |set| try arguments.appendSlice(arena, &.{ "--unwindset", set });
    if (options.unwind != null or options.goto_path != null) try arguments.append(arena, "--unwinding-assertions");
    if (options.paths) try arguments.appendSlice(arena, &.{ "--paths", "lifo" });
    if (options.lanes_written_out) try arguments.appendSlice(arena, &lanes.whole_arrays);
    try arguments.appendSlice(arena, &.{ "--object-bits", try std.fmt.allocPrint(arena, "{d}", .{options.object_bits}) });
    try append_solver(arena, &arguments, options);
    return arguments.items;
}

pub const Status = enum { success, failure, unknown, other };

/// One step of a trace: a call, a return, a value a variable takes, or the failure.
pub const Step = struct {
    kind: Kind,
    /// The function a call enters, a return leaves, or that holds an assignment.
    function: []const u8,
    path: []const u8,
    line: u32,
    /// The variable an assignment writes, and the value, as CBMC writes it.
    lhs: []const u8 = "",
    value: []const u8 = "",
    /// The value's bits, highest first, as CBMC writes them.
    binary: []const u8 = "",

    pub const Kind = enum { call, @"return", assignment, failure };
};

pub const Property = struct {
    id: []const u8,
    /// The check: one of Sapo's (decision 4), or the class CBMC gives its own checks, such as
    /// `pointer_dereference` or `unwind`.
    check: []const u8,
    /// The Zig column of one of Sapo's checks, or 0.
    column: u32,
    message: []const u8,
    path: []const u8,
    line: u32,
    function: []const u8,
    status: Status,
    trace: []const Step,
};

pub const Outcome = struct {
    properties: []const Property,
    /// CBMC's error messages, such as a parse error in the C.
    errors: []const []const u8,
    /// Whether CBMC wrote a result at all.
    complete: bool,
    /// The largest memory that the system gave for the run of CBMC, in bytes (decision 19).
    peak_bytes: u64 = 0,
    /// The C or the goto program that CBMC read, which a run of coverage reads (decision 30).
    program_path: []const u8 = "",
    /// The seconds of the stored run, when the result came from the cache (decision 36).
    cached_seconds: ?f64 = null,
    /// The object bits of the run, when the driver ran the proof again because the bits of its
    /// first run held too few objects (decision 57).
    object_bits: ?u32 = null,
};

/// Runs the preprocessor and then CBMC, and reads CBMC's report. A proof with loop contracts runs
/// the steps of `cbmc_contracts`.
pub fn run(arena: Allocator, io: Io, options: Options) RunError!Outcome {
    if (options.contracts.len > 0 or options.function_contract != null) return cbmc_contracts.run(arena, io, options);
    var steps: cbmc_steps.Steps = .start(arena, io, options);
    var preprocessed = options;
    preprocessed.c_path = try preprocess.write(&steps, "") orelse return steps.failed();
    const result = try steps.run_last(try argv(arena, preprocessed), preprocessed.c_path) orelse return steps.failed();
    var outcome = try outcome_of(arena, result, options);
    try steps.keep(result, is_kept(outcome));
    outcome.peak_bytes = steps.peak_bytes;
    outcome.program_path = preprocessed.c_path;
    outcome.cached_seconds = steps.cached_seconds;
    return outcome;
}

/// Whether the cache keeps the run of `outcome`: a run that gave a result, or one that ran out of
/// objects, which the same C and arguments give again (decisions 36 and 57).
pub fn is_kept(outcome: Outcome) bool {
    return outcome.complete or ran_out_of_objects(outcome.errors);
}

/// The outcome of a run of CBMC: its report, or why it gave none.
pub fn outcome_of(arena: Allocator, result: cbmc_process.Result, options: Options) Allocator.Error!Outcome {
    const stopped: []const u8 = switch (result.ending) {
        .exited => "",
        .timed_out => timeout_message,
        .memory_passed => try memory_text(arena, options),
    };
    if (stopped.len > 0) {
        return .{ .properties = &.{}, .errors = try arena.dupe([]const u8, &.{stopped}), .complete = false, .peak_bytes = result.peak_bytes };
    }
    var outcome = parse(arena, result.stdout, options.features) catch |failure| switch (failure) {
        error.OutOfMemory => return error.OutOfMemory,
        else => Outcome{ .properties = &.{}, .errors = &.{}, .complete = false },
    };
    if (!outcome.complete) outcome.errors = try limits.with_reason(arena, outcome.errors, result.stderr);
    outcome.peak_bytes = result.peak_bytes;
    return outcome;
}

/// Reads the report that `cbmc --json-ui --trace` writes.
pub fn parse(arena: Allocator, text: []const u8, features: CpuFeatures) !Outcome {
    const root = try json.parse(arena, text, features);
    if (root != .array) return error.ReportMalformed;
    var properties: std.ArrayList(Property) = .empty;
    var errors: std.ArrayList([]const u8) = .empty;
    var complete = false;
    for (root.array) |message| {
        if (message != .object) continue;
        if (message.get("result")) |result| {
            complete = true;
            try parse_result(arena, result, &properties);
        }
        if (error_of(message)) |error_text| try errors.append(arena, error_text);
    }
    return .{ .properties = properties.items, .errors = errors.items, .complete = complete };
}

/// Appends each property of a `result` message to `properties`.
fn parse_result(arena: Allocator, result: json.Value, properties: *std.ArrayList(Property)) !void {
    if (result != .array) return error.ReportMalformed;
    for (result.array) |entry| try properties.append(arena, try parse_property(arena, entry));
}

/// The text of a message whose type is ERROR, or null for another message.
pub fn error_of(message: json.Value) ?[]const u8 {
    const kind = string_of(message, "messageType") orelse return null;
    if (!std.mem.eql(u8, kind, "ERROR")) return null;
    return string_of(message, "messageText") orelse "";
}

fn parse_property(arena: Allocator, entry: json.Value) !Property {
    const id = string_of(entry, "property") orelse return error.ReportMalformed;
    const description = string_of(entry, "description") orelse "";
    const place = place_of(entry);
    var property: Property = .{
        .id = id,
        .check = class_of(id),
        .column = 0,
        .message = description,
        .path = place.path,
        .line = place.line,
        .function = place.function,
        .status = status_of(string_of(entry, "status") orelse ""),
        .trace = &.{},
    };
    if (checks.described(description)) |named| {
        property.check, property.column, property.message = named;
    }
    if (std.mem.eql(u8, property.check, bit_cast_check) and property.status == .failure) property.status = .unknown;
    cbmc_contracts.rename(&property);
    // A reach check's trace can be most of the JSON, and the report writes none (decision 38).
    if (checks.is_reach(property.check)) return property;
    if (entry.get("trace")) |trace| property.trace = try cbmc_trace.parse(arena, trace);
    return property;
}

pub const Place = struct {
    path: []const u8 = "",
    line: u32 = 0,
    function: []const u8 = "",
};

/// The `sourceLocation` of a property or a step, or an empty place when it has none.
pub fn place_of(entry: json.Value) Place {
    const location = entry.get("sourceLocation") orelse return .{};
    return .{
        .path = string_of(location, "file") orelse "",
        .line = number_of(location, "line"),
        .function = string_of(location, "function") orelse "",
    };
}

/// The class in a CBMC property id, `<function>.<class>.<number>`.
fn class_of(id: []const u8) []const u8 {
    const last = std.mem.lastIndexOfScalar(u8, id, '.') orelse return id;
    const before = std.mem.lastIndexOfScalar(u8, id[0..last], '.') orelse return id[0..last];
    return id[before + 1 .. last];
}

fn status_of(text: []const u8) Status {
    if (std.mem.eql(u8, text, "SUCCESS")) return .success;
    if (std.mem.eql(u8, text, "FAILURE")) return .failure;
    if (std.mem.eql(u8, text, "UNKNOWN")) return .unknown;
    return .other;
}

pub const string_of = json.string_of;
const number_of = json.number_of;
pub const bool_of = json.bool_of;

// Tests.

const testing = std.testing;

test "argv passes the unwind bound and the unwinding assertions together" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arguments = try argv(arena_state.allocator(), .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .unwind = 7, .features = .{} });
    const joined = try std.mem.join(arena_state.allocator(), " ", arguments);
    try testing.expectEqualStrings("cbmc p.c --function sapo_proof_a --arch x86_64 --os linux --json-ui --trace --drop-unused-functions --memory-leak-check --unwind 7 " ++
        "--unwindset " ++ rewrite_remainder.unwindset ++ " --unwinding-assertions --object-bits 16 --sat-solver minisat2", joined);
}

test "argv on a goto program bounds the loop of CBMC's write set by its loop contracts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const contract: invariants.Contract = .{ .function = "f", .holds = "h", .goto_id = 0, .invariant = "", .assigns = "", .symbol_map = "", .targets = 4 };
    var wider = contract;
    wider.targets = 6;
    const arguments = try argv(arena_state.allocator(), .{
        .c_path = "p.c",
        .zig_lib = "/lib",
        .entry = "sapo_proof_a",
        .defines = &.{"SAPO_STUB_a=b"},
        .contracts = &.{ contract, wider },
        .function_contract = .{ .function = "f", .contract = "c", .declaration = "", .places_len = 8 },
        .goto_path = "p.goto",
        .features = .{},
    });
    const joined = try std.mem.join(arena_state.allocator(), " ", arguments);
    try testing.expectEqualStrings("cbmc p.goto --arch x86_64 --os linux --json-ui --trace --drop-unused-functions --memory-leak-check " ++
        "--unwindset __CPROVER_contracts_write_set_check_assigns_clause_inclusion.0:7 --unwinding-assertions " ++
        "--object-bits 16 --sat-solver minisat2", joined);
}

test "argv names the architecture of the C as CBMC's --arch takes it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arguments = try argv(arena_state.allocator(), .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .architecture = .aarch64, .features = .{} });
    const joined = try std.mem.join(arena_state.allocator(), " ", arguments);
    try testing.expect(std.mem.indexOf(u8, joined, " --arch arm64 --os linux ") != null);
}

test "argv checks paths apart with .paths alone, and takes whole arrays with written out lanes alone" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const merged = try std.mem.join(arena, " ", try argv(arena, .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .features = .{} }));
    try testing.expect(std.mem.indexOf(u8, merged, "--paths") == null and std.mem.indexOf(u8, merged, "--max-field") == null);
    const apart = try std.mem.join(arena, " ", try argv(arena, .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .paths = true, .features = .{} }));
    try testing.expect(std.mem.indexOf(u8, apart, " --paths lifo ") != null);
    const lanes_out = try std.mem.join(arena, " ", try argv(arena, .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .lanes_written_out = true, .features = .{} }));
    try testing.expect(std.mem.indexOf(u8, lanes_out, " --max-field-sensitivity-array-size 0 ") != null);
}

test "argv names the solver as CBMC's --sat-solver takes it" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arguments = try argv(arena_state.allocator(), .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .solver = .cadical, .features = .{} });
    try testing.expectEqualStrings("--sat-solver", arguments[arguments.len - 2]);
    try testing.expectEqualStrings("cadical", arguments[arguments.len - 1]);
}

test "argv runs Kissat and Z3 as CBMC's external solvers, from the programs the options name" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arguments = try argv(arena_state.allocator(), .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .solver = .kissat, .kissat = "/opt/bin/kissat", .features = .{} });
    try testing.expectEqualStrings("--external-sat-solver", arguments[arguments.len - 2]);
    try testing.expectEqualStrings("/opt/bin/kissat", arguments[arguments.len - 1]);
    for (arguments) |argument| try testing.expect(!std.mem.eql(u8, argument, "--sat-solver"));
    const smt = try argv(arena_state.allocator(), .{ .c_path = "p.c", .zig_lib = "/lib", .entry = "sapo_proof_a", .solver = .z3, .z3 = "/opt/bin/z3", .features = .{} });
    const last = try std.mem.join(arena_state.allocator(), " ", smt[smt.len - 5 ..]);
    try testing.expectEqualStrings("--object-bits 16 --z3 --external-smt2-solver /opt/bin/z3", last);
}

test "parse reads sapo's checks, CBMC's own checks and the trace of a failure" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const text =
        \\[{"program": "CBMC 6.11.0"},
        \\ {"messageText": "Type-checking", "messageType": "STATUS-MESSAGE"},
        \\ {"result": [
        \\  {"description": "integer_overflow|15|integer overflow", "property": "basic_midpoint__5.assertion.1",
        \\   "sourceLocation": {"file": "examples/basic.zig", "function": "basic_midpoint__5", "line": "8"},
        \\   "status": "FAILURE",
        \\   "trace": [
        \\    {"hidden": true, "stepType": "function-call", "function": {"identifier": "__CPROVER_initialize"}},
        \\    {"hidden": false, "stepType": "assignment", "lhs": "return_value_sapo_nondet_u32",
        \\     "sourceLocation": {"file": "examples/basic.zig", "function": "x", "line": "35"},
        \\     "value": {"binary": "10000000000000000000000000000000", "data": "2147483648u"}},
        \\    {"hidden": false, "stepType": "function-call", "function": {"identifier": "basic_midpoint__5"},
        \\     "sourceLocation": {"file": "examples/basic.zig", "function": "x", "line": "35"}},
        \\    {"hidden": false, "stepType": "function-call", "function": {"identifier": "__CPROVER_contracts_write_set_create"}},
        \\    {"hidden": true, "stepType": "function-return", "function": {"identifier": "__CPROVER_contracts_write_set_create"}},
        \\    {"hidden": false, "stepType": "function-call", "function": {"identifier": "memset"}},
        \\    {"hidden": true, "stepType": "function-return", "function": {"identifier": "memset"}},
        \\    {"hidden": false, "stepType": "failure", "sourceLocation": {"file": "examples/basic.zig", "line": "8"}}
        \\   ]},
        \\  {"description": "dereference failure: pointer NULL in *res", "property": "zig_addo_u32.pointer_dereference.2",
        \\   "sourceLocation": {"file": "zig.h", "function": "zig_addo_u32", "line": "812"}, "status": "SUCCESS"}
        \\ ]},
        \\ {"cProverStatus": "failure"}]
    ;
    const outcome = try parse(arena_state.allocator(), text, .{});
    try testing.expect(outcome.complete);
    try testing.expectEqual(2, outcome.properties.len);
    const overflow = outcome.properties[0];
    try testing.expectEqualStrings("integer_overflow", overflow.check);
    try testing.expectEqual(15, overflow.column);
    try testing.expectEqualStrings("integer overflow", overflow.message);
    try testing.expectEqual(8, overflow.line);
    try testing.expectEqual(Status.failure, overflow.status);
    try testing.expectEqual(5, overflow.trace.len);
    try testing.expectEqualStrings("2147483648u", overflow.trace[0].value);
    try testing.expectEqual(Step.Kind.call, overflow.trace[1].kind);
    try testing.expectEqualStrings("basic_midpoint__5", overflow.trace[1].function);
    try testing.expectEqual(Step.Kind.@"return", overflow.trace[3].kind);
    try testing.expectEqualStrings("memset", overflow.trace[3].function);
    const dereference = outcome.properties[1];
    try testing.expectEqualStrings("pointer_dereference", dereference.check);
    try testing.expectEqualStrings("dereference failure: pointer NULL in *res", dereference.message);
}

test "outcome_of says so when it cannot read the report" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const outcome = try outcome_of(arena_state.allocator(), .{ .ending = .exited, .stdout = "[{", .peak_bytes = 0 }, .{ .program = "", .preprocessor = "", .c_path = "", .zig_lib = "", .entry = "", .features = .{} });
    try testing.expectEqualDeep(&[_][]const u8{limits.no_report_message}, outcome.errors);
}

test "class_of reads the class of a property id" {
    try testing.expectEqualStrings("pointer_dereference", class_of("zig_addo_u32.pointer_dereference.2"));
    try testing.expectEqualStrings("unwind", class_of("sapo_proof_a.unwind.0"));
}

test "run stops a program that runs past its time, and names the time limit" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // /bin/sh runs the preprocessed file in place of CBMC's C as a script. The C exits at once,
    // and only the preprocessor's text waits far past the limit.
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "hang.c", .data = "exit 0\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    const started = Io.Timestamp.now(testing.io, .awake);
    const outcome = try run(arena, testing.io, .{
        .program = "/bin/sh",
        .preprocessor = try preprocess.write_executable(arena, testing.io, root, "wait", "#!/bin/sh\necho 'exec sleep 30'\n"),
        .c_path = try std.fs.path.join(arena, &.{ root, "hang.c" }),
        .zig_lib = root,
        .entry = "sapo_proof_a",
        .timeout_seconds = 1,
        .features = .{},
    });
    const elapsed = started.durationTo(Io.Timestamp.now(testing.io, .awake));
    try testing.expect(!outcome.complete);
    try testing.expectEqual(1, outcome.errors.len);
    try testing.expectEqualStrings(timeout_message, outcome.errors[0]);
    try testing.expect(elapsed.nanoseconds < 10 * std.time.ns_per_s);
}
