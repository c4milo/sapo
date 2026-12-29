# Sapo rules

Sapo is a bounded model checker for Zig 0.16, as Kani is for Rust. A proof is a Zig function that
takes its inputs from `sapo.any`. Sapo compiles it to C with Zig's own C backend, and CBMC checks
the proof for every value of those inputs, up to the bounds of its loops. Each Zig safety check
the proof reaches is a property: an overflow, an index out of bounds, an `unreachable`, a
`std.debug.assert`. Sapo reports a failed property at its Zig line and column, with the inputs
that fail it. Home: github.com/c4milo/sapo.

## What Sapo is

- **Stock Zig, stock CBMC.** Sapo patches no compiler. It reads the C that `zig build-obj
  -ofmt=c` writes, rewrites it, and runs CBMC on it (decision 1). A change that needs a patched
  Zig is out of scope until the owner rules otherwise.
- **Two parts.** `src/sapo.zig` is the library a proof imports: `any`, `assume`, `assert`,
  `cover` and the panic handler. `src/driver/` is the program that rewrites the C, runs CBMC and
  writes the report. The build in `build.zig` joins them, and `add_proofs` gives them to a
  dependent's build.
- **The C backend's text is an interface that Sapo does not own.** Each fact the driver reads from
  that text is in docs/design.md §3, with the Zig version it holds for. A Zig update checks each
  fact again, and a test pins each one.
- **Few dependencies.** The driver reads CBMC's JSON with stdx's json decoder (decision 17).
  pepegrillo is a lazy dependency that only Sapo's own `zig build test` fetches (decision 16). CBMC,
  Kissat and Z3 are programs that the driver runs, never Zig code that it links. They come from
  PATH, or from the bundle of the host, which `build.zig.zon` pins as a lazy dependency (decision
  23).

## Behaviour is part of the interface

- The report format is part of the interface. A failed property prints the way the Zig compiler
  prints an error, `path:line:column: error: [check] message`, and leaves out the column when it
  has none. A proof that `should_fail` prints `note` in place of `error`.
- Each run of CBMC has a memory limit, and the runs of every driver share a total through slots
  of memory (decisions 19 and 20). A new way to run a program keeps both bounds.
- The exit status is part of the interface: 0 when each proof gives the result it expects, 1 when
  one does not, and 2 when Sapo cannot run.
- A change that alters a verdict, a check name or the report is a breaking change. Mark the commit
  subject with `!`.

## Conventions

- Zig 0.16. Functions and variables are snake_case; types, and functions that return a type, are
  TitleCase.
- The public API follows TigerStyle first, then the idioms of Zig's standard library, as
  pepegrillo's `docs/api.md` sets out. A departure from both needs a numbered decision.
- **Use the standard term.** Before you name a thing, look up its term in the kernel, an RFC,
  PostgreSQL or nginx: `idle_timeout_ns`, and not `silence_ns`. Make up a word only when no term
  exists. The lint rule `standard-terms` refuses the words that it knows, and a review asks about
  each new name.
- Names spell words out. One-letter names only for loop indices. `_len` counts bytes.
- Functions stay at cognitive complexity 15 or less, `test` blocks included, scored by
  pepegrillo's scorer. Split the function; never raise the threshold.
- A hand-written file stays at or under 500 lines, its tests included, counted by pepegrillo's
  file-length rule. Split the file and name every piece after the file it came from.
- Every limit is a named constant with a doc comment, near the top of the file that uses it.
- Tests live in the file they test.
- Operational errors return error values. Assertions are for programmer error.
- Write prose in active voice with plain words, after Google's Technical Writing One and Two:
  short sentences with one idea each, terms defined before use, and no metaphors. Write it in
  ASD-STE100 Simplified Technical English too: descriptive sentences of 25 words or fewer and
  procedural ones of 20 or fewer, one topic in each sentence, simple tenses, one word for one
  meaning, no -ing form used as a noun or a modifier, and no noun cluster of more than three words.
- Every Markdown file is GitHub-flavored and renders on GitHub as written.

## Tests are proved by mutation

When you add or change a check, break it on purpose and confirm a test fails. Report each mutation
as `CAUGHT` or `NOT CAUGHT` in the commit body. A `NOT CAUGHT` is a missing test. A mutation that
does not compile counts as neither.

