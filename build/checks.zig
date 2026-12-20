//! The tables of the checks of sapo's own build: the error of each refused proof file, the report
//! lines of each example, and the files that the Zig blocks of the documents quote. Only sapo's own
//! `zig build test` and `zig build examples` read them.

const std = @import("std");

/// The proof files of `src/sapo_refused_test.zig`, and the error that sapo gives each one.
pub const refused_cases = [_]struct { name: []const u8, error_text: []const u8 }{
    .{ .name = "memory_zero", .error_text = "sapo: proof proof_a sets .memory_mib to 0; give it the MiB that CBMC may hold, or null" },
    .{ .name = "proofs_and_file", .error_text = "sapo: the proof file declares proof_a outside pub const proofs; keep each proof of the file in the struct" },
    .{ .name = "proofs_not_struct", .error_text = "sapo: pub const proofs of the proof file must be a struct of proofs" },
    .{ .name = "proofs_not_struct_type", .error_text = "sapo: pub const proofs of the proof file must be a struct of proofs" },
    .{ .name = "stub_twice", .error_text = "sapo: proof proof_a stubs one function twice" },
    .{ .name = "stub_private_twice", .error_text = "sapo: proof proof_a stubs one function twice" },
    .{ .name = "stub_private_path", .error_text = "sapo: stub_private takes the path of a function, as \"message.message_scan.line_content_len\", not \"lines/scan.count\"" },
    .{ .name = "stub_private_name", .error_text = "sapo: stub_private takes the path of a function, as \"message.message_scan.line_content_len\", not \"count\"" },
    .{ .name = "stub_private_long", .error_text = "sapo: the path of stub_private is longer than 256 bytes" },
    .{ .name = "contract_unchecked", .error_text = "sapo: proof proof_a stubs a contract that no proof of the file checks; give the proof that calls its check the option .contract" },
    .{ .name = "spec_empty", .error_text = "sapo.Contract: the spec declares no clause; declare pub fn requires, ensures, modifies or old" },
    .{ .name = "spec_other", .error_text = "sapo.Contract: the spec declares require; a spec declares only requires, ensures, modifies and old" },
    .{ .name = "stub_inline", .error_text = "sapo: a stub replaces a function with Zig's calling convention" },
    .{ .name = "object_bits_zero", .error_text = "sapo: proof proof_a sets .object_bits to 0; CBMC takes 1 to 63" },
    .{ .name = "invariants_many", .error_text = "sapo: proof proof_a has more than 16 loop invariants" },
    .{ .name = "invariant_values", .error_text = "sapo: the holds of a loop invariant takes 2 values, and .values names 3" },
    .{ .name = "invariant_not_bool", .error_text = "sapo: the holds of a loop invariant gives a bool" },
    .{ .name = "invariant_name", .error_text = "sapo: .values of a loop invariant names 'the index', which is not a Zig identifier" },
    .{ .name = "invariant_name_twice", .error_text = "sapo: .values of a loop invariant names index twice" },
    .{ .name = "invariant_modifies_many", .error_text = "sapo: .modifies of a loop invariant names more than 16 values" },
    .{ .name = "decreases_signed", .error_text = "sapo: the decreases of a loop invariant gives an unsigned integer or a tuple of them, not a i16; CBMC checks only that the value falls, and a signed value can fall forever" },
    .{ .name = "decreases_tuple_signed", .error_text = "sapo: the decreases of a loop invariant gives an unsigned integer or a tuple of them, not a struct { u8, i8 }; CBMC checks only that the value falls, and a signed value can fall forever" },
    .{ .name = "decreases_count", .error_text = "sapo: the decreases of a loop invariant takes 2 values, and holds takes 1" },
    .{ .name = "decreases_type", .error_text = "sapo: value 1 of the decreases of a loop invariant is a u16, and holds takes a u8" },
    .{ .name = "decreases_long", .error_text = "sapo: the decreases of a loop invariant gives a tuple of at most 8 fields" },
    .{ .name = "decreases_generic", .error_text = "sapo: the decreases of a loop invariant cannot be generic" },
    .{ .name = "decreases_not_function", .error_text = "sapo: the decreases of a loop invariant is a function, not a comptime_int" },
    .{ .name = "invariant_option", .error_text = "sapo: a loop invariant has no option .decrease; its options are .loop, .values, .modifies and .decreases" },
    .{ .name = "contract_old_without_ensures", .error_text = "sapo.Contract: old gives a value to ensures, and the spec declares no ensures" },
    .{ .name = "contract_old_type", .error_text = "sapo.Contract: ensures takes the value of old after the result, a u32" },
    .{ .name = "contract_place_const", .error_text = "sapo.Contract: a place of modifies is a mutable pointer or slice, not a *const u32" },
    .{ .name = "contract_places_not_tuple", .error_text = "sapo.Contract: modifies gives a tuple of pointers and slices, not a *u32" },
    .{ .name = "contract_places_many", .error_text = "sapo.Contract: modifies gives more than 16 places" },
    .{ .name = "contract_clause_parameters", .error_text = "sapo.Contract: modifies of the spec has 0 parameters, and must have 1" },
    .{ .name = "contract_requires_not_bool", .error_text = "sapo.Contract: requires of the spec gives a bool" },
    .{ .name = "automatic_exclude_unknown", .error_text = "sapo.automatic: .exclude names halved, which the module does not declare" },
    .{ .name = "automatic_exclude_unknown_path", .error_text = "sapo.automatic: .exclude names Counter.adds, which the module does not declare" },
    .{ .name = "automatic_slice_zero", .error_text = "sapo.automatic: .slice_len_max must be 1 or more" },
    .{ .name = "automatic_types_empty", .error_text = "sapo.automatic: .types must hold one type or more" },
    .{ .name = "automatic_exclude_instance", .error_text = "sapo.automatic: .exclude names doubled(u8), which the set makes no instance of" },
    .{ .name = "automatic_types_of_unknown", .error_text = "sapo.automatic: .types_of names halved, which the module does not declare" },
    .{ .name = "automatic_types_of_empty", .error_text = "sapo.automatic: .types_of gives doubled no type" },
    .{ .name = "automatic_and_proofs", .error_text = "sapo: the proof file declares the automatic set module outside pub const proofs; keep each proof of the file in the struct" },
    .{ .name = "automatic_twice", .error_text = "sapo.automatic: two sets prove a function named doubled; exclude it from one of them" },
    .{ .name = "automatic_twice_method", .error_text = "sapo.automatic: two sets prove a function named Counter.add; exclude it from one of them" },
    .{ .name = "automatic_contract_unproved", .error_text = "sapo.automatic: .contracts holds a contract of a function that the set does not prove" },
    .{ .name = "automatic_contract_excluded", .error_text = "sapo.automatic: .contracts holds the contract of doubled, which .exclude names" },
    .{ .name = "automatic_contract_refused", .error_text = "sapo.automatic: .contracts holds the contract of length, which takes no proof: sapo makes no argument of type [*]const u8" },
    .{ .name = "automatic_contract_twice", .error_text = "sapo.automatic: .contracts holds two contracts of one function" },
    .{ .name = "type_any_signature", .error_text = "sapo: sapo_refused_test.TakesAny.sapo_any must be a function that takes nothing and gives a sapo_refused_test.TakesAny" },
    .{ .name = "type_invariant_signature", .error_text = "sapo: sapo_refused_test.CountsRule.sapo_invariant must be a function that takes a sapo_refused_test.CountsRule or a *const sapo_refused_test.CountsRule and gives a bool" },
    .{ .name = "new_slice_no_bits", .error_text = "sapo.any_new_slice: void has no bits, so it needs no memory" },
    .{ .name = "new_sentinel_slice_no_bits", .error_text = "sapo.any_new_sentinel_slice: void has no bits, so it needs no memory" },
    .{ .name = "any_f80", .error_text = "sapo.any: no value of type f80: CBMC computes an 80-bit float as a binary128 on x86-64, and has no model of it on aarch64" },
};

