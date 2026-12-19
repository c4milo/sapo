# sapo

sapo proves properties of Zig 0.16 code for every input, up to the bounds of its loops. It is a
bounded model checker for Zig, as [Kani](https://model-checking.github.io/kani/) is for Rust. A test
runs the inputs that you write, and a fuzzer runs the inputs that it finds. sapo checks all the
inputs at once. It compiles a proof to C with Zig's C backend, and
[CBMC](https://github.com/diffblue/cbmc), the C Bounded Model Checker, gives the C to a SAT solver.
When a check can fail, sapo prints the Zig line and the inputs that make it fail.

Each Zig safety check that a proof reaches is a property: a statement that CBMC proves for every
input, or refutes with one input. An integer overflow, an index out of bounds, a null unwrap, an
`unreachable` and a `std.debug.assert` are each a property, and so is each `sapo.assert`. A proof
needs no assertion to find a crash.

The latest release is [v0.1.0](https://github.com/c4milo/sapo/releases/tag/v0.1.0). sapo needs
Zig 0.16.0 and CBMC. It was written against CBMC 6.11.0. A commit that changes a verdict, a check name or the report marks its subject
with `!`.

- [A first proof](#a-first-proof)
- [Install](#install)
- [Write a proof](#write-a-proof)
- [Proofs of common tasks](#proofs-of-common-tasks)
- [Read the report](#read-the-report)
- [Replay a failure](#replay-a-failure)
- [Proofs of private functions](#proofs-of-private-functions)
- [Automatic proofs](#automatic-proofs)
- [Types that state their values](#types-that-state-their-values)
- [Stubs and contracts](#stubs-and-contracts)
- [Loop invariants](#loop-invariants)
- [Line coverage](#line-coverage)
- [Reference](#reference)
- [What a proof does not cover](#what-a-proof-does-not-cover)
- [Trusted base](#trusted-base)
- [sapo, Lean and TLA+](#sapo-lean-and-tla)
- [How sapo works](#how-sapo-works)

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

   - On x86-64 Linux, arm64 Linux and arm64 macOS, sapo's build fetches CBMC 6.11.0 and Kissat
     4.0.4 the first time that it proves, when `PATH` holds no `cbmc`. The Linux programs need
     glibc 2.28 or newer.
   - On another machine, install CBMC from [its releases](https://github.com/diffblue/cbmc/releases)
     or from your package manager, and put `cbmc` on `PATH`. A proof that chooses
     `.solver = .kissat` also needs [Kissat](https://github.com/arminbiere/kissat) on `PATH`.
   - A `cbmc` on `PATH` comes first. `cbmc --version` prints its version: sapo was written against
     6.11.0.
   - sapo reads the C with the `zig cc` of your build, so it needs no other C compiler.
2. Add sapo to `build.zig.zon`:

   ```sh
   zig fetch --save=sapo git+https://github.com/c4milo/sapo#v0.1.0
   ```

   The command writes the commit of the tag `v0.1.0`. Name a commit in place of the tag to take a
   later one. Then add `.lazy = true` to the entry that the command wrote. A build that does not ask for the
   proofs then does not fetch sapo:

   ```zig
   .sapo = .{
       .url = "git+https://github.com/c4milo/sapo#<commit>",
       .hash = "<the hash that zig fetch wrote>",
       .lazy = true,
   },
   ```

3. Add a step to `build.zig`. Here `src/codec_proofs.zig` holds the proofs, and it imports the
   module `codec`:

   ```zig
   /// `zig build verify`: the proofs of `src/codec_proofs.zig`, and the replay tests in that file.
   fn add_verify_step(b: *std.Build) void {
       const verify = b.step("verify", "Prove the sapo proofs");
       // sapo is lazy: a build that does not ask for `verify` does not fetch it.
       const sapo = b.lazyImport(@This(), "sapo") orelse return;
       const dependency = b.lazyDependency("sapo", .{}) orelse return;
       // A module that a proof file imports names no target: it takes the target of the module that
       // imports it, which is C for the proofs and the host for the replay tests.
       const codec = b.createModule(.{ .root_source_file = b.path("src/codec.zig") });
       const proofs: sapo.ProofOptions = .{
           .root_source_file = b.path("src/codec_proofs.zig"),
           .imports = &.{.{ .name = "codec", .module = codec }},
       };
       verify.dependOn(&sapo.add_proofs(b, dependency, proofs).step);
       verify.dependOn(&sapo.add_replays(b, dependency, proofs).step);
   }
   ```

   Call `add_verify_step(b)` from `build`. The step returns early until Zig has fetched sapo, so
   call it after each other step.

4. Run `zig build verify`. It fails when a proof does not give the result it expects.

## Write a proof

- A proof is a public function whose name starts with `proof_`. It takes no argument and returns
  `void`.
- The options of a proof are a public declaration named `<proof>_options`, of type
  `sapo.Options`, beside the proof. A proof that keeps each default needs no such declaration.
- A proof takes its inputs from `sapo.any(T)`, which gives any value of `T`, and from
  `sapo.any_slice(T, storage)`, which gives a slice of `storage` of any length.
- `sapo.assume(condition)` keeps only the inputs for which `condition` holds. Use it for the
  precondition of the code under proof.
- `sapo.assert(condition, "message")` is a property with its own message.
- A loop over an input of any length needs a bound. Give `any_slice` storage of a fixed length,
  and set `.unwind` to that length plus one. A loop that can run more passes fails at `[unwind]`.

A proof can pass with nothing checked: an `assume` that no input meets removes every input. So
state what the proof must reach with `sapo.cover(condition, "message")`. The report says
SATISFIED when an input reaches the cover with `condition` true, or UNSATISFIABLE when none does.
A cover does not change the verdict, so read its line. Each example below has at least one cover.

## Proofs of common tasks

Each example below holds a function as it should be, a slip that programmers often make in it, a
proof that the function is correct, and a proof with `.should_fail` that finds the slip.
`zig build examples` proves them all.

| Task | What goes wrong | How the proof works | Example |
| --- | --- | --- | --- |
| Check an offset and a length from untrusted input | `offset + len <= total` overflows, or it wraps and accepts a range past the end | Compare the check with a reference in a wider type | [`bounds.zig`](examples/bounds.zig) |
| Compute the size of a table before it reserves memory | `header + count * size` wraps to a small number | Compare the total with a total in a wider type | [`bounds.zig`](examples/bounds.zig) |
| Align an address or an offset | `address + alignment - 1` overflows near the top of the address space | Assert each property that a caller relies on | [`align.zig`](examples/align.zig) |
| Parse a decimal number from text | A parser that wraps accepts "65536" as 0 | Compare with a reference in a wider type, and format each value, then parse it back | [`parse_integer.zig`](examples/parse_integer.zig) |
| Encode and decode a varint (LEB128) | A lenient decoder accepts two forms of one value | Decode any bytes, encode the value again, and require the same bytes | [`varint.zig`](examples/varint.zig) |
| Search sorted values | An off-by-one misses a value, or the loop does not end | Compare with a linear scan; `[unwind]` finds a loop that does not end | [`binary_search.zig`](examples/binary_search.zig) |
| Queue items in a ring buffer | A push to a full ring writes over the oldest item | Run any sequence of operations on the ring and on a simple model | [`ring_buffer.zig`](examples/ring_buffer.zig) |
| Compare two secrets in constant time | `=` in place of `\|=` compares the last byte alone | Compare with `std.mem.eql`; sapo proves the answer, not the time | [`constant_time.zig`](examples/constant_time.zig) |
| Run the state machine of a protocol | A state accepts a message too early, so a peer skips the handshake | Feed any sequence of events, and keep ghost state beside the machine | [`state_machine.zig`](examples/state_machine.zig) |

### Compare with a reference

Slow code that is easy to read often states best what fast code must do. A check of a range
cannot overflow when it subtracts only after it compares:

```zig
fn range_fits(offset: usize, len: usize, total: usize) bool {
    return len <= total and offset <= total - len;
}

/// What each check must give: the sum in a type that holds it.
fn range_fits_reference(offset: usize, len: usize, total: usize) bool {
    return @as(u128, offset) + len <= total;
}
```

The proof requires the same answer for each offset, length and total. The cover shows that the
proof reaches a range that ends at the last byte:

```zig
pub fn proof_range_fits_matches_the_wide_sum() void {
    const offset = sapo.any(usize);
    const len = sapo.any(usize);
    const total = sapo.any(usize);
    const fits = range_fits(offset, len, total);
    sapo.assert(fits == range_fits_reference(offset, len, total), "the check agrees with the wide sum");
    sapo.cover(fits and len > 0 and offset + len == total, "a range can end at the last byte");
}
```

The `and` in the cover evaluates `offset + len` only when the range fits. Without it, the cover
would overflow, and the proof would fail at that line.

### Compare with a model

Code that keeps state, such as a queue, is compared with a model over any sequence of operations.
The model is a queue that is slow and easy to read. Each pass of the loop chooses a push or a pop
with `sapo.any(bool)`:

```zig
fn run_against_the_model(comptime push_into: fn (*Ring, u8) error{Full}!void) void {
    var ring: Ring = .{};
    var model: Model = .{};
    for (0..steps) |_| {
        if (sapo.any(bool)) {
            const item = sapo.any(u8);
            const pushed = if (push_into(&ring, item)) true else |_| false;
            const model_pushed = if (model.push(item)) true else |_| false;
            sapo.assert(pushed == model_pushed, "the ring refuses a push when the model does");
        } else {
            sapo.assert(pop(&ring) == model.pop(), "a pop gives the item that the model gives");
        }
        sapo.assert(ring.count == model.count, "the ring holds as many items as the model");
    }
    sapo.cover(ring.count == capacity and ring.head != 0, "the items of a full ring can wrap past the last slot");
}
```

### Other patterns

- A round trip: encode or format any value, then decode or parse it, and require the value back
  ([`parse_integer.zig`](examples/parse_integer.zig), [`varint.zig`](examples/varint.zig)).
- One form for each value: decode any bytes, encode the value again, and require the same bytes.
  This matters when two programs hash or sign the bytes ([`varint.zig`](examples/varint.zig)).
- Ghost state: keep values that only the proof reads, such as which events the code accepted, and
  assert a property of the order of events
  ([`state_machine.zig`](examples/state_machine.zig)).
- A precondition as an assertion: a function checks its precondition with `std.debug.assert`. A
  proof that passes any input fails there, and a proof with the matching `sapo.assume` passes
  ([`align.zig`](examples/align.zig)).
- Code that allocates: give it `sapo.allocator`. Each allocation can fail, so the proof covers each
  path where the code handles `error.OutOfMemory`. CBMC finds a read of memory after its free, a
  double free, and memory that the proof does not free. A path where a second allocation fails is
  where a missing `errdefer` leaks ([`allocator.zig`](examples/allocator.zig)). A
  `std.heap.FixedBufferAllocator` over an array of the proof gives memory from that array
  ([`memory.zig`](examples/memory.zig)).
- Code of Zig's standard library: a proof calls a function of `std` as it calls the code of a
  project. [`std_unicode.zig`](examples/std_unicode.zig) proves a property of
  `std.unicode.utf8ValidateSlice`, and finds a text that makes Zig 0.16.0's
  `std.unicode.calcUtf16LeLen` stop with an index out of bounds.

## Read the report

Each proof gives one line with its verdict, its time, the count of checks that the proof reaches,
and the most memory that CBMC held. Each failed check follows it, as
`path:line:column: error: [check] message`, with the inputs and the calls that reach the check. A proof with `.should_fail` prints `note` in
place of `error`.

| Verdict | Meaning |
| --- | --- |
| `PROVED` | No input makes a check fail. |
| `FAILED` | An input makes a check fail. CBMC may leave other checks undecided, each marked `(not decided)`. The report leaves out an undecided check at the line of a check that fails. |
| `FAILED, as should_fail expects` | The proof sets `.should_fail`, and an input makes a check fail. |
| `PROVED, but should_fail expects a failure` | The proof sets `.should_fail`, and no input makes a check fail. |
| `NOT DECIDED` | CBMC passed its time or memory limit, sapo could not read its result, or CBMC decided no check that fails and left one undecided. |

| Exit status | Meaning |
| --- | --- |
| 0 | Each proof gives the result it expects. |
| 1 | A proof does not give the result it expects. |
| 2 | sapo cannot run: an argument, the C of the proofs, a `holds` that writes memory, or a program that does not start stops it. The report says how to install the program. |

The check names:

- A Zig safety check has the name of its panic: `integer_overflow`, `index_out_of_bounds`,
  `unwrap_null`, `unwrap_error`, `unreachable`, `division_by_zero`, `shl_overflow`,
  `shr_overflow`, `shift_too_big`, `integer_out_of_bounds`, `float_to_int_out_of_bounds`,
  `slice_start_after_end`, `sentinel_mismatch`, `inactive_union_field`, `slice_cast_remainder`,
  `cast_to_null`, `incorrect_alignment`, `invalid_error_code`, `exact_division_remainder`,
  `corrupt_switch`, `invalid_enum_value`, `for_len_mismatch`, `copy_len_mismatch`,
  `memcpy_alias`, `noreturn_returned`, and `panic` for a call of `@panic`.
- `assert` is a failed `std.debug.assert` or `sapo.assert`, and `cover` is a `sapo.cover`.
- `unwind` is a loop that can run more passes than `.unwind` allows.
- `assembly` is inline assembly that sapo cannot model.
- `leak` is memory of `sapo.allocator` that the proof did not free. The report puts it at the
  line of the proof. It puts each other check that fails inside `sapo.allocator`, such as a
  double free, at the innermost call outside sapo and Zig's standard library. Each input `bool`
  of the allocator is at that line too, and it is `TRUE` where the allocation fails.
- `requires`, `ensures`, `modifies` and `contract` come from a contract. `invariant` comes from a
  loop invariant, or from the rule of a type that a call breaks in an automatic proof.
- Each other name is a check of CBMC's own, such as `pointer_dereference`.

A note `[coverage]` is no check: it names a line that no input reaches, when the build asks for
[line coverage](#line-coverage).

## Replay a failure

When a proof fails and its options do not set `.should_fail`, its report ends with a test:

```text
    replay: add this test to the proof file, and run it with zig test:
test "replay proof_midpoint_naive_overflows" {
    sapo.replay(proof_midpoint_naive_overflows, &.{ 0x80000000, 0x80000001 });
}
```

The values are the inputs of the report, in the order that the proof took them. Add the test to
the proof file. A plain `zig test` cannot find the module `sapo`, so run the test with
`add_replays`, as the step of [Install](#install) does. `add_replays` takes the options of
`add_proofs`, and runs the tests of the proof file for the host in Debug. The failure then
happens again with Zig's own panic, where a debugger can stop at it.

sapo writes the call for a proof in `pub const proofs` as `proofs.proof_<name>`. A proof with
stubs prints no replay, since a native test cannot replace a function. A failed check of CBMC's
own, such as a pointer check, prints no replay either, since the native code does not hold that
check.

## Proofs of private functions

A proof file can call only the public functions of the files that it imports. To prove a private
function, put the proofs in the file that declares it, in `pub const proofs`
([`examples/private.zig`](examples/private.zig)):

```zig
/// The sum of two bytes in one byte, which overflows above 255.
fn sum_narrow(a: u8, b: u8) u8 {
    return a + b;
}

pub const proofs = struct {
    pub fn proof_sum_fits_in_nine_bits() void {
        const total = sum(sapo.any(u8), sapo.any(u8));
        sapo.assert(total <= 510, "the sum of two bytes is at most 510");
    }

    pub fn proof_sum_narrow_overflows() void {
        _ = sum_narrow(sapo.any(u8), sapo.any(u8));
    }
    pub const proof_sum_narrow_overflows_options: sapo.Options = .{ .should_fail = true };
};
```

Then give that file to `add_proofs` as `.root_source_file`. When a file declares `proofs`, the
proofs are the functions of that struct, and the `proof_` functions of the file are not. A normal
build and `zig test` of the file do not need sapo, since Zig does not compile `proofs` there. The
file becomes the root of a module, so it cannot import a file above its own directory. The root
file of a module can always hold `proofs`.

## Automatic proofs

One declaration proves each public function of a module, for each value of its arguments. Each
proof calls its function once, and fails where a check of the function can fail. Declare a set of
automatic proofs in a proof file ([`examples/automatic.zig`](examples/automatic.zig)):

```zig
/// A proof of each public function of `automatic_bytes.zig` but `at`, whose index the caller
/// keeps below the length.
pub const bytes = sapo.automatic(@import("automatic_bytes.zig"), .{ .exclude = &.{"at"} });
```

The module holds this function, whose sum overflows
([`examples/automatic_bytes.zig`](examples/automatic_bytes.zig)):

```zig
/// The average of two bytes, rounded down. The slip: `a + b` overflows when the sum passes 255.
pub fn average(a: u8, b: u8) u8 {
    return (a + b) / 2;
}
```

The report names each function that the set skips, and each input after its argument:

```text
sapo: automatic_larger: skipped, since it is generic
sapo: automatic_checksum: PROVED in 0.42 s, 33 checks, 72 MiB
sapo: automatic_average: FAILED in 0.36 s, 14 checks, 72 MiB
examples/automatic_bytes.zig:15:15: error: [integer_overflow] integer overflow
    input u8 = 128 (0x80) at argument 1 of average
    input u8 = 129 (0x81) at argument 2 of average
    in average at examples/automatic_bytes.zig:15
```

- The set makes a proof of each public function of the module, named `automatic_<function>`. A
  method of a type of the module takes no proof, and neither does an alias of an earlier name.
- A file that declares `pub const proofs` declares its sets in that struct. A set outside it is a
  compile error.
- An argument is a value that `sapo.any` gives, a pointer `*T` or `*const T` to one, or a slice
  `[]T` or `[]const T` of up to `.slice_len_max` of them. An argument of type `std.mem.Allocator`
  takes `sapo.allocator`, and the proof frees a slice that the function returns from it.
- The set skips a generic function, a function with a `comptime` parameter, and a function that
  returns `noreturn` or a type. It also skips a function with more than 16 parameters, or with a
  parameter of another type. The report names each one, with the reason.
- An error that the function returns is a result, and not a failure.
- A type can state its rule and make its own values, as
  [Types that state their values](#types-that-state-their-values) shows.
- A failed automatic proof fails the run, as each other proof does. Exclude a function whose caller
  must meet a precondition, and write its proof with the `sapo.assume` that states it.
- The replay test of a failure calls `bytes.proof("average")`.
- The proof of `sealed` in the example finds a leak. In this run, its first allocation succeeds
  and the second fails, as the inputs of `sapo.allocator` at the lines of their calls show:

  ```text
  sapo: automatic_sealed: FAILED in 0.93 s, 384 checks, 76 MiB
  examples/automatic_bytes.zig:41: error: [leak] the proof ends with memory that it allocated and did not free
      input u8 (4 values) = 08 00 00 00 at argument 2 of sealed
      input u64 = 4 (0x4) at argument 2 of sealed
      input bool = FALSE at examples/automatic_bytes.zig:42
      input bool = TRUE at examples/automatic_bytes.zig:43
  ```

The options of `sapo.automatic`:

| Option | Default | Meaning |
| --- | --- | --- |
| `.unwind` | 8 | The most passes of each loop. Null lets CBMC unroll each loop until it ends. |
| `.slice_len_max` | 4 | The most elements of each slice that a proof gives a function. |
| `.exclude` | none | The names of the functions that take no proof, with each alias of them. A name that the module does not declare is a compile error. |
| `.solver`, `.memory_mib`, `.object_bits` | as for a proof | The options of each proof of the set, as [Options of a proof](#options-of-a-proof) gives them. |

A set of a module of the standard library is one line:
`pub const ascii = sapo.automatic(std.ascii, .{});`. For Zig 0.16.0's `std.ascii`, it gave 27
proofs and skipped 2 functions, whose parameters are `[*:0]const u8`. The 27 proofs took 25 s in
all, on a machine of 4 x86-64 cores, with CBMC 6.11.0 and MiniSat. 24 proofs passed, and 3 failed:

- `lowerString` and `upperString` fail at the `std.debug.assert` of their precondition,
  `output.len >= ascii_string.len`. Exclude each one, or write its proof with that assume.
- `findIgnoreCasePosLinear` overflows at `haystack.len - needle.len` when `needle` is longer
  than `haystack`. The proof takes the name of the deprecated alias that std declares first,
  `indexOfIgnoreCasePosLinear`.

## Types that state their values

A struct, an enum or a union can tell sapo how to make its values, as Kani's `Arbitrary` and
`Invariant` traits do. It declares one or two public functions:

- `pub fn sapo_invariant(value: T) bool` states the rule that each value of the type keeps. It
  can take a `*const T` in place of a `T`. `sapo.any(T)` gives any value in each field, and then
  keeps only the values that the rule takes.
- `pub fn sapo_any() T` makes the values of the type. `sapo.any(T)` calls it, and then keeps the
  values that the rule takes. A type that holds a slice or a pointer declares it.

A range states its rule ([`examples/type_values_ranges.zig`](examples/type_values_ranges.zig)):

```zig
/// A range of indexes, from `low` to `high`. Its low end is at most its high end.
pub const Range = struct {
    low: u32,
    high: u32,

    pub fn sapo_invariant(range: Range) bool {
        return range.low <= range.high;
    }
};
```

A reader holds a slice, so it also makes its values. It takes the memory of the slice from
`sapo.any_new_slice(T, len_max)`:

```zig
/// A reader of bytes. Its index is at most the count of its bytes.
pub const Reader = struct {
    bytes: []const u8,
    index: usize,

    /// A reader of up to 4 bytes, on memory that no other reader shares.
    pub fn sapo_any() Reader {
        return .{ .bytes = sapo.any_new_slice(u8, 4), .index = sapo.any(usize) };
    }

    pub fn sapo_invariant(reader: Reader) bool {
        return reader.index <= reader.bytes.len;
    }
};
```

- Each function is `pub`, since Zig gives sapo no private declaration of another file. A
  function of another type is a compile error.
- A value inside another value keeps its rule, since `sapo.any` of a struct takes each field from
  `sapo.any` of the type of the field.
- `sapo.any_new_slice` gives new memory at each call, so two readers can hold different bytes. A
  static array in `sapo_any` gives one memory to each value, and then a proof cannot find a
  failure that needs two different values. CBMC's check of leaks does not count the new memory.
- A build that does not call `sapo_any` does not need the module `sapo`, since Zig analyzes only
  the functions that a build calls.

An [automatic proof](#automatic-proofs) takes an argument of such a type, or a pointer to one.
After the call, it checks the rule of each value that the call can change: the value at each
pointer argument that is not `const`, and the result, or the payload of a result that is an
optional or an error union. A rule that the call breaks fails the check `[invariant]` at the line
of the function ([`examples/type_values.zig`](examples/type_values.zig)):

```text
sapo: automatic_narrow: FAILED in 0.31 s, 82 checks, 39 MiB
examples/type_values_ranges.zig:27: error: [invariant] narrow breaks the invariant of argument 1
    input u32 (2 values) = 2147483648, 2147483648 at argument 1 of narrow
    input u32 = 3586588795 (0xd5c7007b) at argument 2 of narrow
```

The automatic proofs of `width` and `remaining` pass, since the rule keeps each subtraction from
an overflow. A set still proves no method of a type.

## Stubs and contracts

A stub replaces a function in one proof. The other proofs of the file run the function as it is
([`examples/contract.zig`](examples/contract.zig)):

```zig
pub const proof_scale_saturated_by_stub_options: sapo.Options = .{
    .stubs = &.{sapo.stub(scale, scale_saturated)},
};
```

A contract states what a function needs, `requires`, and what it gives, `ensures`. Each clause is a
`pub fn` that gives a `bool`. `ensures` takes the result first, then the arguments:

```zig
const midpoint_contract = sapo.Contract(midpoint, struct {
    pub fn requires(low: usize, high: usize) bool {
        return low <= high;
    }
    pub fn ensures(result: usize, low: usize, high: usize) bool {
        return low <= result and result <= high;
    }
});
```

One proof checks the contract for each argument that meets `requires`:

```zig
pub fn proof_midpoint_contract() void {
    midpoint_contract.check(.{ sapo.any(usize), sapo.any(usize) });
}

pub const proof_midpoint_contract_options: sapo.Options = .{ .contract = midpoint_contract.checked };
```

A contract also states the memory that its function may write. `modifies` gives those places, as a
tuple of mutable pointers and slices. A place can be an argument, a field, a part of a slice or a
global. `old` takes the arguments before the call, and `ensures` takes its value after the result:

```zig
const bump_contract = sapo.Contract(bump, struct {
    pub fn modifies(counter: *u32) struct { *u32 } {
        return .{counter};
    }
    pub fn old(counter: *u32) u32 {
        return counter.*;
    }
    pub fn ensures(result: void, before: u32, counter: *u32) bool {
        _ = result;
        return counter.* == before +% 1;
    }
});
```

The check of a contract fails as `[modifies]` at each write outside those places, in the function
and in each function that it calls. A contract with no `modifies` lets its function write only its
own locals.

Other proofs then use the contract's stub in place of the function's body. The stub asserts
`requires`, gives any value to each place of `modifies`, and gives any result that meets
`ensures`. It keeps the rest of memory. Here a search uses the contract of `midpoint`:

```zig
/// Proves `search` with the contract of `midpoint` in place of its body: each middle index in
/// the range keeps the search in bounds and gives a match.
pub fn proof_search_with_midpoint_contract() void {
    var storage: [4]u32 = undefined;
    const values = sapo.any_slice(u32, &storage);
    const wanted = sapo.any(u32);
    if (search(values, wanted)) |index| {
        sapo.assert(values[index] == wanted, "search gives the index of the wanted value");
    }
}

pub const proof_search_with_midpoint_contract_options: sapo.Options = .{
    .unwind = 5,
    .stubs = &.{midpoint_contract.stub},
};
```

- A proof can use a contract's stub only when a proof of the same file checks the contract.
- A failed clause prints `[requires]` at the line of the function under contract, or `[ensures]`
  at the call of `check`.
- A proof calls the contract's `check` once. A second call fails as `[contract]`.
- sapo cannot check a contract of a recursive function.
- The clauses run in Zig and must not write memory. sapo does not check that.

## Loop invariants

A loop invariant lets CBMC prove a loop for every count of passes, with no `.unwind`. CBMC checks
that the invariant holds before the first pass, and that each pass keeps it. After the loop, CBMC
knows only the invariant, and that the loop condition is false.

A function `holds` gives the invariant. It takes the values that `.values` names, in that order,
and gives a `bool` ([`examples/loop_invariant.zig`](examples/loop_invariant.zig)):

```zig
fn count_below(limit: u32) u64 {
    var total: u64 = 0;
    var index: u32 = 0;
    while (index < limit) : (index += 1) {
        total += 1;
    }
    return total;
}

fn count_below_holds(index: u32, limit: u32, total: u64) bool {
    return index <= limit and total == index;
}

/// Without the invariant, CBMC must unwind the loop up to 2^32 times.
pub fn proof_count_below_is_limit() void {
    const limit = sapo.any(u32);
    sapo.assert(count_below(limit) == limit, "the count is the limit");
}

pub const proof_count_below_is_limit_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_below, count_below_holds, .{ .values = &.{ "index", "limit", "total" } }),
} };
```

- `.loop` names the loop: 0 for the first loop of the function in the source, 1 for the next.
- `.values` names parameters of the function, and each `var` and `const` that it declares before
  the loop.
- `.modifies` names each slice or pointer whose memory the loop writes. The loop may write only
  its own locals and that memory. Each other write fails as `[modifies]`.
- `holds` may write only its own locals. sapo checks its C, and stops with exit status 2 when it
  writes other memory.
- A loop inside a loop with an invariant needs an invariant of its own.

A failed invariant prints `[invariant]` at the line of the loop. A proof with loop invariants or a
contract takes 12 object bits by default, because CBMC's checks of `modifies` cost about twice as
much with each bit. Set `.object_bits` when a proof needs more than 4096 objects.

## Line coverage

A proof that passes can check less than it seems. An assume can remove each input that reaches a
branch, and a loop bound can stop a loop before a line. Line coverage shows each line that no input
reaches. Set `.coverage = true` in the options of `add_proofs`.

In this proof the assume removes each byte that is not a digit or a letter
([`examples/coverage.zig`](examples/coverage.zig)):

```zig
/// The class of an ASCII byte.
fn class_of(byte: u8) Class {
    if (std.ascii.isDigit(byte)) return .digit;
    if (std.ascii.isAlphabetic(byte)) return .letter;
    return .other;
}

/// The proof passes, but its assume removes each byte that is not a digit or a letter. So no
/// input reaches the line that returns `.other`, and the report names that line.
pub fn proof_class_of_an_alphanumeric_byte() void {
    const byte = sapo.any(u8);
    sapo.assume(std.ascii.isAlphanumeric(byte));
    sapo.assert(class_of(byte) != .other, "a digit or a letter has a class");
}
```

The proof passes, and the report names the line that it does not check:

```text
sapo: proof_class_of_an_alphanumeric_byte: PROVED in 0.22 s, 1 check, 36 MiB
examples/coverage.zig: 9 of 10 lines reached
examples/coverage.zig:14: note: [coverage] no input reaches this line
```

- After the result line of each proof, the report gives one line for each file, and then a note
  for each line that no input reaches. A note never fails a run. Coverage changes no verdict and
  no exit status.
- The report gives each `.zig` file outside Zig's standard library and outside sapo.
- A line is reached when an input reaches it, with each check before it holding. A line after a
  check that fails for each input is not reached, and neither is a line past a loop's `.unwind`.
- A line that holds no code, such as a comment, is not counted. Neither is a line that holds only
  a `sapo.cover`.
- When a proof replaces a function with a stub, no input reaches the function's body in that
  proof. `proof_digit_value_with_its_contract` in the example shows it.
- The build also writes the coverage in LCOV, which `genhtml` and the coverage views of editors
  read. For `src/codec_proofs.zig` on x86-64, the file is
  `zig-out/coverage/codec_proofs.x86_64.lcov`. It holds one record for each proof and each file,
  with the proof's name as the test name.

sapo runs CBMC a second time on each proof, in CBMC's mode of coverage, `--cover location`. On
seven proofs of `examples/`, the second run took about the time of the first
([decision 30](docs/decisions.md#30-line-coverage-of-a-proof-2026-12-18)).

## Reference

### The library

| Name | What it does |
| --- | --- |
| `sapo.any(T)` | Any value of `T`. See the list below this table. |
| `sapo.any_slice(T, storage)` | Fills `storage` with any values, and gives a slice of it of any length up to `storage.len`. |
| `sapo.any_new_slice(T, len_max)` | A slice of new memory, with any values, of any length up to `len_max`. See [Types that state their values](#types-that-state-their-values). |
| `sapo.assume(condition)` | Keeps only the inputs for which `condition` holds. |
| `sapo.assert(condition, "message")` | A property with its own message, of at most 200 bytes. |
| `sapo.cover(condition, "message")` | Reports whether an input reaches this line with `condition` true. |
| `sapo.allocator` | A `std.mem.Allocator` whose each allocation can fail. CBMC finds a read of freed memory, a double free and a leak. |
| `sapo.replay(proof, values)` | Runs a proof natively with the values of a failure. |
| `sapo.stub(original, replacement)` | Makes a proof call `replacement` in place of `original`. |
| `sapo.Contract(function, Spec)` | A contract of `requires`, `modifies`, `old` and `ensures`. It gives `check`, `checked` and `stub`. |
| `sapo.loop_invariant(function, holds, options)` | The invariant of one loop of `function`, with `.loop`, `.values` and `.modifies`. |
| `sapo.automatic(module, options)` | A set of automatic proofs of the public functions of `module`. See [Automatic proofs](#automatic-proofs). |
| `sapo.AutomaticOptions` | The options of a set of automatic proofs. |
| `sapo.Options` | The options of a proof. |
| `sapo.Solver` | `.minisat`, `.cadical` or `.kissat`. |

`sapo.any(T)` gives:

- for a `bool`, an integer or a vector, each value;
- for a float, each bit pattern, NaN and the infinities included;
- for an exhaustive enum, each named value, and for a non-exhaustive enum, each value of its tag;
- for a struct, any value in each field, and for a packed struct, any value of its backing integer;
- for an array, any value in each element;
- for an optional, null or any value;
- for an error union, any value or any error of its set;
- for a tagged union, any field with any value;
- for a struct, an enum or a union that declares `sapo_any`, a value that it makes, and for one
  that declares `sapo_invariant`, only the values that its rule takes.

A pointer, `anyerror` and an untagged union are compile errors. For a pointer, make the storage and
fill it with `any`, or declare `sapo_any` in the type that holds it.

### Options of a proof

| Option | Default | Meaning |
| --- | --- | --- |
| `.unwind` | none: CBMC unrolls each loop until it ends | The most passes of each loop. A loop that can run more fails at `[unwind]`. |
| `.should_fail` | `false` | The proof must fail. It then prints `note` in place of `error`. |
| `.solver` | the `.solver` of `add_proofs`, else MiniSat | The SAT solver. CBMC links MiniSat and CaDiCaL, and runs Kissat as a program of its own. |
| `.memory_mib` | the `.memory_mib` of `add_proofs`, else 4096 | The MiB of memory that CBMC may hold on the proof. |
| `.stubs` | none | The functions that the proof replaces. |
| `.contract` | none | The contract that the proof checks, as `<contract>.checked`. |
| `.loop_invariants` | none | The invariants of the loops that the proof reaches, at most 16. |
| `.object_bits` | the `.object_bits` of `add_proofs`, else 16, or 12 for a proof with loop invariants or a contract | The bits of a pointer that CBMC gives to the object number. A proof may hold 2^object_bits objects. |

### Options of `add_proofs` and `add_replays`

| Option | Default | Meaning |
| --- | --- | --- |
| `.root_source_file` | required | The proof file. |
| `.imports` | none | The modules that the proof file imports. Each names no target. |
| `.proofs` | each proof | The names of the proofs to prove. |
| `.architecture` | `.x86_64` | The architecture that the build compiles the proofs for, and that CBMC models: `.x86_64` or `.aarch64`. |
| `.cbmc` | `cbmc` on `PATH`, else the bundle | The CBMC program: a name on `PATH`, or a path. With none, the build takes `cbmc` from `PATH`, or fetches the bundle of the host when `PATH` holds none. |
| `.kissat` | the bundle's, else `kissat` on `PATH` | The Kissat program, which CBMC runs for each proof whose solver is Kissat. With none, the build takes it from the bundle when it takes CBMC from there, and else from `PATH`. |
| `.solver` | MiniSat | The solver of each proof whose options choose none. |
| `.object_bits` | 16, or 12 for a proof with loop invariants or a contract | The object bits of each proof whose options set none. |
| `.timeout_seconds` | 600 | The seconds that CBMC may run on one proof. 0 sets no limit. |
| `.jobs` | the count of CPUs | The proofs that CBMC proves at once. |
| `.memory_mib` | 4096 | The MiB that one run of CBMC may hold, for each proof whose options set none. |
| `.memory_total_mib` | half of the machine's memory | The MiB that the runs of CBMC may hold at once. |
| `.coverage` | `false` | Runs CBMC a second time on each proof, and reports each line that no input reaches. See [Line coverage](#line-coverage). |

`add_replays` reads `.root_source_file` and `.imports` alone.

## What a proof does not cover

### What PROVED means

PROVED means that no input makes a check fail. That holds for each loop inside its bound, in the
code that Zig compiles for the architecture of `.architecture`, where runtime safety is on. In
particular:

- The C is built for x86-64, or for aarch64 when `.architecture = .aarch64`. Code for another
  architecture is not checked. For code that differs by architecture, call `add_proofs` once for
  each one. [`examples/architecture.zig`](examples/architecture.zig) holds a proof whose result
  depends on it: a `c_char` is signed on x86-64 and unsigned on aarch64.
- Code under `@setRuntimeSafety(false)` has no checks, so it has no properties.
- `@returnAddress()` and `@frameAddress()` give 0. A path that needs another address is not
  checked.
- `sapo.allocator` refuses each resize and each remap, so the caller allocates new memory and
  copies. A path where memory grows or shrinks in place is not checked.
- Two pointers compare by their addresses, as in Zig. CBMC puts each object at an address of its
  own, far from each other object, so a proof checks one layout of memory.
- Inline assembly other than a barrier makes a proof fail where the proof reaches it.
- A proof runs on one thread. sapo does not check code that runs on several threads.
- A value that the `sapo_any` of its type does not make, or that its `sapo_invariant` refuses, is
  not checked.
- A proof that passes because its assumptions remove each input checks nothing. A `sapo.cover`
  shows it, and [line coverage](#line-coverage) shows each line that no input reaches.

[`docs/design.md`](docs/design.md) §11 lists each case.

### Limits

- A loop runs at most `.unwind` passes, and a proof with a longer loop fails at that loop. With no
  `.unwind`, CBMC unrolls each loop until it ends, and a loop whose count depends on an input does
  not end. A loop invariant removes the bound of its loop.
- sapo stops CBMC after 600 s on one proof by default, and reports NOT DECIDED.
  `.timeout_seconds` of `add_proofs` sets another limit.
- By default, a run of CBMC holds at most 4096 MiB. The runs of all of sapo's builds of one user
  hold at most half of the machine's memory, in slots of 1 GiB that they share. sapo stops a run
  past its limit and reports NOT DECIDED. Each result line ends with the proof's peak, so set
  `.memory_mib` from it.

### Speed

The solver's time grows fast with the inputs that a proof leaves free, and with each product of
two free values. Some measured times:

- A proof that holds the UTF-8 check of stdx to a simpler one took 3 s at 8 bytes, 42 s at 16, and
  351 s at 24.
- The parser of [`parse_integer.zig`](examples/parse_integer.zig), held to its reference over each
  text of up to 11 bytes in a `u32`, took 150 s. Over each text of up to 6 bytes in a `u16`, it
  takes 1 s.
- A proof that compared a product of two free `u32` values with the same product in a `u64` had
  not ended after 4 minutes. With a fixed record size, as
  [`bounds.zig`](examples/bounds.zig) has it, the proof takes under 1 s.

The two parser times and the product were measured on a machine of 4 x86-64 cores, with CBMC
6.11.0 and MiniSat.

So fix a length or an operand where the code allows it. A length that the proof leaves free makes
each index a choice among all the bytes. On a slow proof, try each `.solver`: one solver can be
much faster than another.

## Trusted base

A verdict depends on the programs that give it. A fault in one of the programs below can hide a
failure, or report a failure that is not there. A proof trusts each one:

- Zig 0.16.0's compiler and its C backend. The proof checks the C that the backend writes, in
  Debug. A release build of your program comes from another backend, often in another mode. So
  sapo trusts that the C has the behavior of the Zig, and that your build has the same behavior.
- `zig cc`. It runs the preprocessor on the C of each proof, and on the C of CBMC's own library.
- sapo's library. `sapo.any` gives each input, and the panic handler makes each Zig safety check a
  call that the driver finds.
- sapo's driver. It reads the proofs from the C, and writes a property at each check. It reads
  CBMC's result with the JSON decoder that it links
  ([decision 17](docs/decisions.md#17-the-driver-reads-cbmcs-report-with-stdxs-json-2026-12-17)).
- CBMC 6.11.0. It reads the C, models the C library and the architecture, and writes the formula
  of each proof. For a proof with a contract or a loop invariant, `goto-cc` and `goto-instrument`
  apply them first.
- The SAT solver. CBMC links MiniSat and CaDiCaL, and runs Kissat as a program of its own.
- The bundle, when `PATH` holds no `cbmc`. `tools/cbmc_bundle.sh` builds CBMC and Kissat from
  their sources at pinned commits, and `build.zig.zon` pins each archive by its hash. A `cbmc` on
  `PATH` takes the place of the bundle, and a proof then trusts that program.
- Your proof. Each `sapo.assume` removes inputs. Each `sapo.stub` replaces a function, and no proof
  checks the replacement against the function. A contract's stub is the exception, since a proof
  of the same file checks the contract. sapo does not check that the clauses of a contract write no
  memory.

A trusted program can be wrong. CBMC 6.11.0 misreads a digit after an octal escape in a string,
and Zig's C backend writes such strings. A proof of `std.unicode.utf8ValidateSlice` then failed on
a check that holds. The driver now writes each such digit as an escape of its own, and
[`examples/std_unicode.zig`](examples/std_unicode.zig) holds the proof
([`docs/design.md`](docs/design.md) §7).

sapo tests these programs where it can:

- A test pins each fact of the C backend's text that the driver reads, and a Zig update checks
  each fact again ([`docs/design.md`](docs/design.md) §3).
- `zig build examples` proves each example for x86-64 and for aarch64, and each proof must give the
  verdict that it expects. CI runs it on x86-64 Linux, arm64 Linux and arm64 macOS, with the bundle
  of each machine.

Three checks of your own lower what a verdict trusts:

- Break the code on purpose, and require the proof to fail with `.should_fail = true`. Each
  example of [Proofs of common tasks](#proofs-of-common-tasks) holds such a proof.
- Ask for [line coverage](#line-coverage), and read each line that no input reaches.
- Run the replay test of a failure, where the report prints one. It runs the failure again in a
  native build, with no CBMC, and stops at Zig's own panic.

## sapo, Lean and TLA+

sapo, Lean and TLA+ check different things. Lean checks proofs that you write in Lean. TLA+ is a
language for models of a design, and TLC is its model checker.

| | sapo | Lean | TLA+ |
| --- | --- | --- | --- |
| What it checks | Your Zig code, as Zig's C backend compiles it | Theorems about definitions that you write in Lean | A model of a design |
| Bounds | The `.unwind` of each loop, and the storage of each slice. A loop invariant removes the bound of its loop. | None: a theorem holds for every value | The sizes in the model's configuration, under TLC |
| Your work | A proof, in Zig | Each definition, and each proof step by step | A specification, and a configuration for TLC |
| What it gives | The inputs that make a check fail, such as an overflow, an assertion or a leak | A proof that a property holds for every value | An order of events that breaks an invariant |

- sapo reads no model in another language. A proof is a Zig function that calls your code, and
  CBMC checks the proof for each value of its inputs. A failure shows the Zig line and the inputs
  that cause it. A contract lets other proofs call its stub in place of the function, so they do
  not run the loops of the function.
- A theorem in Lean holds for every value, but it is about definitions in Lean, not about the Zig.
  A test can hold the Zig to the definitions at some values. A Lean program writes the values
  that the definitions give, and the test requires the Zig to give the same values. The test
  checks the Zig at those values alone.
- A TLA+ model states the steps of a design, such as a protocol between replicas. TLC checks each
  state that the steps reach. When an invariant fails, TLC gives the order of messages that breaks
  it. TLC does not read the code. sapo runs a proof on one thread, so it does not check an order
  of events between threads or hosts.

Use them together: TLA+ for the design, Lean for the core definitions, and sapo for the code that
runs.

## How sapo works

[`docs/design.md`](docs/design.md) tells how sapo works, and
[`docs/decisions.md`](docs/decisions.md) tells why. sapo is under the Apache License 2.0, in
[`LICENSE`](LICENSE).