## Commits

- A Conventional Commit: `type(scope)!: description`. The type is one of `feat`, `fix`, `docs`,
  `test`, `refactor`, `perf`, `build`, `ci`, `chore`. The scopes are `library`, `driver`,
  `report`, `build` and `examples`.
- The description is imperative, starts with a lowercase letter, has no final period, and the
  subject line stays at or under 72 columns.
- One blank line after the subject. A body line stays at or under 100 columns, and the body stays
  at or under 4 paragraphs and 150 words. The body says why.
- No `Co-Authored-By` trailer, and no line that names an AI tool.
- Sign every commit. If the signer fails, stop and ask the owner.
- Stage by explicit path. `zig build test` passes before every commit.

## Layout

- `src/sapo.zig`: the library a proof imports. `sapo_replay.zig` replays a failure natively,
  `sapo_proofs.zig` writes the manifest and exports the proofs, `sapo_options.zig` refuses the options
  that a proof cannot have, `sapo_contract.zig` holds
  contracts, `sapo_contract_spec.zig` checks the spec of a contract, `sapo_contract_stub.zig` holds stubs and the stubs of private functions, `sapo_invariant.zig` holds loop invariants and their `.decreases`, `sapo_check.zig` names the C symbol of a
  check, `sapo_allocator.zig` holds `sapo.allocator`, `sapo_automatic.zig` makes the
  automatic proofs of a module's public functions, `sapo_automatic_walk.zig` finds those
  functions and the functions of the module's types that state a rule,
  `sapo_automatic_manifest.zig` writes their lines of the manifest and exports them,
  `sapo_automatic_generic.zig` makes the instances of each generic function in the walk,
  `sapo_automatic_instance.zig` plans and calls each instance from the shapes of its parameters,
  `sapo_automatic_contract.zig` finds the contract of each function of a set and refuses one that
  the set does not check, `sapo_automatic_value.zig` makes the arguments that hold slices,
  `sapo_type.zig` reads the `sapo_any` and the `sapo_invariant` of a type, and `sapo_composite.zig`
  makes the values of composite types and marks the shape of each one for the report, and its `fill`
  gives each element of a storage any value. `sapo_quantifier.zig` holds `sapo.forall` and
  `sapo.exists`. `sapo_std_contracts.zig` holds the contracts of functions of the standard library.
  `sapo_private.zig` holds `sapo.private`, which reads a declaration of an opened module by its
  path. `sapo_tables_empty.zig` is the file of the imports `sapo_shapes` and `sapo_refusals` of the
  library's tests.
- `src/sapo_refused_test.zig`: proof files that Sapo refuses at compile time. `zig build test`
  compiles each one and expects the error that `build.zig` names. `sapo_refused_test_private.zig`
  holds the files of `sapo.private`, which read the opened module of `examples/private_import/`,
  `sapo_refused_test_spec.zig` the files whose spec of a contract Sapo refuses, and
  `sapo_refused_test_options.zig` those whose options Sapo refuses.
- `src/root.zig`: the root of a proof build. It sets the panic handler, writes the manifest of the
  proofs, and exports each proof as `sapo_<name>`.