/// An example file: the count of its proofs, and the line that the report writes for each failure
/// that a proof with `.should_fail` expects, so that a proof that fails at another check fails the
/// step.
pub const CheckedExample = struct {
    file: []const u8,
    proofs: u32,
    failures: []const []const u8,
    /// The module that the proof file imports, when it imports one.
    module: ?ExampleModule = null,
    /// The lines of coverage that the report writes. A file with some runs with `.coverage`.
    coverage: []const []const u8 = &.{},
    /// The proofs that do not give the result they expect, which make the run exit with 1. An
    /// automatic proof has no `.should_fail` to give its failure, and a vacuous proof fails
    /// whatever `.should_fail` says.
    failed: u32 = 0,
    /// A text that a second run of the file must write, after the first run kept its results
    /// (decision 36). Empty for no second run.
    cached: []const u8 = "",
};

/// A module that an example's proof file imports, with the target and the mode that the build
/// gives it, as a project's build gives each module its own (decision 48).
pub const ExampleModule = struct {
    name: []const u8,
    file: []const u8,
    target: std.Target.Query,
    optimize: std.builtin.OptimizeMode,
};

/// The module of `examples/module_target.zig`: a target that no architecture of the proofs and no
/// host of the checks has, and a mode with no safety checks.
const machine_module: ExampleModule = .{
    .name = "module_target_machine",
    .file = "examples/module_target_machine.zig",
    .target = .{ .cpu_arch = .x86, .os_tag = .linux },
    .optimize = .ReleaseFast,
};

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

