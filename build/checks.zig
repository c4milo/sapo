//! The tables of the checks of Sapo's own build: the error of each refused proof file, the report
//! lines of each example, and the files that the Zig blocks of the documents quote. Only Sapo's own
//! `zig build test` and `zig build examples` read them.

const std = @import("std");

/// The proof files of `src/sapo_refused_test.zig`, and the error that Sapo gives each one.
pub const refused_cases = @import("checks_refused.zig").refused_cases;

const checks_automatic = @import("checks_automatic.zig");
const checks_contracts = @import("checks_contracts.zig");
const checks_replays = @import("checks_replays.zig");
const checks_sarif = @import("checks_sarif.zig");
const checks_values = @import("checks_values.zig");
const excerpts = @import("checks_excerpts.zig");

/// An example file: the count of its proofs, and the line that the report writes for each failure
/// that a proof with `.should_fail` expects, so that a proof that fails at another check fails the
/// step.
pub const CheckedExample = struct {
    file: []const u8,
    proofs: u32,
    failures: []const []const u8,
    /// The module that the proof file imports, when it imports one.
    module: ?ExampleModule = null,
    /// The names of the imports whose private declarations the proofs read (decision 51).
    private_imports: []const []const u8 = &.{},
    /// The lines of coverage that the report writes. A file with some runs with `.coverage`.
    coverage: []const []const u8 = &.{},
    /// Texts of the SARIF file that the run writes (decision 61). A file with some runs with `.sarif`.
    sarif: []const []const u8 = &.{},
    /// The proofs that do not give the result they expect, which make the run exit with 1. An
    /// automatic proof has no `.should_fail` to give its failure, and a vacuous proof fails
    /// whatever `.should_fail` says.
    failed: u32 = 0,
    /// A text that a second run of the file must write, after the first run kept its results
    /// (decision 36). Empty for no second run.
    cached: []const u8 = "",
};

/// A module that an example's proof file imports, with the target and the mode that the build
/// gives it, as a project's build gives each module its own (decision 48), and the modules that it
/// imports (decision 50).
pub const ExampleModule = struct {
    name: []const u8,
    file: []const u8,
    target: std.Target.Query = .{},
    optimize: std.builtin.OptimizeMode = .Debug,
    imports: []const ExampleModule = &.{},
};

/// The module of `examples/module_graph.zig`, which imports a module whose root sits in a
/// directory of its own.
const checksum_module: ExampleModule = .{
    .name = "checksum",
    .file = "examples/module_graph_checksum.zig",
    .imports = &.{.{ .name = "digits", .file = "examples/module_graph/digits.zig" }},
};

/// The module of `examples/module_target.zig`: a target that no architecture of the proofs and no
/// host of the checks has, and a mode with no safety checks.
pub const machine_module: ExampleModule = .{
    .name = "module_target_machine",
    .file = "examples/module_target_machine.zig",
    .target = .{ .cpu_arch = .x86, .os_tag = .linux },
    .optimize = .ReleaseFast,
};

/// The module of `examples/private_import.zig`, whose files keep their helpers private.
pub const text_module: ExampleModule = .{ .name = "text", .file = "examples/private_import/text.zig" };