- `src/driver/`: the driver. `main.zig` runs the steps of a verify, `main_arguments.zig` reads the
  arguments and gives each run its options, `main_programs.zig` checks that each program the
  proofs need starts, `main_runs.zig` keeps up to `--jobs` runs of CBMC going at once within
  `--memory-total`, `main_prove.zig` runs CBMC on one proof at each object bits that it needs, then
  its coverage, `main_rewrite.zig` runs the steps that write the C that CBMC reads, and
  stops at a refusal, `manifest.zig` reads the proofs from the C,
  `manifest_invariants.zig` reads their loop invariants, `manifest_bytes.zig` reads the
  bytes of its text, `names.zig` says which proofs the names of the command line select and
  runs `sapo names`, which checks them, `refusals.zig` runs `sapo refusals`, which writes the
  instances that Zig refuses, `refusals_graph.zig` reads the module graph of each proof file and
  writes the arguments of each compile,
  `refusals_compile.zig` runs the compiles within the limits of a run, `open.zig` runs
  `sapo open`, which writes the copy of a module's folder that `sapo.private` reads,
  `open_text.zig` writes the accessor of each file of the copy and the index of the root file,
  `locate.zig` finds the Zig function of a C function, `locate_cut.zig` finds it for a name that the C cuts, `lines.zig` maps a C line to a Zig line,
  `checks.zig`, `assembly.zig` and `pointer_order.zig` rewrite statements, `stubs.zig` reads the stubs and writes their
  jumps, `by_path.zig` finds the function that a path names, `reached.zig` finds the functions that a proof reaches, `stubs_private.zig` checks the original of a stub of a private function, `stubs_extern.zig` gives each extern original of a stub a definition with its jump, `fills.zig` names the loops of Sapo's fills with a loop for `--unwindset`, `rewrite.zig` writes the C that CBMC reads, `rewrite_prelude.zig` gives the bodies of its prelude, `rewrite_memset.zig` puts the `memset` of a slice under an `if`, `rewrite_contract.zig` writes the dispatcher of each function under a contract, `rewrite_floats.zig` gives the conversions
  between integers and floats, the casts between float types and `tan` their bodies,
  `rewrite_nondet.zig` gives a body to each nondet function of an integer that the prelude does not
  define, and to each fill of a storage in one step, `rewrite_remainder.zig` gives `fmodf`, `fmod`, `fmodq` and `__fmodh` the exact remainder
  and the loop counts of `--unwindset`,
  `shapes.zig` runs `sapo shapes`, which
  writes the shapes of the generic functions of each set's module, `shapes_resolve.zig` finds the
  file of each set's module and the function that a declaration names, `shapes_read.zig` reads the parameters of its generic functions,
  `rewrite_writer.zig` holds the lines of the C that the rewrite writes, `undefined.zig` writes the C that
  follows one undefined byte (decision 58), `undefined_statement.zig` writes the part of each statement,
  `undefined_fill.zig` puts it into the loop of a `@memset` of items wider than a byte,
  `undefined_conditional.zig` finds the condition of a read in an arm, `undefined_place.zig` reads the
  places of a statement, `undefined_literal.zig` judges each constant, `undefined_types.zig` reads the
  structs, `memory_call.zig` reads a `memset`, a `memcpy` or a `memmove`, `own_exports.zig` gives an exported
  `memset` its own name (decision 68), `bit_casts.zig` writes each `@bitCast` of a vector of bools
  as Zig defines it (decision 70), `lanes.zig` writes out the lanes of a vector operation in a function
  whose loop has an invariant (decision 71), `copies.zig` puts a
  copy of each item before each copy of a slice (decision 65), `c_text_marks.zig` reads a line of the C without
  these pieces, `c_text_alignment.zig` leaves the alignment out of a declaration,
  `c_text.zig` reads functions and statements from the C, `loops.zig` finds a function's loops
  and the locals they write, `loops_counter.zig` finds the counter of a `for` loop (decision 72), `purity.zig` checks that `holds` and `.decreases` write only their own locals, `invariants.zig` makes the loop contracts,
  `invariants_symbols.zig` gives the symbol of each name in them,
  `invariants_decreases.zig` writes the expression of a `.decreases`, and
  `invariants_json.zig` writes them, `contract_check.zig` writes the C contract of a function,
  `contract_path.zig` finds the function of a contract that names it by a path, `llvm_ir_types.zig`
  compares the Zig types of the two,
  `preprocess.zig` writes the `gcc` that runs `zig cc` and reads the C of a proof with it,
  `literals.zig` writes each digit after an octal escape as an escape, which CBMC misreads,
  `cbmc_steps.zig` runs the steps of a proof within its limits, `cbmc.zig` runs CBMC and reads its
  JSON from the tree that `cbmc_json.zig` builds and reads, `cbmc_limits.zig` holds the limits of
  a run and the errors of a run past one, `cbmc_architecture.zig` names each architecture to
  CBMC, `cache.zig` keeps the result of each run of CBMC under its key, `cache_record.zig` writes
  and reads a kept result, `cbmc_trace.zig` reads the trace of a failure, `cbmc_contracts.zig`
  runs the steps of a proof with contracts,
  `cbmc_process.zig` stops a run at its time and memory limits, `under.zig` starts each program so
  that it ends with the driver on Linux, `running.zig` stops the programs when a signal stops the
  driver on macOS, `parents.zig` stops the driver when its `zig build` ends (decision 75),
  `memory.zig` reads the memory of a run and the parent of a process, `memory_slots.zig` locks the slots of memory that every driver shares, `coverage.zig`
  runs CBMC's mode of coverage on a proof, `report_coverage.zig` writes the lines that a proof
  reaches and the LCOV file, `report.zig` writes the report, `report_check.zig` says which checks it
  writes and what it says of each one, `report_calls.zig` gives the calls that led to a failure,
  `report_sarif.zig` makes the results of the SARIF file (decision 61), `report_sarif_place.zig` gives
  the place of each one, `sarif_rules.zig` holds the rule of each check name, `sarif.zig` writes the
  file, `output_file.zig` writes the LCOV and the SARIF file, `report_inputs.zig` writes the inputs
  of a failure, `report_composite.zig` writes each composite input as a Zig value,
  `report_values.zig` gives the text of the value of each input in its own type,
  `report_verdict.zig` gives each proof its verdict, `report_reach.zig` writes each
  reach check that no input reaches, `report_place.zig` gives the place of each failed check, and
  `replay.zig` writes the test that replays a failure.