/// The examples of sapo's features.
pub const feature_examples = [_]CheckedExample{
    // The report must put a failed clause of a contract outside sapo's contract code, and a write
    // that modifies does not name at its Zig line.
    .{ .file = "examples/contract.zig", .proofs = 18, .failures = &.{
        "examples/contract.zig:39: note: [requires] the arguments meet the requires of the contract\n",
        "examples/contract.zig:111: note: [ensures] the result meets the ensures of the contract\n",
        "examples/contract.zig:188: note: [modifies] the code writes memory that modifies does not name\n",
        "examples/contract.zig:245: note: [modifies] the code writes memory that modifies does not name\n",
        "examples/contract.zig:187: note: [contract] the proof calls the function under its contract more than once; check one call in each proof\n",
    } },
    // The report names a failed loop invariant and a write outside .modifies at their Zig lines.
    // A second run gives a proof with loop contracts the result that the first run kept.
    .{ .file = "examples/loop_invariant.zig", .proofs = 7, .cached = ", from the cache\nsapo: proof_count_passes_reads_a_global: PROVED in ", .failures = &.{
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
    // The proofs build the module for their own architecture, in Debug, whatever target and mode
    // the build gives it (decision 48). The solver picks the count, so the check holds its place.
    .{ .file = "examples/module_target.zig", .module = machine_module, .proofs = 4, .failures = &.{
        "examples/module_target_machine.zig:18:18: note: [integer_overflow] integer overflow\n",
        "    in bytes_of_words at examples/module_target_machine.zig:18\n" ++
            "    in proof_bytes_of_words_overflows at examples/module_target.zig:30\n",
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
    // A proof that allocates reaches the builtins of zig.h for an address (decision 27). A copy
    // between two objects passes Zig's check of an overlap, and one inside an object fails it
    // (decision 28).
    .{ .file = "examples/memory.zig", .proofs = 7, .failures = &.{"examples/memory.zig:71:35: note: [memcpy_alias] @memcpy arguments alias\n"} },
    // A check of sapo.allocator and each of its inputs take the caller's line (decision 26).
    // A proof that never allocates reaches no assert of sapo.allocator, and proves (decision 38).
    .{ .file = "examples/allocator.zig", .proofs = 7, .failures = &.{
        "sapo: proof_empty_list_allocates_nothing: PROVED in ",
        "examples/allocator.zig:19:19: note: [cover] the second append can fail: SATISFIED\n",
        "examples/allocator.zig:29: note: [pointer_dereference] dereference failure: deallocated dynamic object in *t0\n",
        "examples/allocator.zig:38: note: [assert] free gives the length that alloc gave\n",
        "examples/allocator.zig:47: note: [precondition_instance] double free\n",
        "examples/allocator.zig:70: note: [leak] the proof ends with memory that it allocated and did not free\n",
        "    input bool = FALSE at examples/allocator.zig:56\n",
        "    input bool = TRUE at examples/allocator.zig:57\n",
    } },
    // A proof of std.unicode reads a table whose C literal holds a digit after an octal escape,
    // which CBMC misreads unless the driver writes the digit as an escape (design §7).
    .{ .file = "examples/std_unicode.zig", .proofs = 2, .failures = &.{"std/unicode.zig:1425:50: note: [index_out_of_bounds] index out of bounds\n"} },
    // An automatic proof of each public function of a module. The report names each skipped
    // function and the argument of each input, and the replay calls the proof of the set
    // (decision 31).
    .{
        .file = "examples/automatic.zig",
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
    // Contracts in a set: a failed ensures at the line of its function, with no call of sapo's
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
    // types in its path, and a skip of a shape that sapo does not read (decision 34).
    .{
        .file = "examples/generic.zig",
        .proofs = 6,
        .failed = 1,
        .failures = &.{
            "sapo: automatic_midpoint: skipped, since sapo reads no shape of argument 2\n",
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
    // The remainder of a float: sapo gives `fmodf`, `fmod`, `fmodq` and `__fmodh` an exact body,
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
        .proofs = 4,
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
    .{
        .file = "examples/type_methods.zig",
        .proofs = 6,
        .failed = 2,
        .failures = &.{
            "sapo: automatic_Counter_init: PROVED in ",
            "examples/type_methods_counters.zig:20: error: [type_invariant] Counter.add breaks the invariant of argument 1\n",
            "    input type_methods_counters.Counter = .{ .count = ",
            " at argument 2 of Counter.add\n    replay:",
            "    sapo.replay(counters_proofs.proof(\"Counter.add\"), &.{",
            "sapo: automatic_Counter_left: PROVED in ",
            "sapo: automatic_Window_init: PROVED in ",
            "sapo: automatic_Window_first: PROVED in ",
            "examples/type_methods_counters.zig:55: error: [type_invariant] Window.drop breaks the invariant of argument 1\n",
            "    input type_methods_counters.Window = sapo_any(\"",
        },
    },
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

/// The replay tests that `zig build examples` runs. Each replay must stop at the failure that its
/// proof found. A test runs with no build protocol, so its panic reaches stderr.
pub const replays = [_]struct { file: []const u8, test_name: []const u8, panic: []const u8, module: ?ExampleModule = null }{
    .{ .file = "examples/replay.zig", .test_name = "replay proof_midpoint_naive_overflows", .panic = "panic: integer overflow" },
    .{ .file = "examples/replay.zig", .test_name = "replay proof_value_is_not_seven", .panic = "panic: sapo.assert: the value is not 7" },
    .{ .file = "examples/replay.zig", .test_name = "replay proof_midpoint_below_high_fails", .panic = "panic: sapo.Contract: the result meets the ensures of the contract" },
    .{ .file = "examples/private.zig", .test_name = "replay proof_sum_narrow_overflows", .panic = "panic: integer overflow" },
    .{ .file = "examples/automatic.zig", .test_name = "replay automatic_average", .panic = "panic: integer overflow" },
    .{ .file = "examples/automatic_contracts.zig", .test_name = "replay automatic_last", .panic = "panic: sapo.Contract: the result meets the ensures of the contract" },
    .{ .file = "examples/sentinel.zig", .test_name = "replay automatic_copy_terminated", .panic = "panic: index out of bounds: index 4, len 4" },
    .{ .file = "examples/inputs.zig", .test_name = "replay proof_magnitude", .panic = "panic: integer overflow" },
    .{ .file = "examples/inputs.zig", .test_name = "replay proof_refund", .panic = "panic: integer overflow" },
    .{ .file = "examples/type_values.zig", .test_name = "replay automatic_narrow", .panic = "panic: sapo: narrow breaks the invariant of argument 1" },
    .{ .file = "examples/type_methods.zig", .test_name = "replay automatic_Counter_add", .panic = "panic: sapo: Counter.add breaks the invariant of argument 1" },
    .{ .file = "examples/generic.zig", .test_name = "replay automatic_last_u8", .panic = "panic: integer overflow" },
    .{ .file = "examples/aliases.zig", .test_name = "replay automatic_midpoint_u8", .panic = "panic: integer overflow" },
    .{ .file = "examples/floats.zig", .test_name = "replay proof_percent_byte", .panic = "panic: integer part of floating point value out of bounds" },
    .{ .file = "examples/remainder.zig", .test_name = "replay proof_wrap_degrees_below_turn", .panic = "panic: sapo.assert: the wrapped angle is less than 360" },
    .{ .file = "examples/composite.zig", .test_name = "replay proof_put_up_to_the_largest_body_runs", .panic = "panic: sapo.assert: a put of up to size_max bytes runs" },
    // The replay builds the module for the host, in Debug, so the overflow panics (decision 48).
    .{ .file = "examples/module_target.zig", .test_name = "replay proof_bytes_of_words_overflows", .panic = "panic: integer overflow", .module = machine_module },
};

/// The documents whose Zig blocks `tools/document_excerpts.zig` holds to the files they quote.
pub const excerpt_documents = [_][]const u8{ "README.md", "docs/guide.md" };

/// The files that the Zig blocks of `excerpt_documents` quote. A block must quote one of them as
/// it is, and each one must be quoted by a block.
pub const excerpt_sources = [_][]const u8{
    "examples/basic.zig",
    "examples/replay.zig",
    "examples/bounds.zig",
    "examples/ring_buffer.zig",
    "examples/private.zig",
    "examples/automatic.zig",
    "examples/automatic_bytes.zig",
    "examples/automatic_contracts.zig",
    "examples/sentinel.zig",
    "examples/sentinel_strings.zig",
    "examples/floats.zig",
    "examples/inputs.zig",
    "examples/remainder.zig",
    "examples/composite.zig",
    "examples/type_values_ranges.zig",
    "examples/type_methods.zig",
    "examples/type_methods_counters.zig",
    "examples/generic.zig",
    "examples/generic_items.zig",
    "examples/aliases_names.zig",
    "examples/contract.zig",
    "examples/loop_invariant.zig",
    "examples/loop_termination.zig",
    "examples/module_target.zig",
    "examples/private_stub.zig",
    "examples/coverage.zig",
    "examples/vacuous.zig",
    // The step of the README's Install, in a project that depends on sapo (decision 23).
    "tools/bundle_check/build.zig",
};