/// The examples of common tasks, as the README's table lists them.
pub const task_examples = [_]CheckedExample{
    .{ .file = "examples/bounds.zig", .proofs = 6, .failures = &.{
        "examples/bounds.zig:14:19: note: [integer_overflow] integer overflow\n",
        "examples/bounds.zig:68:16: note: [assert] the check agrees with the wide sum\n",
        "examples/bounds.zig:116:16: note: [assert] the total holds each record\n",
    } },
    .{ .file = "examples/align.zig", .proofs = 4, .failures = &.{
        "examples/align.zig:21:21: note: [integer_overflow] integer overflow\n",
        "examples/align.zig:27:21: note: [assert] assertion failed\n",
    } },
    .{ .file = "examples/parse_integer.zig", .proofs = 3, .failures = &.{"examples/parse_integer.zig:88:16: note: [assert] the parser agrees with the reference\n"} },
    .{ .file = "examples/varint.zig", .proofs = 3, .failures = &.{"examples/varint.zig:92:16: note: [assert] the value has no longer form\n"} },
    .{ .file = "examples/binary_search.zig", .proofs = 2, .failures = &.{"examples/binary_search.zig:34: note: [unwind] a loop here can run more times than the proof's .unwind allows\n"} },
    .{ .file = "examples/ring_buffer.zig", .proofs = 2, .failures = &.{"examples/ring_buffer.zig:76:24: note: [assert] the ring refuses a push when the model does\n"} },
    .{ .file = "examples/constant_time.zig", .proofs = 2, .failures = &.{"examples/constant_time.zig:55:16: note: [assert] the comparison agrees with std.mem.eql\n"} },
    .{ .file = "examples/state_machine.zig", .proofs = 2, .failures = &.{"examples/state_machine.zig:64:24: note: [assert] data comes only after the handshake\n"} },
};