- `examples/`: proofs that show each feature. `examples/contract.zig` shows stubs and
  contracts, `examples/loop_invariant.zig` shows loop invariants, `examples/private.zig` shows
  proofs of private functions in `pub const proofs`, `examples/private_stub.zig` shows a stub of a
  private function of another file, with the module `examples/private_stub_lines.zig`, `examples/architecture.zig` shows a proof
  whose result depends on the architecture, `examples/memory.zig` shows proofs over an
  allocator of `std`, `examples/own_memset.zig` shows a module that exports its own `memset`,
  `examples/allocator.zig` shows proofs over `sapo.allocator`,
  `examples/report_text.zig` shows a long name and a message with bytes that are no text,
  `examples/coverage.zig` shows line coverage, `examples/std_unicode.zig` shows proofs of
  `std`, `examples/automatic.zig` shows automatic proofs of `examples/automatic_bytes.zig`,
  `examples/type_values.zig` shows the types of `examples/type_values_ranges.zig`, which state
  how Sapo makes their values, `examples/type_methods.zig` shows automatic proofs of the
  methods of the types of `examples/type_methods_counters.zig`, `examples/generic.zig` shows
  automatic proofs of the generic functions of `examples/generic_items.zig`,
  `examples/vacuous.zig` shows vacuous proofs, with the module `examples/vacuous_levels.zig`,
  `examples/automatic_contracts.zig` shows contracts in a set, with the module
  `examples/automatic_contracts_buffers.zig`, `examples/sentinel.zig` shows pointers with a
  sentinel, with the module `examples/sentinel_strings.zig`, `examples/aliases.zig` shows
  functions that a module names through declarations, with the modules
  `examples/aliases_names.zig` and `examples/aliases_parts.zig`, `examples/floats.zig` shows
  conversions between integers and floats, and float inputs in the report,
  `examples/inputs.zig` shows integer inputs in their own type in the report,
  `examples/remainder.zig` shows `@rem` of a float with its exact value,
  `examples/composite.zig` shows composite inputs as Zig values in the report,
  `examples/composite_kinds.zig` shows an input of each composite kind,
  `examples/loop_termination.zig` shows loops that end, by `.decreases`,
  `examples/long_input.zig` shows a reader of packets of up to 10,000 bytes, filled in one step,
  `examples/loop_by_path.zig` shows loop invariants of generic and private functions, with the module
  `examples/loop_by_path_records.zig`,
  `examples/contract_by_path.zig` shows a contract of a private and generic function, with the module
  `examples/contract_by_path_messages.zig`,
  `examples/std_contracts.zig` shows a parser of C strings proved with Sapo's contract of the search for
  a byte, with the module `examples/std_contracts_messages.zig`,
  `examples/module_target.zig` shows proofs of the module `examples/module_target_machine.zig`,
  which the build makes for another target, in another mode, and `examples/module_graph.zig`
  shows a failure in `examples/module_graph/digits.zig`, a module that its import
  `examples/module_graph_checksum.zig` imports, `examples/private_import.zig` reads the
  private declarations of the module `examples/private_import/` with `sapo.private`, and
  `examples/bit_cast.zig` shows a fast scan that casts a vector of bools to an integer,
  `examples/vector_invariant.zig` shows a fast search in a loop with an invariant, in a reader of pairs of
  strings, `examples/for_invariant.zig` shows the invariant of a `for` loop, in a writer of quoted text,
  `examples/message_lists.zig` parses a message with two lists, with an invariant for each list,
  `examples/second_walk.zig` walks a message again that a first walk checked, with ghost state,
  `examples/split_reads.zig` proves a scanner for each way that the reads of a socket split a stream,
  `examples/round_trip.zig` holds the writer and the reader of a message to each other,
  `examples/pointer_moves.zig` writes through a slice that moves on one of two paths (decision 74),
  `examples/extern_stub.zig` shows a stub of an extern C function, `examples/vector.zig` shows a
  scan on `@Vector` of 128 bytes with an `.unwind` of 17, `examples/formatting.zig` shows a
  line that `std.Io.Writer` formats, with `.paths`, and `examples/recursion.zig` shows the contract
  of a recursive function, with `decreases`, and `examples/object_bits.zig` shows a proof that runs
  again at more object bits. `examples/quantifier.zig` states facts about each item of a slice, with
  `sapo.forall`, `sapo.exists` and one free index. `examples/solvers.zig` shows a proof under Z3,
  and holds each solver to the overflow of each integer width (decision 60).
  `zig build examples` runs them for x86-64 and for aarch64, and each must give the result it expects. It also runs
  each replay test that `build.zig` names, which must stop with the panic that it names.
