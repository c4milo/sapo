//! The documents whose Zig blocks `tools/document_excerpts.zig` holds to the files they quote, and
//! those files. Only sapo's own `zig build test` reads them, through `checks.zig`.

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
    "examples/private_import.zig",
    "examples/automatic.zig",
    "examples/automatic_bytes.zig",
    "examples/automatic_contracts.zig",
    "examples/automatic_slices_headers.zig",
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
    "examples/long_input.zig",
    "examples/own_memset.zig",
    "examples/quantifier.zig",
    "examples/solvers.zig",
    "examples/module_target.zig",
    "examples/private_stub.zig",
    "examples/loop_by_path.zig",
    "examples/loop_by_path_records.zig",
    "examples/contract_by_path.zig",
    "examples/contract_by_path_messages.zig",
    "examples/std_contracts.zig",
    "examples/std_contracts_messages.zig",
    "examples/extern_stub.zig",
    "examples/vector.zig",
    "examples/formatting.zig",
    "examples/recursion.zig",
    "examples/object_bits.zig",
    "examples/enum_values.zig",
    "examples/undefined.zig",
    "examples/copies.zig",
    "examples/coverage.zig",
    "examples/vacuous.zig",
    // The step of the README's Install, in a project that depends on sapo (decision 23).
    "tools/bundle_check/build.zig",
};