/// The examples of Sapo's features.
pub const feature_examples = [_]CheckedExample{
    // The report must put a failed clause of a contract outside Sapo's contract code, and a write
    // that modifies does not name at its Zig line.
    .{ .file = "examples/contract.zig", .proofs = 18, .failures = &checks_contracts.clauses },
    // The report names a failed loop invariant and a write outside .modifies at their Zig lines.
    // A second run gives a proof with loop contracts the result that the first run kept.
    .{ .file = "examples/loop_invariant.zig", .proofs = 9, .cached = ", from the cache\nsapo: proof_count_passes_reads_a_global: PROVED in ", .failures = &.{
        "examples/loop_invariant.zig:15:15: note: [integer_overflow] integer overflow\n",
        "examples/loop_invariant.zig:14: note: [loop_invariant] a pass of the loop breaks the loop invariant\n",
        "examples/loop_invariant.zig:91: note: [modifies] the code writes memory that modifies does not name\n",
    } },
    // A pass that does not lower a loop's decreases value fails at the loop's line: an unsigned
    // value, and a tuple that CBMC orders by its fields, f0 then f1 (decision 47).
    .{ .file = "examples/loop_termination.zig", .proofs = 4, .failures = &.{
        "examples/loop_termination.zig:28: note: [loop_decreases] a pass of the loop does not lower its decreases value\n",
        "    in lower_bound_slow at examples/loop_termination.zig:28\n",
        "examples/loop_termination.zig:76: note: [loop_decreases] a pass of the loop does not lower its decreases value\n",
        "    in count_grid at examples/loop_termination.zig:76\n",
    } },
    // A fill of 10,000 bytes takes one step, past the 4,096 passes of a fill with a loop, and its
    // last byte has any value (decision 67).
    .{ .file = "examples/long_input.zig", .proofs = 3, .failures = &.{
        "examples/long_input.zig:71:15: note: [cover] a record takes the last byte: SATISFIED\n",
    } },
    // The proofs build the module for their own architecture, in Debug, whatever target and mode
    // the build gives it (decision 48). The solver picks the count, so the check holds its place.
    .{ .file = "examples/module_target.zig", .module = machine_module, .proofs = 4, .failures = &.{
        "examples/module_target_machine.zig:18:18: note: [integer_overflow] integer overflow\n",
        "    in bytes_of_words at examples/module_target_machine.zig:18\n" ++
            "    in proof_bytes_of_words_overflows at examples/module_target.zig:30\n",
    } },
    // A failure in a module that an import imports prints at that module's line, with each call
    // to it (decision 50). The root of that module sits in a directory of its own.
    .{ .file = "examples/module_graph.zig", .module = checksum_module, .proofs = 2, .failures = &.{
        "examples/module_graph/digits.zig:13:17: note: [integer_overflow] integer overflow\n",
        "    in value_slip at examples/module_graph/digits.zig:13\n" ++
            "    in sum_slip at examples/module_graph_checksum.zig:16\n" ++
            "    in proof_sum_slip_overflows at examples/module_graph.zig:24\n",
    } },
    // A proof in the struct `proofs` reaches a private function, and the report names its line.
    .{ .file = "examples/private.zig", .proofs = 2, .failures = &.{
        "examples/private.zig:17:14: note: [integer_overflow] integer overflow\n",
        "    in sum_narrow at examples/private.zig:17\n",
    } },
    // A proof stubs a private function of another file by its path. The report gives the input
    // of the stub at the stub's line (decision 49).
    .{ .file = "examples/private_stub.zig", .proofs = 2, .failures = &.{
        "examples/private_stub.zig:26:15: note: [cover] a line and its newline can come before the rest: SATISFIED\n",
        "examples/private_stub_lines.zig:7:16: note: [slice_start_after_end] start index is larger than end index\n",
        "    in rest_slip at examples/private_stub_lines.zig:7\n" ++
            "    in proof_rest_slip_skips_a_missing_newline at examples/private_stub.zig:35\n",
        " at examples/private_stub.zig:13\n",
    } },
    // Two proofs give one path a loop invariant, and each calls its own instance of the generic
    // function (decision 65).
    .{ .file = "examples/loop_by_path.zig", .proofs = 4, .failures = &.{
        "examples/loop_by_path.zig:69:15: note: [cover] a piece can hold more than one byte: SATISFIED\n",
        "examples/loop_by_path_records.zig:43:42: note: [index_out_of_bounds] index out of bounds\n",
    } },
    // A contract names a private and generic function by its path (decision 65).
    .{ .file = "examples/contract_by_path.zig", .proofs = 4, .failures = &checks_contracts.by_path },
    // Sapo's own contract of a search of the standard library, checked and used (decision 65).
    .{ .file = "examples/std_contracts.zig", .proofs = 6, .failures = &checks_contracts.std_contracts },
    // A stub gives an extern C function a body in its proof, and the report gives the stub's input
    // at the stub's line. A proof with no stub fails at the call, with a hint (decision 52).
    .{ .file = "examples/extern_stub.zig", .proofs = 3, .failures = &.{
        "examples/extern_stub.zig:22:22: note: [integer_out_of_bounds] integer does not fit in destination type\n",
        "    input i64 = -1 (0xffffffffffffffff) at examples/extern_stub.zig:29\n" ++
            "    in received_slip at examples/extern_stub.zig:22\n",
        "examples/extern_stub.zig:14: note: [no-body] no body for callee device_read; give the proof a stub of it with sapo.stub\n",
        "sapo: proof_received_fits: PROVED in ",
    } },
    // A fill of Sapo's runs in full whatever .unwind says, and a vector operation is a loop over
    // its lanes: an .unwind of the count of lanes fails there (decision 53).
    .{ .file = "examples/vector.zig", .proofs = 3, .failures = &.{
        "sapo: proof_line_len_finds_the_first_end: PROVED in ",
        "examples/vector.zig:38:42: note: [index_out_of_bounds] index out of bounds\n",
        "    in line_len_slip at examples/vector.zig:38\n",
        "examples/vector.zig:21: note: [unwind] a loop here can run more times than the proof's .unwind allows\n",
        "    in line_len at examples/vector.zig:21\n",
    } },
    .{ .file = "examples/vector_invariant.zig", .proofs = 3, .failures = &checks_values.vector_invariant },
    .{ .file = "examples/for_invariant.zig", .proofs = 2, .failures = &checks_values.for_invariant },
    .{ .file = "examples/message_lists.zig", .proofs = 2, .failures = &checks_values.message_lists },
    .{ .file = "examples/second_walk.zig", .proofs = 3, .failures = &checks_values.second_walk },
    .{ .file = "examples/split_reads.zig", .proofs = 3, .failures = &checks_values.split_reads },
    .{ .file = "examples/pointer_moves.zig", .proofs = 3, .failures = &checks_values.pointer_moves },
    .{ .file = "examples/bit_cast.zig", .proofs = 6, .failures = &checks_values.bit_casts, .failed = 1 },
    // A line that `std.Io.Writer` formats: each proof checks each path apart (decision 55). The
    // solver picks the length, so the check holds its type alone.
    .{ .file = "examples/formatting.zig", .proofs = 2, .failures = &.{
        "sapo: proof_content_length: PROVED in ",
        "examples/formatting.zig:24:59: note: [unwrap_error] attempt to unwrap error\n" ++
            "    input u16 = ",
        "    in content_length_short at examples/formatting.zig:24\n" ++
            "    in proof_content_length_short at examples/formatting.zig:55\n",
    } },
    // A contract of a recursive function: each inner call takes the contract's stub, and a failed
    // clause of an inner call names the line of the call (decision 56).
    .{ .file = "examples/recursion.zig", .proofs = 4, .failures = &checks_contracts.recursion },
    // A proof with a contract that runs out of objects at 10 bits runs again at 12, and its line
    // names the bits. A proof that sets them runs once (decision 57).
    .{ .file = "examples/object_bits.zig", .proofs = 2, .failures = &.{
        "sapo: proof_cell_contract: PROVED in ",
        " MiB, at 12 object bits",
        "sapo: proof_cell_contract_at_12_bits: PROVED in ",
    } },
    // A read of a byte that `undefined` wrote fails at its Zig line: a field that crosses a return
    // and an argument, and a byte past a copy of a length that the proof sets (decision 58).
    .{ .file = "examples/undefined.zig", .proofs = 17, .failures = &checks_values.undefined_reads },
    // A copy of a length that an input decides, as a loop: each check of CBMC's own copy fails at the
    // Zig line of the copy, and so does a copy past `.copy_len_max` (decision 65).
    .{ .file = "examples/copies.zig", .proofs = 9, .failures = &checks_values.copies },
    // The checks that Zig's C leaves out: a number, a tag name, a `switch` and an error (decision 63).
    .{ .file = "examples/enum_values.zig", .proofs = 7, .failures = &checks_values.enum_values },
    // A name that the C cuts, and a message with bytes that JSON refuses.
    .{ .file = "examples/report_text.zig", .proofs = 2, .failures = &checks_values.report_text },
    .{ .file = "examples/backend.zig", .proofs = 3, .failures = &checks_values.backend_branches },
    // A proof reads the private declarations of each file of a module, through the copy that
    // `.private_imports` opens. The report names the module's own file (decision 51).
    .{ .file = "examples/private_import.zig", .module = text_module, .private_imports = &.{"text"}, .proofs = 5, .failures = &.{
        "examples/private_import/text/word.zig:51:25: note: [integer_out_of_bounds] integer does not fit in destination type\n",
        "    in short_len_slip at examples/private_import/text/word.zig:51\n" ++
            "    in proof_short_len_slip_overflows at examples/private_import.zig:62\n",
        "sapo: automatic_count_words: PROVED in ",
    } },
    // A proof that allocates reaches the builtins of zig.h for an address (decision 27). A copy
    // between two objects passes Zig's check of an overlap, and one inside an object fails it
    // (decision 28).
    .{ .file = "examples/memory.zig", .proofs = 8, .failures = &.{"examples/memory.zig:71:35: note: [memcpy_alias] @memcpy arguments alias\n"} },
    // An exported memset keeps its own name in the C, so CBMC reads the file (decision 68).
    .{ .file = "examples/own_memset.zig", .proofs = 3, .failures = &.{"examples/own_memset.zig:84:16: note: [assert] fill_whole_stores sets each byte\n"} },
    // A check of sapo.allocator and each of its inputs take the caller's line (decision 26).
    // A proof that never allocates reaches no assert of sapo.allocator, and proves (decision 38).
    .{ .file = "examples/allocator.zig", .proofs = 8, .failures = &.{
        "sapo: proof_empty_list_allocates_nothing: PROVED in ",
        "examples/allocator.zig:19:19: note: [cover] the second append can fail: SATISFIED\n",
        "examples/allocator.zig:29: note: [pointer_dereference] dereference failure: deallocated dynamic object in *t0\n",
        "examples/allocator.zig:38: note: [assert] free gives the length that alloc gave\n",
        "examples/allocator.zig:47: note: [precondition_instance] double free\n",
        "examples/allocator.zig:70: note: [leak] the proof ends with memory that it allocated and did not free\n",
        "    input bool = FALSE at examples/allocator.zig:56\n",
        "    input bool = TRUE at examples/allocator.zig:57\n",
        "sapo: proof_zeros_of_each_length: PROVED in ",
        "examples/allocator.zig:106:15: note: [cover] a length of 0: SATISFIED\n",
    } },
    // A proof of std.unicode reads a table whose C literal holds a digit after an octal escape,
    // which CBMC misreads unless the driver writes the digit as an escape (design §7).
    .{ .file = "examples/std_unicode.zig", .proofs = 2, .failures = &.{"std/unicode.zig:1425:50: note: [index_out_of_bounds] index out of bounds\n"} },
    // An automatic proof of each public function of a module. The report names each skipped
    // function and the argument of each input, and the replay calls the proof of the set
    // (decision 31).
    .{
        .file = "examples/automatic.zig",
        .sarif = &checks_sarif.automatic,
        .proofs = 7,
        .failed = 2,
        .failures = &.{
            "sapo: automatic_larger_u8: PROVED in ",
            "sapo: automatic_at: PROVED in ",
            "examples/automatic_bytes.zig:15:15: error: [integer_overflow] integer overflow\n",
            " at argument 1 of average\n",
            " at argument 2 of average\n",
            "    in average at examples/automatic_bytes.zig:15\n    replay:",
            "    sapo.replay(bytes.proof(\"average\"), &.{",
            "sapo: automatic_duplicate: PROVED in ",
            // A leak names the function, and an input of the allocator the line of its caller.
            // The solver chooses which later allocation fails, but each leak needs the first.
            "examples/automatic_bytes.zig:41: error: [leak] the proof ends with memory that it allocated and did not free\n",
            "    input bool = FALSE at examples/automatic_bytes.zig:42\n",
        },
    },
    // Contracts in a set: a failed ensures at the line of its function, with no call of Sapo's
    // after the inputs, a requires that no input meets, and a stub that the set's check allows
    // (decision 39).
    .{
        .file = "examples/automatic_contracts.zig",
        .proofs = 4,
        .failed = 2,
        .failures = &.{
            "sapo: automatic_copy: PROVED in ",
            "sapo: proof_copy_into_a_frame: PROVED in ",
            "examples/automatic_contracts_buffers.zig:17: error: [ensures] the result meets the ensures of the contract\n",
            " at argument 1 of last\n    replay:",
            "    sapo.replay(set.proof(\"last\"), &.{",
            "sapo: automatic_header_sum: VACUOUS in ",
            "examples/automatic_contracts_buffers.zig:22: error: [reach] no input reaches the call of header_sum\n",
        },
    },
    // Automatic proofs of generic functions: a proof for each choice of the types, with the
    // types in its path, and a skip of a shape that Sapo does not read (decision 34).
    .{
        .file = "examples/generic.zig",
        .proofs = 6,
        .failed = 1,
        .failures = &.{
            "sapo: automatic_midpoint: skipped, since Sapo reads no shape of argument 2\n",
            // The step of decision 35 finds the instance that Zig refuses.
            "sapo: automatic_is_even_i16: skipped, since Zig refuses it: examples/generic_items.zig:20:12: error: remainder division with 'i16' and 'comptime_int': signed integers and floats must use @rem or @mod\n",
            "examples/generic_items.zig:8:28: error: [integer_overflow] integer overflow\n",
            " at argument 2 of last(u8)\n",
            "    sapo.replay(items.proof(\"last(u8)\"), &.{",
            "sapo: automatic_is_even_u8: PROVED in ",
            "sapo: automatic_prefix_2_i16: PROVED in ",
        },
    },
    // Conversions between integers and floats: CBMC computes each one as Zig does, and finds a
    // value out of the bounds of the integer (decision 42).
    .{
        .file = "examples/floats.zig",
        .proofs = 8,
        .failed = 1,
        .failures = &.{
            "sapo: proof_percent_byte_checked: PROVED in ",
            "examples/floats.zig:14:12: error: [float_to_int_out_of_bounds] integer part of floating point value out of bounds\n",
            "    input f64 = 100 (0x4059000000000000) at examples/floats.zig:30\n",
            "    sapo.replay(proof_percent_byte, &.{ 0x4059000000000000 });",
            "sapo: proof_u32_comes_back_through_f64: PROVED in ",
            "examples/floats.zig:45:16: note: [assert] a u32 comes back through an f32\n",
            "sapo: proof_tan_keeps_zero: PROVED in ",
            // The report gives the value of each float input, from the bits of its width (decision 43).
            "examples/floats.zig:63:16: note: [assert] 0.1 comes back through an f64\n",
            "    input f128 = 0.1 (0x3ffb999999999999999999999999999a) at examples/floats.zig:60\n",
            "examples/floats.zig:71:16: note: [assert] the largest f16 plus 32 is finite\n",
            "    input f16 = 65500 (0x7bff) at examples/floats.zig:69\n",
            "examples/floats.zig:81:16: note: [assert] the sum does not depend on its order\n",
            // An array is one input, as a Zig value (decision 46).
            "    input [3]f32 = .{ ",
        },
    },
    // The remainder of a float: Sapo gives `fmodf`, `fmod`, `fmodq` and `__fmodh` an exact body,
    // and a proof with an `.unwind` of its own still runs each loop of that body to its end
    // (decision 45). The solver picks the angle, so the check holds the type of the input alone.
    .{
        .file = "examples/remainder.zig",
        .proofs = 4,
        .failures = &.{
            "sapo: proof_wrap_degrees_bounds: PROVED in ",
            "examples/remainder.zig:26:16: note: [assert] the wrapped angle is less than 360\n",
            "    input f32 = ",
            "sapo: proof_seven_rem_three: PROVED in ",
            "sapo: proof_rem_under_unwind: PROVED in ",
        },
    },
    // A composite input is one line of the report, as a Zig value: a struct with its fields, an
    // enum by its tag, bytes as a string literal, and a slice up to its length (decision 46). The
    // solver picks the key and the bytes, so the check holds the parts that the slips fix.
    .{
        .file = "examples/composite.zig",
        .proofs = 3,
        .failures = &.{
            "sapo: proof_put_needs_a_body: PROVED in ",
            "examples/composite.zig:42:16: note: [assert] a put of up to size_max bytes runs\n" ++
                "    input composite.Request = .{ .method = .put, .key = \"",
            "\", .size = 512 } at examples/composite.zig:40\n",
            "examples/composite.zig:59:41: note: [assert] the store finds only a whole key\n    input []u8 = \"",
        },
    },
    // Each proof fails at one value of each input alone, so the check holds the whole line of an
    // input of each composite kind (decision 46).
    .{
        .file = "examples/composite_kinds.zig",
        .proofs = 5,
        .failures = &.{
            "    input struct { u8, bool } = .{ 1, true } at examples/composite_kinds.zig:31\n",
            "    input @Vector(2, u16) = .{ 1, 300 } at examples/composite_kinds.zig:32\n",
            "    input []i8 = .{ -1, 4 } at examples/composite_kinds.zig:34\n",
            "    input composite_kinds.Open = @enumFromInt(7) at examples/composite_kinds.zig:43\n",
            "    input composite_kinds.Shape = .{ .circle = 3 } at examples/composite_kinds.zig:44\n",
            "    input composite_kinds.Shape = .none at examples/composite_kinds.zig:45\n",
            "    input ?u8 = null at examples/composite_kinds.zig:52\n",
            "    input error{Full,ReadOnly}!u8 = error.Full at examples/composite_kinds.zig:53\n",
            "    input ?void = {} at examples/composite_kinds.zig:54\n",
            "    input composite_kinds.Flags = 5 (0x5) at examples/composite_kinds.zig:61\n",
            "    input composite_kinds.Range = sapo_any(3, 9) at examples/composite_kinds.zig:62\n",
            "sapo: proof_bool_is_one_bit: PROVED in ",
        },
    },
    // The report gives each input in its own type: a signed input with its sign, and an input of
    // an odd width or of more than 64 bits with the bits of its width alone. A `c_int` shows as an
    // `i32`, and the high part of an `i100` comes first (decision 44).
    .{
        .file = "examples/inputs.zig",
        .proofs = 6,
        .failures = &.{
            "sapo: proof_magnitude_unsigned: PROVED in ",
            "examples/inputs.zig:11:16: note: [integer_overflow] integer overflow\n",
            "    input i32 = -2147483648 (0x80000000) at examples/inputs.zig:26\n",
            "examples/inputs.zig:32:21: note: [integer_overflow] integer overflow\n",
            "    input u7 = 127 (0x7f) at examples/inputs.zig:37\n",
            "examples/inputs.zig:43:19: note: [integer_overflow] integer overflow\n",
            "    input i5 = -16 (0x10) at examples/inputs.zig:48\n",
            "examples/inputs.zig:53:23: note: [integer_overflow] integer overflow\n",
            "    input u128 = 340282366920938463463374607431768211455 (0xffffffffffffffffffffffffffffffff) at examples/inputs.zig:58\n",
            "examples/inputs.zig:63:5: note: [integer_overflow] integer overflow\n",
            "    input i100 = -633825300114114700748351602688 (0x8000000000000000000000000) at examples/inputs.zig:68\n",
        },
    },
    // Functions that a module names through declarations: the build follows each one to its
    // function, and the proof takes the name of the declaration (decision 41).
    .{
        .file = "examples/aliases.zig",
        .proofs = 4,
        .failed = 1,
        .failures = &.{
            "sapo: automatic_first_or_null_u8: PROVED in ",
            "sapo: automatic_count_u8: PROVED in ",
            "examples/aliases_parts.zig:15:17: error: [integer_overflow] integer overflow\n",
            " at argument 2 of midpoint(u8)\n",
            "    sapo.replay(names.proof(\"midpoint(u8)\"), &.{",
            "sapo: automatic_Range_has_u8: PROVED in ",
        },
    },
    // A type that states its rule, and one that also makes its values on new memory. An automatic
    // proof gives each broken rule at the line of the function, with no call (decision 32).
    .{
        .file = "examples/type_values.zig",
        .proofs = 8,
        .failed = 2,
        .failures = &.{
            "examples/type_values.zig:24:15: note: [cover] two readers can start with different bytes: SATISFIED\n",
            "sapo: proof_between_gives_the_range_back: PROVED in ",
            "sapo: automatic_width: PROVED in ",
            "examples/type_values_ranges.zig:27: error: [type_invariant] narrow breaks the invariant of argument 1\n",
            "    input type_values_ranges.Range = .{ .low = ",
            " at argument 2 of narrow\n    replay:",
            "    sapo.replay(ranges_proofs.proof(\"narrow\"), &.{",
            "sapo: automatic_next: PROVED in ",
            "sapo: automatic_remaining: PROVED in ",
            "examples/type_values_ranges.zig:61: error: [type_invariant] skip breaks the invariant of argument 1\n",
            "    input type_values_ranges.Reader = sapo_any(\"",
            " at argument 2 of skip\n    replay:",
        },
    },
    // One set over a module proves the functions of each type that states a rule, and names each
    // proof after the path of its function (decision 33).
    .{ .file = "examples/type_methods.zig", .proofs = 8, .failed = 3, .failures = &checks_automatic.type_methods },
    // Arguments that hold slices, and a type whose rule needs no `sapo_any` (decision 62).
    .{ .file = "examples/automatic_slices.zig", .proofs = 5, .failed = 2, .failures = &checks_automatic.slices },
    // The report names the line that an assume keeps each input from, and the body that a
    // contract's stub replaces. A proof that checks a contract runs the steps of a goto program
    // (decision 30).
    .{ .file = "examples/coverage.zig", .proofs = 4, .failures = &.{}, .coverage = &.{
        "examples/coverage.zig: 9 of 10 lines reached\nexamples/coverage.zig:14: note: [coverage] no input reaches this line\nsapo: proof_class_of_each_byte: PROVED in ",
        "examples/coverage.zig: 9 of 9 lines reached\nsapo: proof_digit_value_contract: PROVED in ",
        "examples/coverage.zig: 6 of 6 lines reached\nsapo: proof_digit_value_with_its_contract: PROVED in ",
        "examples/coverage.zig: 7 of 8 lines reached\nexamples/coverage.zig:33: note: [coverage] no input reaches this line\nsapo: wrote the coverage to ",
    } },
    // A proof whose assumes no input meets, and an automatic proof whose argument no value of its
    // type gives, fail as vacuous. A proof that sets `.reach_checks = false` proves (decision 38).
    .{
        .file = "examples/vacuous.zig",
        .sarif = &checks_sarif.vacuous,
        .proofs = 4,
        .failed = 2,
        .failures = &.{
            "sapo: proof_below_the_range_is_vacuous: VACUOUS in ",
            "examples/vacuous.zig:21:16: error: [reach] no input reaches this assert: a value below the range gives its low end\nsapo: proof_below_the_range: PROVED in ",
            "sapo: proof_inside_the_range: PROVED in ",
            "sapo: automatic_raised: VACUOUS in ",
            "examples/vacuous_levels.zig:19: error: [reach] no input reaches the call of raised\n",
        },
    },
    // Facts about each item of a slice, in an assertion, an assumption, a loop invariant and a
    // contract (decision 59). A length above the most items of the quantifier fails at its call.
    .{ .file = "examples/quantifier.zig", .proofs = 7, .failures = &.{
        "examples/quantifier.zig:81:16: note: [assert] the search finds the value",
        "examples/quantifier.zig:90:28: note: [assert] the length of a quantifier is at most its len_max",
    } },
    // A proof under Z3, and the overflow of each integer width under each solver (decision 60). A
    // solver that proves a false statement makes the example fail.
    .{ .file = "examples/solvers.zig", .proofs = 9, .failures = &.{
        "sapo: proof_polynomial_has_its_value: PROVED in ",
        "sapo: proof_minisat_overflow_slip: FAILED, as should_fail expects in ",
        "sapo: proof_cadical_overflow_slip: FAILED, as should_fail expects in ",
        "sapo: proof_kissat_overflow_slip: FAILED, as should_fail expects in ",
        "sapo: proof_z3_overflow_slip: FAILED, as should_fail expects in ",
        "examples/solvers.zig:84:14: note: [integer_overflow] integer overflow",
    } },
    // Pointers with a sentinel: an automatic proof gives each one its elements and then its
    // sentinel, and a hand proof takes one from the library (decision 40).
    .{
        .file = "examples/sentinel.zig",
        .proofs = 6,
        .failed = 1,
        .failures = &.{
            "sapo: proof_length_counts_each_byte: PROVED in ",
            "sapo: proof_upper_keeps_the_length: PROVED in ",
            "sapo: automatic_length: PROVED in ",
            "examples/sentinel_strings.zig:18:8: error: [index_out_of_bounds] index out of bounds\n",
            "    input []u8 = \"",
            " at argument 1 of copy_terminated\n",
            "    input [:0]u8 = \"",
            " at argument 2 of copy_terminated\n",
            "    sapo.replay(set.proof(\"copy_terminated\"), &.{",
            "sapo: automatic_upper_in_place: PROVED in ",
            "sapo: automatic_count_spaces: PROVED in ",
        },
    },
};

/// The replay tests that `zig build examples` runs, and the name of the part of each one.
pub const replays = checks_replays.replays;
pub const replay_part = checks_replays.replay_part;

/// The documents whose Zig blocks `tools/document_excerpts.zig` holds to the files they quote.
pub const excerpt_documents = excerpts.excerpt_documents;
/// The files that the Zig blocks of `excerpt_documents` quote.
pub const excerpt_sources = excerpts.excerpt_sources;