- The examples of common tasks: `bounds.zig`, `align.zig`, `parse_integer.zig`, `varint.zig`,
  `binary_search.zig`, `ring_buffer.zig`, `constant_time.zig` and `state_machine.zig` in
  `examples/`. Each holds a function, a slip in it, a proof of the function and a proof with
  `should_fail` that finds the slip. `task_examples` in `build/checks.zig` names the line of each
  failure and the count of each file's proofs, so a change to an example's lines changes that table.
  The README's table lists them.
- Each Zig block of the README and of `docs/guide.md` quotes a file as it is: a run of its lines,
  less one indent. `tools/document_excerpts.zig` is the test that holds each block to a file that
  `build/checks.zig` names, and each file there to a block. A block that no file can hold follows
  the comment `<!-- not an excerpt: <reason> -->`, and the test pins the count of these blocks.
- `build/checks.zig`: the tables of Sapo's own checks, which only Sapo's own build reads: the
  report lines of each example, the panic of each replay test, and the documents and the files
  that their Zig blocks quote. `build/checks_refused.zig` holds the error of each refused proof
  file, `build/checks_replays.zig` the replay tests of the examples, and `build/checks_excerpts.zig`
  the documents and the files that their Zig blocks quote.
- `build/open.zig`: the step `sapo open` of each import of `.private_imports`, and the root file
  of the opened copy, which the copy of `build/imports.zig` takes (decision 51).
- `build/tables.zig`: the steps that write the tables of the automatic sets, which Sapo's module
  imports: `sapo shapes` and `sapo refusals`, the arguments that each run of `add_proofs`
  gives them, and the copy of each table at a path that its bytes decide.
- `build/names.zig`: the step `sapo names`, which each run of `add_proofs` of a build gives its C
  when `zig build` takes arguments after `--` (decision 37). `build/programs.zig`: where the build
  takes CBMC, Kissat and Z3 from (decision 23). `build/imports.zig`: the copies of the modules of
  `.imports`, with no target and no mode, which the proofs and the replay tests build (decision 48),
  and the root file of each module of their graph, which the driver indexes (decision 50).
- `build/parent_watch.zig`: the step that ends the build runner when its `zig` ended, which each run of
  `add_proofs` depends on (decision 75).
- `build/many_proofs.zig`: the check of three proof files that `zig build test` writes: one of
  550 proofs, one of 1000 stubs, and one of 600 public declarations. Each must compile and give
  the manifest lines of its last proofs.
- `tools/cognitive_complexity.zig`: the entry point of pepegrillo's complexity scorer.
  `tools/file_length.zig` configures pepegrillo's file-length rule.
