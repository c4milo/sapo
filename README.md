# sapo

sapo is a bounded model checker for Zig 0.16, as Kani is for Rust. A proof is a Zig function that
takes its inputs from `sapo.any`. CBMC then checks the proof for every value those inputs can
take, up to the bounds of its loops. A failed check comes back at its Zig line, with the inputs
that fail it.

Each Zig safety check that a proof reaches is a property: an overflow, an index out of bounds, a
null unwrap, an `unreachable`, a `std.debug.assert`, and each other check of
`std.builtin.panic`. A proof needs no assertion to find a crash.

## A proof

```zig
const std = @import("std");
const sapo = @import("sapo");

fn midpoint_naive(low: u32, high: u32) u32 {
    return (low + high) / 2;
}

pub fn proof_midpoint_naive_overflows() void {
    _ = midpoint_naive(sapo.any(u32), sapo.any(u32));
}

pub const proof_midpoint_naive_overflows_options: sapo.Options = .{ .should_fail = true };
```

sapo prints:

```text
sapo: proof_midpoint_naive_overflows: FAILED, as should_fail expects in 0.27 s, 1 check, 28 MiB
examples/basic.zig:8:17: note: [integer_overflow] integer overflow
    input u32 (2 values) = 2147483648, 2147483649 at examples/basic.zig:36
    in midpoint_naive at examples/basic.zig:8
    in proof_midpoint_naive_overflows at examples/basic.zig:36
```

Without `should_fail`, the same failure prints `error` and the run exits 1.

## The library

- `sapo.any(T)` gives any value of `T`: an integer, a float, a `bool`, an enum (a named value), a
  struct, an array, a vector, an optional, an error union or a tagged union. A pointer is a compile
  error: make the storage, and fill it with `any`.
- `sapo.any_slice(T, storage)` fills `storage` with any values and gives a slice of it, of any
  length up to `storage.len`.
- `sapo.assume(condition)` keeps only the inputs for which `condition` holds.
- `sapo.assert(condition, "message")` is a property with its own message.
- `sapo.cover(condition, "message")` asks whether `condition` can hold. The report says SATISFIED
  or UNSATISFIABLE, and the proof's verdict does not change.
- `sapo.replay(proof, values)` runs a proof natively with the values of a failure. The report of
  a failed proof prints a test that calls it.
- `sapo.stub(original, replacement)` makes a proof call `replacement` in place of `original`.
- `sapo.Contract(function, Spec)` states what `function` needs, writes and gives. A proof checks
  it, and other proofs use its stub in place of the function.
- `sapo.loop_invariant(function, holds, options)` gives the invariant of one loop of `function`,
  so CBMC proves the loop for every count of passes.
- `sapo.Options` holds:
  - `.unwind`, the most passes of any loop.
  - `.should_fail`, for a proof that must fail.
  - `.solver`, the SAT solver: `.minisat`, `.cadical` or `.kissat`.
  - `.memory_mib`, the MiB of memory CBMC may hold on the proof. The default is 4096.
  - `.stubs`, the functions that the proof replaces.
  - `.contract`, the contract that the proof checks.
  - `.loop_invariants`, the invariants of the loops that the proof reaches.
  - `.object_bits`, the bits of a pointer that CBMC gives to the object number. A proof may hold
    2^object_bits objects. The default is 16, or 12 for a proof with loop invariants or a
    contract.

## A proof file in a build

Add sapo to `build.zig.zon`, then add a step:

```zig
const std = @import("std");
const sapo = @import("sapo");

pub fn build(b: *std.Build) void {
    const verify = b.step("verify", "Prove the sapo proofs");
    if (b.lazyDependency("sapo", .{})) |dependency| {
        const run = sapo.add_proofs(b, dependency, .{
            .root_source_file = b.path("src/codec_proofs.zig"),
            .imports = &.{.{ .name = "codec", .module = codec_module }},
        });
        verify.dependOn(&run.step);
    }
}
```

`add_proofs` also takes `.proofs`, to prove some proofs alone, `.cbmc`, the CBMC program,
`.object_bits` and `.solver`, for each proof that chooses none, `.timeout_seconds`, and
`.jobs`, the proofs CBMC proves at once, the number of CPUs by default. `.memory_mib` sets the
memory limit of each proof that sets none, and `.memory_total_mib` the memory that the runs of
CBMC may hold at once, half of the machine's by default. A module in `.imports` must take its
target from the module that imports it.

`zig build verify` needs CBMC on PATH. sapo was written against CBMC 6.11.0.

## Proofs of private functions

A proof file can call only the public functions of the files it imports. To prove a private
function, put the proofs in the source file that declares it, in `pub const proofs`:

