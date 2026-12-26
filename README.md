# Sapo

Sapo proves properties of Zig 0.16 code for every input, up to the bounds of its loops. It is a
bounded model checker for Zig, as [Kani](https://model-checking.github.io/kani/) is for Rust. A test
runs the inputs that you write, and a fuzzer runs the inputs that it finds. Sapo checks all the
inputs at once. It compiles a proof to C with Zig's C backend, and
[CBMC](https://github.com/diffblue/cbmc), the C Bounded Model Checker, turns the C into a formula
for a SAT solver. When a check can fail, Sapo prints the Zig line and the inputs that make it fail.

Each Zig safety check that a proof reaches is a property: a statement that CBMC proves for every
input, or refutes with one input. An integer overflow, an index out of bounds, a null unwrap, an
`unreachable` and a `std.debug.assert` are each a property, and so is each `sapo.assert`. A proof
needs no assertion to find a crash.

The latest release is [v0.2.1](https://github.com/c4milo/sapo/releases/tag/v0.2.1). This README
describes main, which can hold features that came after it. Sapo needs Zig 0.16.0 and CBMC, and was
written against CBMC 6.11.0. A commit that changes a verdict, a check name or the report marks its
subject with `!`.

> [!WARNING]
> v0.1.0 and v0.2.0 can report PROVED for a false property. It takes a slice that moves on one of two paths, and
> then a write through it, as [`examples/pointer_moves.zig`](examples/pointer_moves.zig) shows. Take v0.2.1 or
> later, and run each proof again.

- [A first proof](#a-first-proof)
- [Install](#install)
- [Write a proof](#write-a-proof)
- [Proofs of common tasks](#proofs-of-common-tasks)
- [Read the report](#read-the-report)
- [More features](#more-features)
- [What a proof does not cover](#what-a-proof-does-not-cover)
- [Trusted base](#trusted-base)
- [Sapo, proof assistants and TLA+](#sapo-proof-assistants-and-tla)
- [How Sapo works](#how-sapo-works)

## A first proof

A proof is a public function whose name starts with `proof_`. It takes no argument, returns
`void`, and takes its inputs from `sapo.any`:

```zig
const sapo = @import("sapo");

fn midpoint_naive(low: u32, high: u32) u32 {
    return (low + high) / 2;
}

pub fn proof_midpoint_naive_overflows() void {
    _ = midpoint_naive(sapo.any(u32), sapo.any(u32));
}
```

`zig build verify`, the step that [Install](#install) adds, proves it and prints:

```text
sapo: proof_midpoint_naive_overflows: FAILED in 0.21 s, 1 check, 35 MiB
examples/replay.zig:8:17: error: [integer_overflow] integer overflow
    input u32 (2 values) = 2147483648, 2147483649 at examples/replay.zig:12
    in midpoint_naive at examples/replay.zig:8
    in proof_midpoint_naive_overflows at examples/replay.zig:12
    replay: add this test to the proof file, and run it with zig test:
test "replay proof_midpoint_naive_overflows" {
    sapo.replay(proof_midpoint_naive_overflows, &.{ 0x80000000, 0x80000001 });
}
```

The report names the check, `integer_overflow`, and its line. It gives the two inputs, the calls
that reach the check, and a test that runs the failure again. The run exits with status 1.
[`examples/replay.zig`](examples/replay.zig) keeps this proof with `.should_fail = true`, so that
`zig build examples` expects the failure.

The fix computes the midpoint from the distance between the two ends. Its precondition is a
`std.debug.assert`:

```zig
fn midpoint(low: u32, high: u32) u32 {
    std.debug.assert(low <= high);
    return low + (high - low) / 2;
}
```

The proof keeps only the inputs that meet the precondition, and states the result:

```zig
pub fn proof_midpoint_stays_between() void {
    const low = sapo.any(u32);
    const high = sapo.any(u32);
    sapo.assume(low <= high);
    const middle = midpoint(low, high);
    sapo.assert(low <= middle and middle <= high, "the midpoint is between its ends");
}
```

```text
sapo: proof_midpoint_stays_between: PROVED in 0.22 s, 4 checks, 37 MiB
```

PROVED means that no pair of inputs that meets the `assume` makes a check fail: not an overflow,
not the `std.debug.assert` in `midpoint`, and not the `sapo.assert`. Both proofs are in
[`examples/basic.zig`](examples/basic.zig), with a third that leaves out the `sapo.assume` and
fails at the `std.debug.assert`.

## Install

1. Make sure that the build can run CBMC:

   - On x86-64 Linux, arm64 Linux and arm64 macOS, Sapo's build fetches CBMC 6.11.0, Kissat
     4.0.4 and Z3 5.5.0 the first time that it proves, when `PATH` holds no `cbmc`. The Linux
     programs need glibc 2.28 or newer, and the macOS programs need macOS 13.3 or newer.
   - On another machine, install CBMC from [its releases](https://github.com/diffblue/cbmc/releases)
     or from your package manager, and put `cbmc` on `PATH`. A proof that chooses
     `.solver = .kissat` also needs [Kissat](https://github.com/arminbiere/kissat) on `PATH`, and
     one that chooses `.solver = .z3` needs [Z3](https://github.com/Z3Prover/z3).
   - A `cbmc` on `PATH` comes first. `cbmc --version` prints its version: Sapo was written against
     6.11.0. When `PATH` holds no `kissat` or no `z3`, the build still fetches the bundle for it.
   - Sapo reads the C with the `zig cc` of your build, so it needs no other C compiler.
2. Add Sapo to `build.zig.zon`:

   ```sh
   zig fetch --save=sapo git+https://github.com/c4milo/sapo#v0.2.1
   ```

   The command writes the commit of the tag `v0.2.1`. To take a feature that came after it, name a
   commit of main in place of the tag. Then add `.lazy = true` to the entry that the command wrote,
   so that Zig fetches Sapo only for a build that asks for it:

   <!-- not an excerpt: zig fetch writes the commit and the hash of this entry -->
   ```zig
   .sapo = .{
       .url = "git+https://github.com/c4milo/sapo#<commit>",
       .hash = "<the hash that zig fetch wrote>",
       .lazy = true,
   },
   ```

3. Add a step to `build.zig`. Here `src/codec_proofs.zig` holds the proofs, and it imports the
   module `codec`, which the build makes with its target and its mode:

   ```zig
   pub fn build(b: *std.Build) void {
       const target = b.standardTargetOptions(.{});
       const optimize = b.standardOptimizeOption(.{});
       const codec = b.addModule("codec", .{
           .root_source_file = b.path("src/codec.zig"),
           .target = target,
           .optimize = optimize,
       });
       add_verify_step(b, codec);
   }

   /// `zig build verify`: the proofs of `src/codec_proofs.zig`, and the replay tests in that file.
   fn add_verify_step(b: *std.Build, codec: *std.Build.Module) void {
       const verify = b.step("verify", "Prove the Sapo proofs");
       // Until Zig has fetched Sapo, each call gives null: Zig fetches it and runs `build` again.
       const sapo = b.lazyImport(@This(), "sapo") orelse return;
       const dependency = b.lazyDependency("sapo", .{}) orelse return;
       // The proofs build `codec` for the architecture that CBMC models, and the replay tests build
       // it for the host. Both build it in Debug, whatever target and mode it names (decision 48).
       const proofs: sapo.ProofOptions = .{
           .root_source_file = b.path("src/codec_proofs.zig"),
           .imports = &.{.{ .name = "codec", .module = codec }},
       };
       verify.dependOn(&sapo.add_proofs(b, dependency, proofs).step);
       verify.dependOn(&sapo.add_replays(b, dependency, proofs).step);
   }
   ```

   Call `add_verify_step` from `build` after each other step, because the step returns early until
   Zig has fetched Sapo. Each build that calls the step asks for Sapo, whatever step it runs.
   Where `PATH` holds no `cbmc`, it also asks for the CBMC bundle. To fetch them only for the
   proofs, call `add_verify_step` only when an option of your build asks for it.

4. Run `zig build verify`. It fails when a proof does not give the result it expects.
   `zig build verify -- parse` proves only the proofs whose names hold `parse`, and
   `zig build verify -- wire_proofs` only the proofs of `wire_proofs.zig`.

## Write a proof

- A proof takes its inputs from `sapo.any(T)`, which gives any value of `T`, and from
  `sapo.any_slice(T, storage)`, which gives a slice of `storage` of any length.
- `sapo.assume(condition)` keeps only the inputs for which `condition` holds. Use it for the
  precondition of the code under proof.
- `sapo.assert(condition, "message")` is a property with its own message.
- A loop over an input of any length needs a bound. Give `any_slice` storage of a fixed length,
  and set `.unwind` to the most passes of a loop of the code under proof, plus one. A loop over
  each byte of the input takes the length plus one. A loop that can run more passes fails at
  `[unwind]`. The fill of the storage does not count.
- The options of a proof are a public declaration named `<proof>_options`, of type
  `sapo.Options`, beside the proof. A proof that keeps each default needs no such declaration.

A proof can pass with nothing checked: an `assume` that no input meets removes every input. Sapo
puts a reach check before each `sapo.assert`, so such a proof fails as
[`VACUOUS`](docs/guide.md#vacuous-proofs). A reach check shows only that some input reaches the
assert. To state which inputs the proof must reach, use `sapo.cover(condition, "message")`. The
report says SATISFIED when an input reaches the cover with `condition` true, or UNSATISFIABLE when
none does. A cover does not change the verdict, so read its line. Each example below has at least
one cover.

## Proofs of common tasks

Each example below holds a function as it should be, a slip that programmers often make in it, a
proof that the function is correct, and a proof with `.should_fail` that finds the slip.
`zig build examples` proves them all.

| Task | What goes wrong | How the proof works | Example |
| --- | --- | --- | --- |
| Check an offset and a length from untrusted input | `offset + len <= total` overflows, or it wraps and accepts a range past the end | Compare the check with a reference in a wider type | [`bounds.zig`](examples/bounds.zig) |
| Compute the size of a table before it reserves memory | `header + count * size` wraps to a small number | Compare the total with a total in a wider type | [`bounds.zig`](examples/bounds.zig) |
| Align an address or an offset | `address + alignment - 1` overflows near the top of the address space | Assert each property that a caller relies on | [`align.zig`](examples/align.zig) |
| Make an enum of a byte from outside the program | `@enumFromInt` of a number that no value has, or a cast of the bytes to a struct with an enum | Try each byte; Sapo puts back the checks that Zig's C leaves out | [`enum_values.zig`](examples/enum_values.zig) |
| Parse a decimal number from text | A parser that wraps accepts "65536" as 0 | Compare with a reference in a wider type, and format each value, then parse it back | [`parse_integer.zig`](examples/parse_integer.zig) |
| Encode and decode a varint (LEB128) | A lenient decoder accepts two forms of one value | Decode any bytes, encode the value again, and require the same bytes | [`varint.zig`](examples/varint.zig) |
| Search sorted values | An off-by-one misses a value, or the loop does not end | Compare with a linear scan; `[unwind]` finds a loop that does not end | [`binary_search.zig`](examples/binary_search.zig) |
| Queue items in a ring buffer | A push to a full ring writes over the oldest item | Run any sequence of operations on the ring and on a simple model | [`ring_buffer.zig`](examples/ring_buffer.zig) |
| Compare two secrets in constant time | `=` in place of `\|=` compares the last byte alone | Compare with `std.mem.eql`; Sapo proves the answer, not the time | [`constant_time.zig`](examples/constant_time.zig) |
| Read lists with counts from an untrusted message | A null has the length -1, which is no count of bytes | An invariant for each list states a fact about one item, whose index takes any value | [`message_lists.zig`](examples/message_lists.zig) |
| Walk a message again after a check of its lengths | The second walk takes a message that no check took, and reads past its end | Ghost state holds, for each position, whether the rest is valid; a second proof shows that each message has such a state | [`second_walk.zig`](examples/second_walk.zig) |
| Walk a list of strings again after a check | Each walk searches for the end of a string, and the second one takes a message that no check took | Ghost state holds the result of each search, so two searches from one position agree; one proof compares it with the search of `std.mem` | [`string_pairs.zig`](examples/string_pairs.zig) |
| Join the parts of a message that the reads of a socket split | A scanner takes each read as whole messages, and loses the part at its end | Start one call from any state that fits the stream, and require the message of the stream and a state that fits again | [`split_reads.zig`](examples/split_reads.zig) |
| Write a message that another program reads | A text with a zero inside ends early in the reader, or a null reads back as an empty value | Write any value, read it back, and require the same value and the same end; one proof for each kind of field, and one for the order of the fields | [`round_trip.zig`](examples/round_trip.zig) |
| Run the state machine of a protocol | A state accepts a message too early, so a peer skips the handshake | Feed any sequence of events, and keep ghost state beside the machine | [`state_machine.zig`](examples/state_machine.zig) |

The [guide](docs/guide.md#patterns-of-proofs) shows the patterns of these proofs: a reference, a
model, a round trip, one form for each value, and ghost state.

## Read the report

Each proof gives one line with its verdict, its time, the count of checks that the proof reaches,
and the most memory that CBMC held. Each failed check follows it, as
`path:line:column: error: [check] message`, with the inputs and the calls that reach the check. A
proof with `.should_fail` prints `note` in place of `error`. A line ends with `, from the cache`
when CBMC did not run, and the [cache](docs/guide.md#the-cache-of-results) gave the result. A line
ends with `, at 12 object bits` when the proof ran out of
[objects](docs/guide.md#object-bits) at 10 bits and Sapo ran it again.

| Verdict | Meaning |
| --- | --- |
| `PROVED` | No input makes a check fail. |
| `FAILED` | An input makes a check fail. CBMC may leave other checks undecided, each marked `(not decided)`. The report leaves out an undecided check at the line of a check that fails. |
| `FAILED, as should_fail expects` | The proof sets `.should_fail`, and an input makes a check fail. |
| `PROVED, but should_fail expects a failure` | The proof sets `.should_fail`, and no input makes a check fail. |
| `VACUOUS` | No input makes a check fail, but no input reaches a `sapo.assert` of the proof, or the call of an automatic proof. Each such assert or call gives a line `[reach]`. |
| `NOT DECIDED` | CBMC passed its time or memory limit, Sapo could not read its result, or CBMC decided no check that fails and left one undecided. |

| Exit status | Meaning |
| --- | --- |
| 0 | Each proof gives the result it expects. |
| 1 | A proof does not give the result it expects. |
| 2 | Sapo cannot run. An argument, the C of the proofs, a refused stub, a `holds` that writes memory, or a program that does not start stops it. The report says how to install the program. |

The guide lists each [check name](docs/guide.md#check-names). When a proof fails, its report ends
with a test. The test runs the failure again in a native build, where a debugger can stop at Zig's
own panic. The guide tells how to [replay a failure](docs/guide.md#replay-a-failure).

## More features

Each feature has a section in the [guide](docs/guide.md). The table names the first release that
holds it. A feature that the table marks `main` is in no release yet: to use it, name a commit of
main in step 2 of [Install](#install).

| Feature | What it does | Release |
| --- | --- | --- |
| [Proofs of private functions](docs/guide.md#proofs-of-private-functions) | Proves a private function, from `pub const proofs` in its file. | v0.1.0 |
| [Stubs and contracts](docs/guide.md#stubs-and-contracts) | Replaces a function in one proof, or checks a contract once and uses it in place of the function. | v0.1.0 |
| [Loop invariants](docs/guide.md#loop-invariants) | Proves a loop for every count of passes, with no `.unwind`. | v0.1.0 |
| [`sapo.allocator`](docs/guide.md#other-patterns) | Gives code an allocator whose each allocation can fail, and finds a leak, a double free and a read after a free. | v0.2.0 |
| [Automatic proofs](docs/guide.md#automatic-proofs) | Proves each public function of a module from one declaration. | v0.2.0 |
| [Line coverage](docs/guide.md#line-coverage) | Reports each line that no input reaches. | v0.2.0 |
| [Alerts on GitHub](docs/guide.md#alerts-on-github) | Writes what fails the build to a SARIF file, which GitHub shows as alerts. | v0.2.0 |
| [Types that state their values](docs/guide.md#types-that-state-their-values) | Lets a type state the rule of its values, and make them, for `sapo.any` and for automatic proofs. | v0.2.0 |
| [Methods of a type](docs/guide.md#methods-of-a-type) | Proves each method of each enum of a module, and of each other type that states a rule, from the set of the module. | v0.2.0 |
| [Generic functions](docs/guide.md#generic-functions) | Proves each generic function of a module for each type of a list, and skips each instance that Zig refuses. | v0.2.0 |
| [Functions named through declarations](docs/guide.md#functions-named-through-declarations) | Proves a generic function that a module names with `pub const`, from its own file or from another. | v0.2.0 |
| [The cache of results](docs/guide.md#the-cache-of-results) | Gives a proof the result of its last run of CBMC, while its C and CBMC's arguments do not change. | v0.2.0 |
| [Proofs by name](docs/guide.md#proofs-by-name) | Proves only the proofs whose names, or whose files' names, hold a part that `zig build verify -- <part>` gives. | v0.2.0 |
| [Vacuous proofs](docs/guide.md#vacuous-proofs) | Fails a proof when no input reaches one of its asserts, or the call of an automatic proof. | v0.2.0 |
| [Contracts in a set](docs/guide.md#contracts-in-a-set) | Proves a function of an automatic set under its contract, so that a function with a precondition takes a proof. | v0.2.0 |
| [Pointers with a sentinel](docs/guide.md#pointers-with-a-sentinel) | Gives an automatic proof and a hand proof a C string, or another `[:s]T` or `[*:s]T`. | v0.2.0 |
| [Floats](docs/guide.md#floats) | Proves the conversions between integers and floats, the casts between float types, and `@rem` of a float with its exact value. The report gives the value of each float input. | v0.2.0 |
| [Inputs of a failure](docs/guide.md#inputs-of-a-failure) | Gives each input of a failure in its own type, as `input i32 = -1 (0xffffffff)`, with the bits of its width. | v0.2.0 |
| [Composite inputs](docs/guide.md#composite-inputs) | Gives an input of a struct, an array, a slice, an optional, an error union, an enum or a union as one Zig value, as `.{ .x = -5, .y = 7 }` or `"GET"`. | v0.2.0 |
| [Loop termination](docs/guide.md#loop-termination) | Proves that a loop ends, from a value that each pass lowers: an unsigned integer, or a tuple of them. | v0.2.0 |
| [Modules with a target](docs/guide.md#modules-with-a-target) | Proves a module that the build makes with its own target and mode, for the architecture of the proofs, in Debug. | v0.2.0 |
| [Stubs of private functions](docs/guide.md#stubs-of-private-functions) | Replaces a private function of another file in one proof, which names the function by its path. | v0.2.0 |
| [Private declarations of a module](docs/guide.md#private-declarations-of-a-module) | Lets a proof file call a private function, or read a constant, a type or a method, of any file of a module, by its path. | v0.2.0 |
| [Stubs of extern functions](docs/guide.md#stubs-of-extern-functions) | Gives an `extern` C function the body of a stub in one proof, so that a proof can call a C library that it does not build. | v0.2.0 |
| [Vectors](docs/guide.md#vectors) | Runs each fill of an input in full, so `.unwind` bounds only the loops of the code: a scan of 128 bytes on `@Vector` proves in about 2 s. | v0.2.0 |
| [Long inputs](docs/guide.md#long-inputs) | Gives a slice of integers any values in one step, so a reader of packets of up to 10,000 bytes proves in about 9 s. | v0.2.0 |
| [Facts about each item](docs/guide.md#facts-about-each-item) | States a fact about each item of a slice, or about some item, with `sapo.forall` and `sapo.exists`. | v0.2.0 |
| [Text that a writer formats](docs/guide.md#text-that-a-writer-formats) | Checks each path of a proof apart with `.paths`, so a proof of `Writer.print` fits in memory. | v0.2.0 |
| [Recursive functions](docs/guide.md#recursive-functions) | Proves the contract of a recursive function at one level: each inner call takes the contract's stub, and `decreases` proves that the recursion ends. | v0.2.0 |
| [Loop invariants of a `for`](docs/guide.md#loop-invariants-of-a-for) | Gives the invariant of a `for` loop the passes that the loop finished, as `sapo.passes`. | v0.2.1 |
| [Fields in `.modifies`](docs/guide.md#fields-in-modifies) | Names the field that a loop writes, as `records.at`, so that an iterator keeps the message that it reads. | v0.2.1 |
| [Loop invariants by path](docs/guide.md#loop-invariants-by-path) | Gives a loop invariant to a generic function, or to a private function of another file, by its path. | v0.2.0 |
| [Contracts by path](docs/guide.md#contracts-by-path) | Checks the contract of a generic function, or of a private function of another file, by its path, and uses it in place of the function. | v0.2.0 |
| [The search for a byte](docs/guide.md#the-search-for-a-byte) | Checks a contract of the search of `std.mem` for one byte, and uses it in a parser in place of the search. | v0.2.0 |
| [Object bits](docs/guide.md#object-bits) | Starts a proof with a contract or loop invariants at 10 object bits, and runs it again at 12 and then 16 when it runs out of objects. | v0.2.0 |
| [Copies of a free length](docs/guide.md#copies-of-a-free-length) | Copies the items of each `@memcpy` and `@memmove` whose length an input decides one by one, up to `.copy_len_max`, so that a proof of a parser or a buffer fits in memory. | v0.2.0 |
| [Reads of undefined memory](docs/guide.md#reads-of-undefined-memory) | Fails a read of a byte that `undefined` wrote, through copies, returns and arguments, with `.undefined_reads`. | v0.2.0 |
| [Solvers](docs/guide.md#solvers) | Proves with MiniSat, CaDiCaL or Kissat, or with Z3, which proves that two forms of one product are equal. | v0.1.0, Z3 in v0.2.0 |

The guide's [reference](docs/guide.md#reference) lists each name of the library and each option of
a proof and of `add_proofs`.

## What a proof does not cover

PROVED means that no input makes a check fail. That holds for each loop inside its bound, in the
code that Zig compiles for the architecture of `.architecture`, where runtime safety is on. In
particular:

- The C is built for x86-64, or for aarch64 when `.architecture = .aarch64`. Code for another
  architecture is not checked. For code that differs by architecture, call `add_proofs` once for
  each one. [`examples/architecture.zig`](examples/architecture.zig) holds a proof whose result
  depends on it: a `c_char` is signed on x86-64 and unsigned on aarch64.
- Code under `@setRuntimeSafety(false)` has no checks, so it has no properties.
- A read of memory that the code set to `undefined` is a failure only with `.undefined_reads`, and
  the guide lists the reads that it does not check
  ([Reads of undefined memory](docs/guide.md#reads-of-undefined-memory)).
- `@returnAddress()` and `@frameAddress()` give 0. A path that needs another address is not
  checked.
- `sapo.allocator` refuses each resize and each remap, so the caller allocates new memory and
  copies. A path where memory grows or shrinks in place is not checked.
- Two pointers compare by their addresses, as in Zig. CBMC puts each object at an address of its
  own, far from each other object, so a proof checks one layout of memory.
- Inline assembly other than a barrier makes a proof fail where the proof reaches it.
- `sapo.any` makes no value of an 80-bit float. Zig 0.16.0 has no check of a NaN in
  `@intFromFloat`, so no property fails where a NaN is converted ([Floats](docs/guide.md#floats)).
- A proof runs on one thread. Sapo does not check code that runs on several threads.
- A value that the `sapo_any` of its type does not make, or that its `sapo_invariant` refuses, is
  not checked.
- An automatic proof gives each pointer and each slice memory of its own. A call whose arguments
  share memory, or whose argument holds two slices of one memory, is not checked.
- A proof that passes because its assumptions remove each input checks nothing. A `sapo.cover`
  shows it, and [line coverage](docs/guide.md#line-coverage) shows each line that no input
  reaches.

[`docs/design.md`](docs/design.md) §11 lists each case. The guide gives the
[limits](docs/guide.md#limits) of a run and the [time](docs/guide.md#speed) of some proofs.

## Trusted base

A verdict depends on the programs that give it. A fault in one of them can hide a failure, or
report a failure that is not there. A proof trusts each one:

- Zig 0.16.0's compiler, its C backend and its LLVM backend. The proof checks the C that the C
  backend writes, in Debug, with the safety checks that only the LLVM backend writes
  ([Values with no name](docs/guide.md#values-with-no-name)). A release build of your program comes
  from another backend, often in another mode. So Sapo trusts that the C and your build both have
  the behavior of the Zig.
- `zig cc`, which runs the preprocessor on the C of each proof and of CBMC's library.
- Sapo's library and driver. They give each input, write a property at each check, and read
  CBMC's result ([`docs/design.md`](docs/design.md) §1).
- CBMC 6.11.0, with `goto-cc` and `goto-instrument`, and its solver. Its library models `sin`,
  `cos`, `exp`, `log` and the other functions that [Floats](docs/guide.md#floats) names by bounds
  alone, and Sapo models `tan` the same way. A check that reads the value of one can fail on
  correct code, so run the replay test of such a failure.
- The bundle that the build fetches when `PATH` holds no `cbmc`. `tools/cbmc_bundle.sh` builds it
  from pinned commits, and `build.zig.zon` pins it by its hash. Its CBMC has four changes that no
  release has. `tools/cbmc_9161.patch` corrects how CBMC reads an array back from Z3, and
  `tools/cbmc_9164.patch` how it checks a loop with an invariant that calls a function with a loop.
  `tools/cbmc_moved_pointer.patch` corrects the write through a pointer that the code makes from an
  integer, and `tools/cbmc_struct_cast.patch` lets Z3 read a struct as another struct type. The bundle for
  macOS has only the first two so far. A `cbmc` on `PATH` takes the place of the bundle's.
- Your proof. Each `sapo.assume` removes inputs. Each `sapo.stub` replaces a function, and no proof
  checks the replacement against the function, unless the stub is a contract's. Sapo does not
  check that the clauses of a contract write no memory.

A trusted program can be wrong. CBMC 6.11.0 misreads a digit after an octal escape, so a proof of
`std.unicode.utf8ValidateSlice` failed on a check that holds. The driver now writes each such digit
as an escape of its own ([`docs/design.md`](docs/design.md) §7). CBMC 6.11.0's `fmod` also gives
0 for 7 and 3, so Sapo gives `@rem` of a float an exact body of its own
([The remainder of a float](docs/guide.md#the-remainder-of-a-float)). And CBMC 6.11.0 can lose a write
through a pointer that comes from an integer, so a proof of a false property passed. Zig's C moves each
pointer that way, and the driver writes each move as arithmetic of pointers
([`examples/pointer_moves.zig`](examples/pointer_moves.zig)). A test pins each fact of the
C that the driver reads (§3), and CI proves each example on x86-64 and arm64
Linux.

Three checks of your own lower what a verdict trusts:

- Break the code on purpose, and require the proof to fail with `.should_fail = true`, as each
  example of [Proofs of common tasks](#proofs-of-common-tasks) does.
- Ask for [line coverage](docs/guide.md#line-coverage), and read each line that no input reaches.
- Run the replay test of a failure. It runs the failure again in a native build, with no CBMC.

## Sapo, proof assistants and TLA+

Sapo, proof assistants and TLA+ check different things. A proof assistant, such as Lean, checks the
proofs that you write in its language. TLA+ is a language for models of a design, and TLC is its
model checker.

| | Sapo | A proof assistant, such as Lean | TLA+ |
| --- | --- | --- | --- |
| What it checks | Your Zig code, as Zig's C backend compiles it | Theorems about definitions that you write in its language | A model of a design |
| Bounds | The `.unwind` of each loop, and the storage of each slice. A loop invariant removes the bound of its loop. | None: a theorem holds for every value | The sizes in the model's configuration, under TLC |
| Your work | A proof, in Zig | Each definition, and each proof step by step | A specification, and a configuration for TLC |
| What it gives | The inputs that make a check fail, such as an overflow, an assertion or a leak | A proof that a property holds for every value | An order of events that breaks an invariant |

- Sapo reads no model in another language. A proof is a Zig function that calls your code, and
  CBMC checks the proof for each value of its inputs. A failure shows the Zig line and the inputs
  that cause it. A contract lets other proofs call its stub in place of the function, so they do
  not run the loops of the function.
- A theorem of a proof assistant holds for every value. The theorem is about definitions in the
  language of the proof assistant, not about the Zig. A test can hold the Zig to the definitions at
  some values. The proof assistant runs the definitions and writes the values that they give, and
  the test requires the Zig to give the same values. The test checks the Zig at those values alone.
- A TLA+ model states the steps of a design, such as a protocol between replicas. TLC checks each
  state that the steps reach. When an invariant fails, TLC gives the order of messages that breaks
  it. TLC does not read the code. Sapo runs a proof on one thread, so it does not check an order
  of events between threads or hosts.

Use them together: TLA+ for the design, a proof assistant for the core definitions, and Sapo for
the code that runs.

## How Sapo works

[`docs/guide.md`](docs/guide.md) holds each feature in detail. [`docs/design.md`](docs/design.md)
tells how Sapo works, and [`docs/decisions.md`](docs/decisions.md) tells why. Sapo is under the
Apache License 2.0, in [`LICENSE`](LICENSE).