- `tools/cbmc_bundle.sh` builds the bundle of CBMC, Kissat and Z3 for the machine that runs it
  (decisions 23, 60, 64, 66, 69 and 74), and gives CBMC the changes of `tools/cbmc_9161.patch`,
  `tools/cbmc_9164.patch`, `tools/cbmc_moved_pointer.patch` and `tools/cbmc_struct_cast.patch`.
  `.github/workflows/bundle.yml` runs it on two Linux machines and puts each bundle on a release.
  `tools/install_zig.sh`, a copy of stdx's, installs Zig on those machines.
  `tools/bundle_check.sh` runs the proofs of `tools/bundle_check/`, a project that depends on Sapo,
  to check where its build takes CBMC from. Its `build.zig` holds the step of the README's Install,
  which the README quotes. `.github/workflows/bundle_check.yml` runs it on the two Linux
  machines. `.github/workflows/examples.yml` runs `zig build test examples` there too.
- `README.md`: what Sapo is, a first proof, the install, and what a proof covers and trusts.
  `docs/guide.md`: each feature in detail, and the reference of the library and its options. A
  new feature takes a section in the guide and a row in the README's table of features.
- `REVIEW.md`: who reviews a pull request, and what stops a merge. Read it before you review one or ask
  for a review.
- `docs/design.md`: how Sapo works, and the facts of the C backend it reads.
- `docs/decisions.md`: numbered decisions, each with the alternatives it beat. An entry marked
  **owner** waits on a ruling.

## Commands

- Build: `zig build` installs the driver, `zig-out/bin/sapo`.
- Test: `zig build test` runs the lint, the unit tests, the test of the documents' Zig blocks, the
  check of `build/many_proofs.zig` and `zig fmt --check`.
- Lint: `zig build lint` scores the cognitive complexity of each function, counts the lines
  of each file, and refuses made-up words in names.
- Examples: `zig build examples` runs the proofs of `examples/` under CBMC, for each
  architecture. It takes `cbmc`, `kissat` and `z3` from PATH, or all three from the bundle when PATH
  holds no `cbmc`. It takes a solver that PATH does not hold from the bundle too. It needs no gcc:
  the `zig cc` of the build reads the C (decision 25). CBMC 6.11.0 is the version Sapo was written
  against. The workflow `examples` runs `zig build test examples` on each push to main and each pull
  request, on x86-64 Linux and arm64 Linux, with the bundle of the host and a gcc that fails first
  on PATH. No workflow runs on macOS (decision 23 as amended on 2026-12-23), so run the step on a Mac
  before a release.
- Format: `zig fmt build.zig src examples tools`.
- Bundle: `tools/cbmc_bundle.sh <work-dir> <output-dir>` builds the bundle for this machine. It
  needs git, cmake, ninja, make, patch, flex, bison 3, python3 and xz, and zig on Linux. To make a
  release, start the workflow `bundle` with the tag
  `bundle-cbmc-<version>-<changes>-kissat-<version>-z3-<version>`, where the changes are `sapo3`,
  the value of `cbmc_changes` in the script. Then pin each bundle in `build.zig.zon` with the hash
  that `zig fetch <archive>` prints. The workflow builds the two Linux bundles. When it ends, build
  the bundle of arm64 macOS on a Mac, with bison 3, flex and ninja from Homebrew on PATH. Run `zig
  build test examples` with the programs of the archive first on PATH. Then add the archive with
  `gh release upload <tag> <archive>`. The workflow refuses a tag whose release holds a file, so a new
  bundle needs a new tag.
- Bundle check: `tools/bundle_check.sh` runs the proofs of `tools/bundle_check/` with a failing
  `cbmc` on PATH, which the build must take, and with no `cbmc`, `kissat` or `z3` on PATH, where the
  build must fetch the bundle of the host. With a `cbmc` alone on PATH, the build must take that
  one, and Kissat and Z3 from the bundle. Then `zig build verify -- kissat` must prove one proof,
  and `zig build verify -- no_such` must stop at `sapo names`. A `cbmc` that sleeps must end when the
  script ends the `zig` of its build. PATH holds no zig, and a gcc that
  fails comes first on it, so no run may need either. It needs the network the first time. A
  copy of the project then names Sapo with the README's entry of `build.zig.zon`, and Zig must
  read it as a lazy package that it does not have. The workflow `bundle check` runs it on each
  push to main and each pull request, on x86-64 Linux and arm64 Linux.