```zig
const sapo = @import("sapo");

fn sum_narrow(a: u8, b: u8) u8 {
    return a + b;
}

pub const proofs = struct {
    pub fn proof_sum_narrow_overflows() void {
        _ = sum_narrow(sapo.any(u8), sapo.any(u8));
    }
    pub const proof_sum_narrow_overflows_options: sapo.Options = .{ .should_fail = true };
};
```

Then give the source file to `add_proofs` as `.root_source_file`. A normal build and `zig test`
of the file do not need sapo: Zig does not compile `proofs` there. The file becomes the root of a
module, so it cannot import a file above its own directory. The root file of a module can always
hold `proofs`. `examples/private.zig` shows a whole file.

## Replay a failure

A proof that fails, against `should_fail`, ends its report with a test:

```text
    replay: add this test to the proof file, and run it with zig test:
test "replay proof_midpoint_naive" {
    sapo.replay(proof_midpoint_naive, &.{ 0x80000000, 0x80000001 });
}
```

Add the test to the proof file. A proof in `proofs` is `proofs.proof_<name>` in the call.
`add_replays` takes the options of `add_proofs` and runs the proof
file's tests for the host in Debug, so the failure happens again with Zig's own panic, where a
debugger can stop at it:

```zig
verify.dependOn(&sapo.add_replays(b, dependency, options).step);
```

A failure of one of CBMC's own checks, such as a pointer check, has no replay: the native code does
not hold that check.

## Stubs and contracts

A stub replaces a function in one proof. The other proofs of the file run the function as it is:

```zig
pub const proof_scale_saturated_by_stub_options: sapo.Options = .{
    .stubs = &.{sapo.stub(scale, scale_saturated)},
};
```

A contract states what a function needs, `requires`, and what it gives, `ensures`. Each clause is
a `pub fn` that gives a `bool`. `ensures` takes the result first, then the arguments:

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

Another proof then uses the contract's stub in place of the function's body. The stub asserts
`requires`, gives any value to each place of `modifies`, and gives any result that meets
`ensures`:

```zig
pub const proof_search_with_midpoint_contract_options: sapo.Options = .{
    .unwind = 5,
    .stubs = &.{midpoint_contract.stub},
};
```

A proof can use a contract's stub only when a proof of the same file checks the contract. A
failed clause prints `[requires]` at the line of the function under contract, or `[ensures]` at
the call to `check`. A proof with stubs prints no replay: a native test cannot replace a function.

`modifies` gives the places that the function may write, as a tuple of mutable pointers and
slices. A place can be an argument, a field, a part of a slice or a global. `old` takes the
arguments before the call, and `ensures` takes its value after the result:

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
and in each function that it calls. A contract with no `modifies` lets its function write only
its own locals. The stub gives any value to the places of `modifies` alone, so it keeps the rest
of memory.

- A proof calls the contract's `check` once. A second call fails as `[contract]`.
- sapo cannot check a contract of a recursive function.
- The clauses run in Zig and must not write memory. sapo does not check that.

## Loop invariants

A loop invariant lets CBMC prove a loop for every count of passes, with no `.unwind`. CBMC checks
that the invariant holds before the first pass, and that each pass keeps it. After the loop, CBMC
knows only the invariant, and that the loop condition is false.

A function `holds` gives the invariant. It takes the values that `.values` names, in that order,
and gives a `bool`:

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
`examples/loop_invariant.zig` shows each case.

## Limits

- A loop runs at most `.unwind` passes, and a proof with a longer loop fails at that loop. With no
  `.unwind`, CBMC unrolls each loop until it ends, and a loop whose count depends on an input does
  not end. sapo stops CBMC after 600 s on one proof and reports NOT DECIDED; `.timeout_seconds`
  of `add_proofs` sets another limit. A loop invariant removes the bound of its loop.
- A run of CBMC holds at most 4096 MiB. The runs of all the user's builds at once hold at most
  half of the machine's memory, in slots of 1 GiB that they share. sapo stops a run past its
  limit and reports NOT DECIDED. Each result line ends with the proof's peak, so set
  `.memory_mib` from it.
- The solver's time grows fast with the bytes a proof leaves free. A proof that holds stdx's UTF-8
  check to a simpler one took 3 s at 8 bytes, 42 s at 16 and 351 s at 24. Fix a length where
  you can: a length the proof leaves free makes each index a choice among all the bytes.
- The C is built for x86-64. Code for another architecture is not checked.
- Inline assembly other than a barrier makes a proof fail where it reaches it.
- Code under `@setRuntimeSafety(false)` has no checks, so it has no properties.

docs/design.md tells how sapo works, and docs/decisions.md why.
