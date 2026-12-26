# Sapo decisions

Each decision has a number, the date, what it rules, and the alternatives it beat. An entry marked
**owner** waits on a ruling.

## 1. Zig's C backend and CBMC, with no patched compiler (2026-12-16)

Sapo compiles a proof with `zig build-obj -ofmt=c` and runs CBMC on the C. The owner chose this
over the other front ends.

- A patched Zig that writes CBMC's goto programs, as Kani's patched rustc does. It reads Zig's
  types exactly, but it ties Sapo to one fork of the compiler.
- LLVM IR to a checker that reads it, such as SeaHorn or KLEE. Zig's Debug IR keeps a named call
  for each safety check, and its debug metadata gives the exact line and column of each one. That
  would replace the line map of design §4. But Zig 0.16 writes LLVM 21 IR, with opaque pointers,
  and no checker that Sapo tried reads it.
  - On 2026-12-17, KLEE 3.1 could not parse it: its LLVM 13 has no opaque pointers.
  - SeaHorn on LLVM 14 parsed it only after a rewrite of the LLVM 16 attributes, and then its own
    pass that lowers global initializers crashed.
  - A translator from LLVM IR to CBMC's goto programs would be a project the size of Kani.
  - Look again when a checker reads LLVM 17 IR or later. crux-llvm was not tried.
- ESBMC in place of CBMC. CBMC has Kani's years of use on code of this kind, and its JSON trace.

The C backend is a stable text that any Zig 0.16 install writes. Its costs are design §3: the
driver reads facts from that text, and a Zig update must check each one again.

## 2. A proof is a public declaration of a proof file (2026-12-16)

A proof is `pub fn proof_<name>() void`, and `pub const proof_<name>_options: sapo.Options` sets
its options. The owner chose this over two alternatives.

- `test` blocks with a marker. A program cannot list the test blocks of a file at compile time.
- A registry that a proof file fills by hand. It repeats each proof's name.

`@typeInfo` lists the public declarations of the file at compile time, so `src/root.zig` exports
each proof and writes the manifest with no list to keep.

## 3. The name Sapo (2026-12-16)

A toad eats bugs, and in Colombian Spanish a Sapo tells on someone. The owner chose it.

## 4. A property at each check site (2026-12-16)

The driver writes a CBMC assertion in place of each call to the panic handler, to `debug_assert`,
to `sapo.assert` and to `sapo.cover`.

- A panic handler that calls `__CPROVER_assert` itself gives one property for all the checks of a
  kind, at the handler's line. A failed overflow then names no line of the proof.
- An inline panic handler would put the assertion at each site, but Zig 0.16 refuses an inline
  function there: its calling convention cannot become `auto`.

## 5. A line map from the C backend's comments (2026-12-16)

The driver writes `#line` directives from the `/* file:L:C */` and `/* inline:<name> */` comments,
with a frame for each inline call (design §4).

- A map from the C file's own lines gives the C line, which a Zig programmer cannot use.
- A patch to the C backend that writes `#line` itself would be exact. The C backend has a TODO for
  it, but Sapo patches no compiler (decision 1).

The map can show the wrong line for a check after an inline call (design §4). It never joins two
checks into one property.

## 6. The report reads like a compiler error (2026-12-16)

A failed property prints `path:line:column: error: [check] message`, then the inputs that fail it
and the calls that reach it. Each proof prints one line with its verdict and its time, and the run
ends with a count of the proofs that gave the result they expect. Exit 0 when each did, 1 when
one did not, and 2 when Sapo cannot run.

## 7. The C is for x86-64, and CBMC models x86-64 Linux (2026-12-16)

The build compiles for `x86_64-freestanding-none`, and CBMC runs with `--arch x86_64 --os linux`.

- The sizes of the types must match between the two: a `usize` of 64 bits in both.
- `freestanding` needs no libc headers, and CBMC models no system call the proof could reach.
- A module's code for another architecture is not checked (design §11).

Amended 2026-12-18 by the owner, through the question prompt: a build can target aarch64 too.
`.architecture` of `add_proofs` names `x86_64`, the default, or `aarch64`. The build compiles the
proofs for `<architecture>-freestanding-none`, and the proof root exports the name as
`sapo_architecture`. The driver reads it from the C, and gives CBMC `--arch x86_64` or
`--arch arm64`, and goto-cc `--target=<architecture>-linux-gnu`.

- The driver reads the architecture from the C, so the C and CBMC cannot disagree. A flag of its
  own could name another architecture than the build's.
- goto-cc ignores `--arch`, and CBMC takes the architecture of a goto program from the program.
  Without `--target`, goto-cc gave a goto program of the host's architecture. So on an Apple
  silicon Mac, a proof with loop invariants modeled the `char` of arm64 for x86-64 C.
- Of CBMC's settings for the two, only the sign of `char` differs. Zig writes a `c_char` as a C
  `char`, so a proof over one depends on it: `examples/architecture.zig`.
- Code that differs by architecture needs a run of `add_proofs` for each one.

Decision 48 builds each module of the imports for the proofs' target, in Debug, whatever target and
mode its build names.

## 8. A message in the name of a symbol (2026-12-16)

`sapo.assert(c, "message")` calls an extern `sapo_assert_<message in hexadecimal>`, and the driver
decodes the name.

- CBMC needs a string literal as the description of an assertion, so a message cannot pass as an
  argument.
- A table of messages beside the manifest would need an index at each call, which the build
  cannot number at compile time.

## 9. Inline assembly: a copy for a barrier, a failed property for the rest (2026-12-17)

CBMC gives each output of an `asm` any value and reports nothing. A proof could then fail, or
pass, for a reason that is not in the code. The driver models the barrier, an empty template with
each output tied to an input, as a copy. Each other `asm` becomes a property that fails when the
proof reaches it (design §6).

- To leave the `asm` to CBMC hides the problem: stdx's UTF-8 check failed its proof that way, at
  the barrier that keeps a block in a register.
- To refuse each `asm` would refuse that barrier too, and it changes no value.

## 10. CBMC's object bits default to 16 (2026-12-17)

CBMC numbers each object in a pointer's high bits, 8 of them by default, so a proof may hold 256
objects. A proof over a slice of 31 bytes ran out. Kani passes 16, and so does Sapo; `--object-bits`
sets another number.

Amended 2026-12-17 by the owner, for loop invariants (decision 21). CBMC's checks of a loop
contract hold arrays of 2^object_bits elements. Three proofs with loop invariants took these times
and peaks:

| proof | 8 bits | 12 bits | 16 bits |
|---|---|---|---|
| a count | 1.3 s, 34 MiB | 2 s, 113 MiB | 27 s, 1156 MiB |
| a fill of a slice | 1.4 s, 34 MiB | 1 s, 83 MiB | 17 s, 855 MiB |
| two nested loops with a multiply | 20 s, 128 MiB | 25 s, 300 MiB | over 1536 MiB at 35 s |

- A proof with loop invariants takes 12 bits by default, 4096 objects. Other proofs keep 16.
- `.object_bits` of `sapo.Options` sets one proof's bits. `--object-bits` sets the bits of each
  proof without `.object_bits`, and only when the arguments give it.
- Too few bits are not silent: CBMC stops with "too many addressed objects", and the verdict is
  NOT DECIDED.

The owner chose 12 over 8, CBMC's own default, which is faster but holds 256 objects. A default of
16 with a note in the README was refused: the smallest loop proof took 1 GiB.

A proof that checks a contract runs through DFCC too, so it takes 12 bits by default (decision 22).

Amended 2026-12-21 by decision 57. A proof with loop invariants or a contract whose bits nothing
sets starts at 10 bits. The driver runs it again at 12 bits, then at 16, when CBMC runs out of
objects.

## 11. No default bound on loops, and a time limit on each proof (2026-12-17)

A proof with no `.unwind` lets CBMC unroll each loop until its condition is false, as Kani does.
The driver stops CBMC after `--timeout` seconds on one proof, 600 by default, and the verdict is
NOT DECIDED, with a hint to give the loop a bound. The owner ruled the time limit on 2026-12-17.

- A default bound fails each proof with a longer loop, as a sort of 16 values, until the proof
  states a larger bound.
- With no bound and no limit, a loop whose count depends on an input never ends, and Sapo prints
  nothing. Two proofs of stdx hung so until they stated `.unwind`.
- The limit is a deadline for the whole run of CBMC, not for each read of its output: CBMC writes
  progress messages, so a limit on each read could never expire.

## 12. Proofs run at once, as many as the host has CPUs (2026-12-17)

The driver runs one CBMC process for each proof, and runs up to `--jobs` of them at once. The
default is the number of CPUs. The report still lists the proofs in the order of the proof file,
so two runs print the same lines but for the times.

- Kani runs one proof at a time unless `-j` asks for more. Sapo runs them at once by default: a
  proof file of many proofs is the common case, and CBMC runs on one thread.
- On the M1 Pro, stdx's six proofs took 1 min 55 s one after another, and 1 min 13 s at once. Each
  proof ran about 45% slower at once, since the runs share the cores and the memory.
- A report in the order that the runs end would differ from run to run.

## 13. Each proof can choose its SAT solver (2026-12-17)

`.solver` in a proof's options chooses MiniSat, CaDiCaL or Kissat, as `#[kani::solver]` does.
`--solver` chooses for the proofs that choose none, and MiniSat is the default.

- MiniSat is CBMC's own default. On stdx's UTF-8 proofs it ran faster than CaDiCaL: 7 s against
  17 s at 8 bytes. On another proof, another solver can be much faster.
- Kissat works only with a CBMC whose build includes it. Homebrew's CBMC 6.11.0 does not, and
  reports `unknown solver 'kissat'`, which the report shows.
- Kani also takes any solver program, `bin=`. Sapo leaves that out until a proof needs it.

Amended 2026-12-18 by the owner, through the question prompt. No build of CBMC 6.11.0 links
Kissat: its `--sat-solver` knows MiniSat, CaDiCaL, Glucose and a few older solvers, and answers
`unknown solver 'kissat'` for Kissat. So `.kissat` failed on every CBMC. The driver now runs Kissat
as CBMC's external solver: `--external-sat-solver <kissat>`, where `--kissat` names the program,
`kissat` on PATH by default. CBMC writes the formula to a file in DIMACS form, runs the program on
it, and reads the values back for the trace. A proof of a 32-bit product gave the same trace and
the same JSON report under Kissat as under MiniSat.

- Kissat is a process of its own beside CBMC. The memory of a run counts it, and a run that the
  driver stops at a limit ends with Kissat, so the bounds of decision 19 hold (`memory.read_run`
  and `cbmc_process.stop`).
- A build of CBMC with Kissat linked in would need a patch of CBMC, which decision 1 refuses.

## 14. A failed proof prints a test that replays it (2026-12-17)

The report of a proof that fails, against `should_fail`, ends with a Zig `test` that calls
`sapo.replay` with the values CBMC chose. Under `zig test`, `sapo.any` gives those values in
order, so the proof fails again, with Zig's own panic and a stack trace (design §8). Kani's
concrete playback does the same.

- The test holds the values that the `sapo_nondet_` functions return, not the values of `any`.
  `any` of a struct, a slice or an enum makes several of those calls, and the replay gives them in
  the same order, so one list serves each type.
- The report prints the test, and leaves it to the user to add it to the proof file. Kani can also
  write it into the file. A file that the driver changes is a change that the user did not make.
- `sapo.any` tells a proof build from a native one by a declaration of Sapo's proof root. A wrong
  answer gives a compile error, not a wrong run.
- A replay of CBMC's own checks would run with no failure, so the report gives none.


## 15. Stubs and contracts (2026-12-17)

A proof can replace a function with another in `.stubs`, as `#[kani::stub]` does. A contract,
`sapo.Contract(function, Spec)`, holds a `requires` and an `ensures`, as `#[kani::requires]` and
`#[kani::ensures]` do. A proof with `.contract = &<contract>.check` checks it, as
`#[kani::proof_for_contract]` marks a proof. Another proof then puts the contract's `stub` in its
`.stubs`, as `#[kani::stub_verified]` does (design §9).

- The rewrite adds a jump at the top of each stubbed function's body, `return SAPO_STUB_<f>(...)`
  under `#ifdef SAPO_STUB_<f>`. Each proof passes CBMC a `-D` for its own stubs, so one C file
  serves each proof. A rewrite of the call sites would miss a call through a pointer, and a C file
  for each proof would copy the program for each one.
- Zig refuses `@export` of a function with Zig's calling convention. The proof root exports a
  pointer to each function of a stub, and the driver reads the C name from the pointer's value.
- The contract's `check` assumes `requires` and asserts `ensures`. Its stub asserts `requires`,
  gives any value to each value that a mutable pointer or slice argument reaches, and assumes
  `ensures`. Kani does the same with the places that `modifies` names.
- Sapo has no `modifies`. The stub cannot know what else the function writes, so a function that
  writes a global, or through a pointer that an argument holds, is not sound to stub (design §11).
  It has no `old` either: `ensures` sees the arguments after the call.
- Options and stubs name a contract by the address of its `check`, not by its type. A field of
  type `type` made the C backend write a struct whose size did not match its static assertion.
- A proof may use a contract's stub only when a proof of the same file checks the contract, as
  Kani refuses `stub_verified` with no `proof_for_contract`. Two stubs of one function in one proof
  are a compile error too.
- A failed clause reports `[requires]` or `[ensures]` at the first place on the call trail outside
  Sapo's contract code. A failed `requires` then names the line of the function under contract,
  and a failed `ensures` names the call to `check`.
- A native test cannot replace a function, so a proof with stubs prints no replay.

Amended 2026-12-17 by decision 22. A spec now declares `modifies` and `old` too, and CBMC checks
what the function writes. The stub gives any value to the places of `modifies` alone. `.contract`
takes `<contract>.checked`, which holds the function and the places as well as `check`.

Amended 2026-12-20 by decision 49. `sapo.stub_private` names a private function of another file by
its path, and the driver finds its C function.

## 16. pepegrillo scores cognitive complexity and counts lines (2026-12-17)

`zig build test` runs pepegrillo's cognitive-complexity scorer over build.zig, `src/`, `examples/`
and `tools/`, with `--max 15`. `zig build lint` runs it alone. pepegrillo is a lazy dependency,
pinned at the commit that stdx pins.

- Before this, nothing checked the CLAUDE.md limit of 15. Thirteen functions went over it, and
  the worst scored 34.
- The owner ruled that the check belongs in pepegrillo. stdx's own entry point only calls
  `pepegrillo.complexity.main`, and `tools/cognitive_complexity.zig` does the same here.
- Sapo's build returns before the lint when it is a dependency, as pepegrillo's and stdx's builds
  do. A project that proves its code with Sapo does not fetch pepegrillo.

As amended on 2026-12-17: `tools/file_length.zig` runs pepegrillo's `file_length` rule in the same
step, at 500 lines.

- `src/driver/main.zig` reached 510 lines, over the CLAUDE.md limit, and no check found it.
- The step passes no Markdown file, so the rule reads `.zig` files alone. Its tests pin the limit
  and the files it reads.

## 17. The driver reads CBMC's report with stdx's json (2026-12-17)

The driver reads CBMC's JSON with stdx's json decoder, and not with `std.json`. stdx is a
dependency of Sapo, pinned at a commit of stdx's main. `cbmc_json.zig` builds a tree of values
from the decoder's tokens, and `cbmc.zig` reads the properties and the trace from it.

- The owner ruled this. stdx keeps one copy of each algorithm, with its own tests, so a second
  JSON reader in the owner's projects can drift from it.
- stdx's typed `ValueDecoder` decodes only arrays of a fixed length. A report holds arrays of any
  length, so the tree comes from `TextReader`'s tokens.
- stdx already depends on Sapo, so each pins an older commit of the other. A build of stdx's
  proofs fetches a second copy of stdx. stdx's build returns before its own steps when it is a
  dependency, so that copy fetches no further copy of Sapo.
- `main` reads the CPU features once when the driver starts, as stdx asks of each program, and
  passes them to the decoder.

## 18. A source file holds proofs of its private functions in `proofs` (2026-12-17)

When the proof file declares `pub const proofs = struct { ... }`, its proofs are the `proof_`
functions of that struct. A struct in a file can call the file's private functions. So a source
file can hold proofs of its own private functions, as a `#[cfg(kani)] mod` does in Rust. The
owner chose this over two alternatives.

- `test` blocks, which the driver finds in the C through `builtin.test_functions`. Each proof
  needs a call that skips it in a native `zig test`, and the driver needs a second path. The
  replay of such a proof had no design.
- Public functions only. A private function then needs `pub`, or a proof through a public caller.

The facts it rests on:

- Zig 0.16 analyzes a declaration only when code refers to it. A normal build and `zig test` of
  the file then need no Sapo module, although the file imports Sapo. A test that refers to each
  declaration, such as `std.testing.refAllDeclsRecursive`, needs one.
- The file is the root of a module in the proof build. Zig refuses an import of a file outside the
  directory of a module's root, so a file that imports `../` cannot hold the struct. The root file
  of a module can.
- A file with proofs both in the struct and outside it is a compile error, and so is a `proofs`
  that is not a struct. The place of the proofs is then never in doubt.
- The manifest names the struct, `namespace=proofs`, and the replay calls `proofs.proof_<name>`.

## 19. Each run of CBMC has a memory limit, and the runs share a total (2026-12-17)

The driver stops a run of CBMC when its memory passes the run's limit. It starts a run only while
the limits of the runs that go on fit in a total. The owner chose this through the question
prompt, after the runs of stdx's proofs left the Mac short of memory.

- A run may hold 4096 MiB, unless its proof sets `.memory_mib` or the driver gets `--memory`. The
  driver lowers the default to the total where the total is smaller, and refuses a limit that the
  user gave over the total.
- The runs hold at most `--memory-total` at once: half of the machine's memory by default. At
  4096 MiB a run, a machine of 32 GiB runs 4 proofs at once.
- Every 100 ms, the driver reads the memory of each run: the physical footprint from
  `proc_pid_rusage` on macOS, and `VmRSS` from `/proc/<pid>/status` on Linux. It adds the output
  that it holds from the run. A run past its limit stops, and its proof is NOT DECIDED.
- Each result line of the report ends with the proof's peak in MiB. It is the largest of the
  system's peak, `ri_lifetime_max_phys_footprint` on macOS and `VmHWM` on Linux, and of each read.
  So the user can set `.memory_mib` from it.

The facts it rests on:

- On 2026-12-17, stdx's proof of `valid_by` at 32 lanes and 35 bytes grew past 2.8 GB with no
  result in 18 minutes. Sapo started one run for each CPU, with no bound on their memory.
- macOS ignores RLIMIT_AS and RLIMIT_DATA. Under a limit of 200 MB of each, a process took
  600 MB.

The alternatives refused:

- `setrlimit(RLIMIT_AS)` on Linux alone. macOS then has no bound, and CBMC's virtual memory can
  pass the limit long before its resident memory does.
- Fewer runs at once, and no stop. One large proof can still fill the machine.
- Half of the machine's memory divided by the runs at once: 1.6 GiB for each run on a Mac of
  32 GiB and 10 CPUs.
- A limit for each run and no total. Ten runs could hold 40 GiB.

What it leaves out:

- A run can pass its limit by what CBMC allocates in 100 ms.
- The memory of the driver itself, and of the Zig build that writes the C.

Amended 2026-12-18, with decision 13. A run is CBMC and the programs that CBMC starts: the C
preprocessor, and Kissat. The driver reads the memory of each one, and the run's memory is their
sum. It finds them from `/proc/<pid>/task/<pid>/children` on Linux, or from the parent of each
process in `/proc` where the kernel has no such file, and from `proc_listchildpids` on macOS. A
run that passes a limit stops whole: SIGSTOP holds CBMC, so that it starts no other program, then
SIGKILL ends each child and CBMC. The peak of a run is the larger of CBMC's own peak and the
largest sum the driver read.

Amended 2026-12-19. A child can exit while the driver reads it. When its parent reaps it after
the open of its `status` or its `stat`, Linux fails the read with ESRCH. The driver then counts no
memory for that child. It reads these files with `read` itself, because the read of `std.Io` maps
no ESRCH. A Debug build of the driver then prints a stack trace.

## 20. The drivers of one user share slots of memory (2026-12-17)

Before a run of CBMC starts, its driver locks one slot file for each GiB of the run's memory limit.
The slots are in Zig's global cache, so every driver of the user shares them. The owner chose this
through the question prompt. Sapo's own `zig build examples` had started three drivers at once,
and each took half of the machine's memory as its total (decision 19).

- `add_proofs` gives the driver `--memory-slots=<global cache>/sapo/memory-slots`. A driver
  locks slots `0..n`, where n is its `--memory-total` in GiB, rounded up.
- A run takes all of its slots or none. The slots replace the driver's own sum of the limits of
  its runs.
- When the next run to report has not started, the slots that it needs belong to other drivers.
  The driver then tries again every 100 ms, and writes once that it waits. After an hour it stops
  with exit status 2.
- The lock belongs to the open file, not to the process: Zig takes it with `O_EXLOCK` on macOS and
  `flock` on Linux. So two runs of one driver exclude each other, and the kernel unlocks the slots
  of a driver that dies.
- An open of a slot file can give FileNotFound. On 2026-12-19 the first open of a build on a new
  macOS runner gave it, when the other drivers of the build started. So the driver tries an open
  at most 3 times. Before each try after the first, it makes the directory again and opens it
  again. A directory that another program removed is made again the same way.

On 2026-12-17, with the slots, one of the three drivers of `zig build examples` waited for the
slots of another.

The alternatives refused:

- Start a run only when the machine's free memory holds its limit. Two drivers can see the same
  free memory at once, and a run grows after it starts.
- Make the drivers of one build wait for each other. Two builds still run at once.

What it leaves out:

- A slot holds 1 GiB, so a run with a limit of 300 MiB holds a whole slot.
- A large run can wait while small runs take each slot that comes free.
- Two users, or two global caches of Zig, share no slots.
- CBMC that outlives a driver that died holds memory that no slot counts.
- A driver that makes the directory again does not see the locks of the drivers that still hold
  slots in the removed directory.

## 21. Loop invariants (2026-12-17)

A loop invariant lets CBMC prove a loop for every count of passes, as Kani's
`#[kani::loop_invariant]` does. The owner chose this gap among four, and made three rulings:

- The invariant is in the proof's options: `.loop_invariants = &.{sapo.loop_invariant(function,
  holds, .{ .loop, .values, .modifies })}`. The code under proof does not import Sapo, so a
  library such as stdx keeps its proofs out of its own code (stdx INV-14).
- The invariant is a Zig function `holds` that gives a `bool`, and the driver checks that it is
  pure. CBMC's own check refuses each call in an invariant, so the driver passes
  `--disable-loop-contracts-side-effect-check`. Then the driver's check is the one that holds:
  CBMC did not catch a write to a global from `holds`.
- The memory that the loop writes through a slice or a pointer is in `.modifies`. The driver
  finds the locals that the loop writes from the C.

The driver makes a contract for CBMC's DFCC from each invariant, and runs the steps of design §10.
On 2026-12-17, a count of every `u32` proved in 2 s and 113 MiB, with no `.unwind`. A wrong base,
a broken step and a missing `.modifies` each failed at their Zig line.

The alternatives refused:

- A call in the loop, as `sapo.invariant(...)`. The code under proof would import Sapo.
- The invariant as C text in the options. Zig would not check its types, and it would name C
  locals.
- `.modifies` that DFCC infers. Its write set missed the writes through zig.h's helpers, such as
  `zig_addo_u64(&t6.f0, ...)`, and the writes to the elements of a slice.
- A rewrite of the C by Sapo that gives the loop's locals any value. It cannot check that the loop
  writes only its own memory.

What it leaves out:

- A loop inside a loop with an invariant needs an invariant of its own.
- `holds` cannot call through a pointer or use an atomic, and a recursive call in it can get a
  nondeterministic write set (design §11).
- A multiply in an invariant can make the SAT solver slow: a multiply of two 64-bit values did not
  end.
- Kani's `old` and loop `decreases` clauses have no equivalent. Decision 47 adds `.decreases`.

On 2026-12-19 the owner renamed the check of a loop invariant from `invariant` to
`loop_invariant`. The rule of a type has the check `type_invariant` (decision 32). So each name
says which invariant failed. v0.1.0 prints `[invariant]`, so the change breaks its report.

## 22. `modifies` and `old` in a contract (2026-12-17)

A spec states the memory that its function may write, as Kani's `#[kani::modifies]` does. Its
`ensures` sees values from before the call, as Kani's `old` gives them. Before, a stub gave any
value to each value that a mutable argument reached, and nothing checked what the function
wrote. The stub of a function that wrote a global was not sound (decision 15).

The owner made three rulings:

- `modifies` is a `pub fn` of the spec. It takes the arguments, and gives a tuple of mutable
  pointers and slices. A place can be an argument, a field, a part of a slice or a global.
- A contract with no `modifies` lets its function write only its own locals, as in Kani. So CBMC
  checks each contract, and a function that writes through a pointer needs `modifies`.
- `old` is a `pub fn` of the spec. It takes the arguments before the call, and gives a value of
  any type. `ensures` takes that value after the result.

`check` writes the places to a global before the call. The driver writes a C contract whose
assigns clause reads that global, and `goto-instrument --dfcc --enforce-contract` checks each
write of the function against it (design §9). The stub needs no change to CBMC: it gives any
value to each place in Zig.

- `.contract` takes `<contract>.checked`, a `sapo.ContractCheck`, in place of `&<contract>.check`.
  From a pointer to `check`, the proof root cannot reach the function or the places.
- A global carries the places, because a C contract has the parameters of its function and no
  more. DFCC reads the assigns clause when the call starts.
- DFCC checks one call of the function in each proof, and refuses a recursive call. The report
  names both `[contract]`.
- The value of `old` holds only what `old` copies, so its memory has a bound.

The alternatives refused:

- Names of parameters, as loop invariants name `.modifies`. A name cannot reach a field or a
  global, and the driver would have to write the stub's writes in C.
- A contract with no `modifies` that lets its function write each mutable argument, as before.
  Nothing would check a write to a global.
- An `ensures` that takes copies of the values behind each pointer argument. A slice has no bound
  on its length, so the copies would have no bound on their memory.
- The clauses as C text for DFCC's own `--replace-call-with-contract`. Zig would not check their
  types.

This work found a fault in the call trail of a failure. DFCC's library, and CBMC's `memset`, show
a call and hide its return, so the trail held calls that had ended. The driver now keeps each
hidden call and return, and leaves out CBMC's own functions (design §10).

The write-set unwind of design §10 counts the places of loop contracts alone. DFCC unwinds its
own loops over the places of a function contract, and a mutation that left them out changed no
verdict.

## 23. Sapo's build fetches CBMC and Kissat for the host (2026-12-18)

Before, a user installed CBMC 6.11.0 and put `cbmc` on PATH, and Kissat too for a proof that chose
it. CBMC has no release for macOS, and its releases for Linux are Debian packages. So a first
proof took more steps than `zig fetch`.

Decision 60 adds Z3 to each bundle, and its version to the name of the bundle and of the release.
Decision 64 gives CBMC a change, and adds `sapo1` to the name. Decision 66 gives it a second one, and
the name then has `sapo2`.

The owner made four rulings, through the question prompt:

- Sapo's CI builds a bundle for each of three machines: x86-64 Linux, arm64 Linux and arm64
  macOS. A bundle holds `cbmc`, `goto-cc` and `goto-instrument` of CBMC 6.11.0, with MiniSat and
  CaDiCaL linked in, and Kissat 4.0.4.
- The bundles are files of a release of Sapo. `.github/workflows/bundle.yml` builds them with
  `tools/cbmc_bundle.sh` when a person starts it, and names the release
  `bundle-cbmc-<version>-kissat-<version>`. It refuses a tag whose release holds a file: a run
  again would replace a file whose hash `build.zig.zon` pins, and each fetch of it would fail.
  So a new bundle needs a new tag.
- `build.zig.zon` pins each bundle by its hash, as a lazy dependency. A build fetches the bundle
  of its host alone, and only when it uses it.
- A `cbmc` on PATH comes first. `add_proofs` fetches the bundle only when PATH holds no `cbmc`
  and the options name no `.cbmc`. The build then takes Kissat from the bundle too, unless the
  options name `.kissat`.

How the script builds a bundle:

- It clones each source at its tag, and stops when the commit is not the one it pins. CBMC's
  build downloads MiniSat and CaDiCaL, and checks the hash of each one.
- On Linux it compiles with `zig cc` for glibc 2.28, and links libc++ into each program. So a
  program needs glibc 2.28 or newer, and no C++ library of the host. A check refuses a program
  that needs more.
- On macOS it compiles with Xcode's clang for macOS 11, the first macOS for arm64. Since Z3 joined
  the bundle, it compiles for macOS 13.3 (decision 60).
- Each compiler adds `-Wno-error` last. CBMC sets `-Werror`, and a newer compiler than its own
  CI's gives new warnings.
- Before it writes the archive, the script runs each program with `--version`, and CBMC proves a
  small claim with each solver. The workflow then runs `zig build test examples` with the programs
  of the bundle on PATH.
- The workflow `examples` runs `zig build test examples` on the three machines, on each push to
  main and each pull request. No runner holds a `cbmc`, so each proof runs on the bundle.
- `tools/bundle_check.sh` runs the proofs of a project that depends on Sapo, with a `cbmc` on
  PATH and with none. Each run must take CBMC from where this decision says. The workflow
  `bundle check` runs it on the three machines, on each push to main and each pull request, with
  no cache of packages, so each run downloads the bundle as a user's first build does.

A bundle holds no C preprocessor. The `zig cc` of the build reads the C (decision 25), so a host
needs no gcc. The driver checks that its `gcc`, which runs `zig cc`, starts before the first proof
(design §7).

The alternatives refused:

- CBMC's own releases. They hold a Debian package for each Linux machine and nothing for macOS,
  and Zig cannot unpack a Debian package.
- A build of CBMC from source in each user's build, with Zig's build system. CBMC is about 900
  files of C++, with parsers that flex and bison write. The first build of each user would take
  many minutes, and Sapo would keep a second build of CBMC.
- A bundle that comes before PATH. A user who installed CBMC would fetch a bundle that the build
  does not use.
- musl in place of glibc, for programs that need no C library of the host. musl's `malloc` is
  slow for a program that allocates as much as CBMC does. Sapo did not measure this.
- Bundles for x86-64 macOS and for Windows. The owner chose the three machines above.

Amended 2026-12-23 by the owner: no workflow runs on macOS. GitHub rarely has a free macOS runner,
and a job waited for hours or ended with no run.

- The workflows `examples` and `bundle check` run on x86-64 Linux and arm64 Linux.
- The workflow `bundle` builds the two Linux bundles. A person builds the bundle of arm64 macOS on a
  Mac with the same script, and adds it to the release. Sapo still has the three bundles.
- On a Mac, a person runs `zig build test examples` and `tools/bundle_check.sh` before a release. A
  change that breaks Sapo on macOS alone stays unseen until then.

Amended 2026-12-26 by the owner: with a `cbmc` of the user, the build takes Z3 from the bundle when
PATH holds no `z3`. Before, such a user had to install Z3 too, and a proof with `.solver = .z3`
stopped the run.

- The build looks for each solver on its own: the option of `add_proofs`, then PATH, then the bundle.
  When CBMC comes from the bundle, its solvers still come before those on PATH.
- Kissat follows the same rule. It had the same gap, and one function chooses both.
- The cost: a user with a `cbmc` and without one of the solvers fetches the bundle once, also when no
  proof chose that solver. The build cannot know the solver of a proof before it compiles the proof. A
  user with no network names the program in the options, as `.z3 = "z3"`, and the build fetches nothing
  for it.
- `tools/bundle_check.sh` runs the proofs with a `cbmc` alone on PATH, and each one must pass.

## 24. The driver runs the C preprocessor, without `-m64` (2026-12-18)

Decision 25 amends this decision on the same day. The driver still runs its own step with CBMC's
arguments, but `zig cc` is the preprocessor, through a `gcc` that the driver writes. So the C no
longer keeps the macros of its host.

Before, CBMC 6.11.0 ran `gcc -E` itself, because the driver passes `--os linux`. For `--arch
x86_64` it gives gcc `-m64`, and a gcc for arm64 refuses that flag. So on an arm64 Linux host,
each x86-64 proof stopped with `gcc: error: unrecognized command-line option '-m64'`. x86-64 is
the default architecture (decision 7). The first run of the workflow `bundle check` found it.

Now `preprocess.zig` runs `gcc -E` with each argument that CBMC 6.11.0 gives gcc, in CBMC's order,
but `-m64` (design §7). It writes the result to a `.i` file for each proof. CBMC reads a `.i` file
with no preprocessor of its own, and goto-cc does too in the steps of design §10.

- On an x86-64 host, `-m64` is gcc's default. On x86-64 Linux, each `.i` file of the examples was
  the same, byte for byte, as the file that `cbmc --preprocess` writes. The text that the driver
  adds was the one difference: the stand-in call of a stub's macro, and the C contract of a
  function.
- The preprocessor keeps the macros of its host. On an arm64 host, the C of an x86-64 proof sees
  `__aarch64__` beside CBMC's `__x86_64__`. That was already true on macOS, whose clang takes
  `-m64` and stays on arm64. zig.h reads `__aarch64__` first: for `zig_trap`, and for the form of
  `f128` when the compiler has no 128-bit float. CBMC models the architecture of `--arch` on each
  host.
- `cbmc_steps.zig` runs the preprocessor and CBMC as steps of one proof. Each step runs under the
  proof's memory limit, and the steps share its time limit (decisions 11 and 19).

The bundle workflow did not show the failure. Its step piped `zig build` into `tee`, and the
shell gave the status of `tee` alone. Each step of `bundle.yml` and `bundle_check.yml` now runs in
`bash`, which GitHub starts with `-o pipefail`.

The alternatives refused:

- A `gcc` that the driver puts first on CBMC's PATH, which drops `-m64` and runs the real gcc. The
  driver would write a program for each run, and the arguments would still be CBMC's to choose.
- `zig cc -E -target <architecture>-linux-gnu`. It gives the C the macros of its architecture on
  each host, and needs no gcc. But zig.h then takes clang's branches on Linux, where it takes
  gcc's now. That can change a verdict on x86-64 Linux, and Sapo did not measure it.
- Proofs for the host's architecture alone. The default architecture would change with the host,
  so the same proof would check another program.

## 25. `zig cc` reads the C, through a `gcc` that the driver writes (2026-12-18)

Decision 24 fixed the C of each proof, but not the C of CBMC's own library. CBMC, goto-cc and
goto-instrument 6.11.0 run `gcc -E` on their models of the C library, such as `memset` and
`memcpy`, and on the C library of DFCC. They give that gcc `-m64` for `--arch x86_64` too. On arm64
Linux, CBMC then said `no body for callee memset`, and goto-instrument stopped. The first run of
the workflow `examples` found it. They also run gcc twice in each run to learn its version.

Now the driver writes `zig-cc/gcc` into its work directory: a shell script that runs `zig cc
-target <architecture>-linux-gnu` with its arguments. The driver puts that directory first on the
PATH of each step, and runs the script for its own step too (design §7). `add_proofs` gives the
driver `--zig`, the zig that runs the build.

- No step runs the host's gcc, so a host needs no gcc and no Xcode command line tools. The
  workflow `examples` and `tools/bundle_check.sh` put a gcc that fails first on PATH, and each
  proof passes.
- The C is the same on each host, because `zig cc` holds the headers of each target. The C of an
  x86-64 proof no longer sees `__aarch64__` on an arm64 host.
- CBMC needs answers to its version probes. On x86-64 Linux, with `zig cc` for the C and no gcc
  for the probes, CBMC could not parse `zig_f16` in any proof. The driver's `gcc` answers the
  probes too.

Before the change, `tools/preprocessor_compare.py` of commit a0801c5 ran each `sapo verify`
command of `zig build examples` three ways: with the host's gcc, with a gcc that drops `-m64`, and
with a gcc that runs `zig cc`. Runs 50232097339 and 50233583122 of the workflow `preprocessor
compare` compared the second and the third way on 30 runs of each machine:

| Machine | Reports that differ | What differs |
| --- | --- | --- |
| x86-64 Linux | 2 | the inputs of two varint counterexamples |
| arm64 Linux | 4 | the inputs of two varint counterexamples, and the order of two failed properties in two runs of `loop_invariant.zig` |
| arm64 macOS | 2 | the inputs of one varint counterexample, and the order of two failed properties |

Each proof gave the same verdict, and each failed property the same line. The C text differs, so
the solver reads another formula and can give other inputs. The host's gcc failed 13 of the 30
runs on arm64 Linux, for the reason above. The tool and its workflow left with this change.

A report can change for the same proof: the inputs of a counterexample, and the order of the
failed properties.

The alternatives refused:

- A `gcc` first on PATH that drops `-m64` and runs the host's gcc. It worked on each machine, but
  each host still needed gcc, and the C still took the macros of its host.
- The host's gcc for the version probes and `zig cc` for the C. The probes then describe a compiler
  that does not read the C.

## 26. `sapo.allocator`: an allocator whose each allocation can fail (2026-12-18)

**Ruled** on 2026-12-18. The owner took the proposed answer of rulings 1 to 4 at its end. The
owner did not rule on 5, and Sapo follows its proposal. `src/sapo_allocator.zig` holds the
allocator, and the driver's prelude gives its three externs a body. `free` checks the length
alone: CBMC keeps no alignment of an object, and gives each object an address that 2^48 divides,
so `alloc` asserts the alignment that its caller asks for. CBMC 6.11.0's `malloc` can return null
by default, and a replay cannot make it fail. So the prelude assumes that it does not, and each
failure of an allocation comes from `sapo.any`.

CBMC runs each proof with `--memory-leak-check`, and the report names its check `[leak]`, at the
line of the proof (ruling 3). For ruling 5, Sapo reads "outside `sapo.zig`" as outside the
allocator's file and Zig's standard library. `std.mem.Allocator` calls the allocator, so the
first frame outside Sapo alone is in `std` and names no line of the user's. The report puts each
check that fails inside the allocator, the double free among them, at that caller. Each input
that the allocator takes from `sapo.any`, which says whether an allocation fails, is at the line
of that caller too.

Zig code takes its allocator as an argument, and each allocation can return `error.OutOfMemory`.
A test reaches few of those paths, and a bug there is common. Kani models the heap of Rust and
finds a use after free and a double free. Sapo has no model of the heap.

The proposal:

- `sapo.allocator` is a `std.mem.Allocator`, as `std.testing.allocator` is.
- Its `alloc` fails when `sapo.any(bool)` is true, so CBMC proves the proof for each subset of
  the allocations that fail. The choice comes from `any`, so a replay makes the same choices.
- Each allocation is an object of CBMC's own `malloc`, and `free` calls CBMC's `free`. CBMC then
  finds a use after free and a double free. With `--memory-leak-check`, it finds a leak.
- `free` checks that its length and its alignment are those that `alloc` gave, as Zig's
  `DebugAllocator` does.
- In a replay, `sapo.allocator` passes each call that does not fail to `std.testing.allocator`,
  which finds a leak and a double free natively.

On 2026-12-18, a spike held such an allocator in a proof file, with no change to Sapo. It ran
on x86-64 Linux with CBMC 6.11.0. The leak and the last two rows ran by hand, on the driver's
`.i` files, with `--memory-leak-check` and a body for the two builtins of item 1 below.

| Proof | Result |
| --- | --- |
| A read after `destroy` | `dereference failure: deallocated dynamic object`, at the Zig line of the read |
| `destroy` twice | `double free`, at the line of the allocator's call of `free` |
| An allocation with no `destroy` | `dynamically allocated memory never freed`, at `__CPROVER__start`, with no Zig line |
| An address of an allocation, modulo 16, 4096 and 2^40 | 0 each time: CBMC gives each object an address that each of these alignments divides |
| Three appends to a `std.ArrayList(u8)` | Fails at the `@memcpy` of `array_list.zig:1236`, as item 2 below tells |

So the allocator needs two fixes of the driver first. Each one changes verdicts of today, for a
proof with no allocator too:

1. Each call of `std.mem.Allocator` reaches `@returnAddress()`, which zig.h writes as
   `__builtin_return_address`. CBMC has no body for it, so the proof fails at `[no-body]`. That
   is true of a `std.heap.FixedBufferAllocator` today. The driver can give
   `__builtin_return_address` and `__builtin_extract_return_addr` a body that returns 0.
   Decision 27 does this.
2. Zig's check that the two slices of a `@memcpy` do not overlap compares their pointers with
   `>=`. C gives no order to the pointers of two objects, so CBMC reports `same object violation`,
   and the check itself can fail. A proof that copies a length that it leaves free, between two
   arrays on the stack, fails today. The driver can rewrite the check so that two objects never
   overlap, with `__CPROVER_same_object`, and compare the offsets of one object. Decision 28
   compares the addresses of the two pointers in its place.

The rulings asked:

1. The name and the shape. Proposed: the constant `sapo.allocator`. The alternative is a function
   that takes options, such as `sapo.allocator(.{ .fails = false })`.
2. Whether each allocation can fail. Proposed: yes. A proof that needs memory then handles
   `error.OutOfMemory` as its code does. The alternative is a second allocator that never fails.
3. Whether a leak fails the proof. Proposed: yes, at the line of the proof, as `[leak]`.
   `std.testing.allocator` fails a test that leaks.
4. What `resize` and `remap` do. Proposed: each refuses, so the caller allocates and copies. A
   path where a resize succeeds in place is then not proved. The alternative lets a resize to a
   smaller length succeed when `sapo.any(bool)` is true.
5. Where the report puts a double free. Proposed: at the line of the caller that frees, the first
   frame of the trace outside `sapo.zig`.

The alternatives refused:

- An allocator over a fixed buffer, in Zig. A freed buffer stays valid memory for CBMC, so it
  finds no use after free and no double free.
- Zig's `DebugAllocator`. It asks the operating system for pages, and a proof build is
  freestanding.
- `std.testing.FailingAllocator` with an index of failure from `sapo.any`. It fails the one call
  at that index, not each subset of the calls, and it needs an allocator under it.

## 27. A body for each builtin of zig.h that gives an address (2026-12-18)

zig.h writes `@returnAddress()` as `__builtin_extract_return_addr(__builtin_return_address(0))`
and `@frameAddress()` as `__builtin_frame_address(0)`, for a C compiler that has the builtins.
`zig cc` has them (decision 25). CBMC 6.11.0 has no body for any of the three, so a proof that
reached one failed at `[no-body]`. Each call of `std.mem.Allocator` reaches `@returnAddress()`.
So each proof that allocated failed, also over a `std.heap.FixedBufferAllocator`.

Now the prelude of the driver gives each builtin a body (design §5). Each address is 0, and
`__builtin_extract_return_addr` gives its argument back. zig.h writes 0 for both addresses when
a C compiler has no such builtin, so the C backend already gives these values. Zig's `std` passes
a return address to an allocator or to a stack trace, and reads a frame address only to walk the
stack.

`examples/memory.zig` allocates with a `FixedBufferAllocator`, and requires each address to be 0.

The alternatives refused:

- Any address, from a local that the code does not set. A proof that reads an address would then
  hold for each value. But no value of CBMC is the address of code, and a stack trace from one
  reads memory that CBMC does not hold.
- A `-D` flag that gives the macro `zig_return_address()` the value 0. zig.h defines the macro, so
  its definition replaces the flag's.

## 28. An order of two pointers compares their addresses (2026-12-18)

Zig orders two pointers by their addresses. Its check that the two slices of a `@memcpy` do not
overlap orders them so: the copy passes when one slice starts at or after the end of the other. C
orders only two pointers into one object. CBMC 6.11.0 compares the offsets of two pointers alone,
also with `--no-pointer-check`. So CBMC reported `same object violation`, and the check failed for
a copy between two arrays, of a length that the proof left free. Each `std.ArrayList` that grew by
a copy failed the same way.

Now the driver writes each such comparison as a comparison of addresses (design §5):
`t8 = t13 >= t14;` becomes `t8 = (uintptr_t)t13 >= (uintptr_t)t14;`. An operand is a pointer
when it is a local or a parameter of a pointer type, or a cast to a pointer type. On 2026-12-18,
with 16 object bits, CBMC gave each object an address that 2^48 divides, and added the offset of a
pointer into it. So two objects do not overlap, and two pointers into one object compare by their
offsets, as before.

`examples/memory.zig` copies between two arrays, between the two halves of one array, and in an
`std.ArrayList` that grows. A copy between two slices of one array that overlap still fails.

The alternatives refused:

- `__CPROVER_same_object` in the check of `@memcpy`, as decision 26 proposed. The driver would
  read the check across several statements, in the order that the C backend writes them. A
  comparison is one statement, and its rewrite also holds for a comparison of two `[*c]` pointers.
- A rewrite of the comparisons of pointer locals alone. The check of a copy from a string literal
  casts the literal's address to a pointer type in the comparison itself.

## 29. A check that fails decides a proof (2026-12-18)

The owner ruled on 2026-12-18 that a proof with a check that fails is FAILED, also when CBMC
leaves other checks undecided. Before, one undecided check made the proof NOT DECIDED.

CBMC 6.11.0 leaves checks undecided after a read of freed memory. It reports the read as
`dereference failure: deallocated dynamic object`. The other checks of that read, and each check
of the value that the read gave, get the status UNKNOWN. A check later in the proof that does not
read that value gets a status. So a proof of a use after free that sets `should_fail` was NOT
DECIDED, and the run exited 1. The spike of decision 26 found it.

The report still writes each undecided check of a failed proof, marked `(not decided)`. A proof
whose checks hold or are undecided stays NOT DECIDED: an undecided check can hide a failure.

The owner also ruled on 2026-12-18 that the report leaves out an undecided check at the path and
the line of a check that fails. Each undecided check of a failed read named the line of the
failure again, so it told the reader nothing new. The verdict does not change.

The alternative refused: NOT DECIDED for each proof with an undecided check, and a limit in
decision 26 that a proof of a use after free cannot pass. The failure that CBMC reports is a
counterexample with its inputs, as each other failure is.

## 30. Line coverage of a proof (2026-12-18)

**Ruled** on 2026-12-18. The owner took the proposed answer of rulings 1, 3 and 4 at its end, and
for ruling 2 the alternative: the report lines and an LCOV file too. `src/driver/coverage.zig`
runs CBMC's mode of coverage, and `src/driver/report_coverage.zig` writes the report and the file.
[`examples/coverage.zig`](../examples/coverage.zig) shows each ruling.

What the build does:

- `add_proofs` with `.coverage = true` gives the driver `--coverage=<file>`, with the file
  `zig-out/coverage/<proof file>.<architecture>.lcov`.
- After each proof's run, the driver runs CBMC a second time, with `--cover location`, on the
  preprocessed C or on the goto program that the first run read. The second run takes the
  proof's limits of time and memory again, in the same slots of memory.
- The second run leaves out `--trace` and `--memory-leak-check`. CBMC refuses
  `--unwinding-assertions` in this mode, so the run leaves it out too, and a line past a loop
  bound is not reached.
- Coverage does not change a verdict or the exit status. When the second run gives no goals, the
  report says so in one line, and the run goes on.
- The LCOV file holds one record for each proof and each file, with the proof's name as its test
  name.

The proposal wrote a cover as `(void)(c);` in a run of coverage. The driver passes
`--no-assertions` in its place, which drops each assertion and so each cover. A line that holds
only a cover then holds no instruction, and is neither reached nor not reached. Each check of
Sapo still holds, since the driver writes an assumption after each assertion. The C of the two
runs is then the same file.

A proof that replaces a function with its contract's stub does not run the function's body
(ruling 4), so the report gives each line of that body as not reached. A proof that checks the
contract runs the body.

Each line of the report and each record of the file is of a `.zig` file outside Zig's standard
library and outside Sapo (ruling 3). Sapo's files are the files under the directory of the
module `sapo`'s root, `sapo.zig`. Zig's files are the files under `std` in the library directory
of the Zig that built the proofs.

The proposal follows.

A proof that passes can check less than its author thinks. An `assume` can remove the inputs that
reach a branch, and a loop bound can stop a loop before a line. Kani has a `--coverage` option
for this. Sapo shows nothing of it today.

The proposal:

- When the caller asks for coverage, the driver runs CBMC a second time for each proof, with
  `--cover location`. CBMC gives a goal to each basic block of the C, and it names the Zig lines
  of each block from the `#line` that the driver writes before each statement.
- A line is reached when some block that holds it is reached. A line is not reached when blocks
  hold it and CBMC reaches none of them. A line that no block holds, such as a comment or an
  `} else |_| {`, is neither.
- The report gives the lines of each `.zig` file outside Zig's standard library and outside Sapo.
- Coverage does not change a verdict or the exit status.

In this mode, CBMC turns each assertion into an assumption. So a line is reached when some input
reaches it with each check before it holding. A line after a check that fails for each input is
not reached. Sapo writes a cover as `__CPROVER_assert(!(c), ...)`, which this mode turns into
`assume(!c)`. That cuts each path where the cover's condition holds, so in a run of coverage the
driver writes a cover as `(void)(c);`, which keeps the cover's line in its block. CBMC also
refuses `--unwinding-assertions` in this mode, so a line past a loop bound is not reached.

On 2026-12-18, a spike ran the location mode on the `.i` files of seven proofs, on x86-64 Linux,
with CBMC 6.11.0 and MiniSat. Each time is of one run, on a machine that other work shares.

| Proof | Plain run | Run of coverage | Lines of the proof's file not reached |
| --- | --- | --- | --- |
| `proof_ring_acts_as_the_model` | 0.43 s | 0.43 s | none, once the covers were taken out |
| `proof_lower_bound_matches_a_linear_scan` | 0.70 s | 0.59 s | none |
| `proof_decode_gives_back_the_encoded_value` | 0.59 s | 0.53 s | 41, an `unreachable`, and 59, a `return null` |
| `proof_decode_accepts_one_form_of_each_value` | 4.56 s | 4.49 s | 41, the `unreachable` |
| `proof_connection_keeps_its_order` | 0.25 s | 0.27 s | none |
| `proof_append_moves_the_list` | 0.87 s | 0.84 s | none, once the cover was taken out |
| `proof_copy_pair_fixed_frees_each_copy` | 0.61 s | 0.61 s | none |

With the covers in place, the ring proof did not reach lines 82, 83 and 87, and the append proof did
not reach line 20. Each of those lines is at a cover or after one. The run of coverage also worked
on the goto program of a proof with contracts, `proof_fill_contract`, in 0.27 s.

Most blocks that CBMC does not reach are the branches of checks that hold, such as the branch of
an overflow. Each such branch shares its line with a block that runs, so it does not make a line
not reached.

The rulings asked:

1. How a caller asks for coverage. Proposed: a field `.coverage` of the options of `add_proofs`,
   and the driver's argument `--coverage`. A dependent's build can then give it a flag such as
   `-Dcoverage`. The alternative is a field of `sapo.Options`, for one proof.
2. What the report writes. Proposed: after each proof, one line for each file, such as
   `proofs.zig: 36 of 39 lines reached`, and then each line that is not reached as
   `proofs.zig:82: note: [coverage] no input reaches this line`. A note never fails a run. The
   alternative also writes an LCOV file, which editors and coverage services read.
3. Which files the report gives. Proposed: each `.zig` file outside Zig's standard library and
   outside Sapo. The alternatives are the proof's file alone, or each file, Zig's included.
4. What a line of a function that a contract replaces shows. Proposed: not reached, as CBMC
   gives it. That function's body does not run in that proof.

The alternatives refused:

- A cover of the driver's own before each statement, in the plain run. Its checks stay
  assertions, so a line after a failed check can still be reached. But the binary search proof
  took 36.67 s in place of 0.77 s, and each other proof took up to 3.8 times as long.
- Coverage of each block, with lines that are partly reached. The branch of each check that
  holds would make most lines partly reached.

## 31. Automatic proofs of a module's public functions (2026-12-18)

**Ruled** on 2026-12-18. The owner took the proposed answer of rulings 1 to 4 at its end.
`src/sapo_automatic.zig` makes the proofs, and [`examples/automatic.zig`](../examples/automatic.zig)
proves [`examples/automatic_bytes.zig`](../examples/automatic_bytes.zig) with one declaration.

What the build does:

- `sapo.automatic(module, options)` gives a type. A proof file declares it as `pub const <set>`,
  in the file or in its `pub const proofs`. Each proof's line of the manifest ends
  `automatic=<set>/<function>`.
- The proof root exports `sapo_skipped`: a line for each function that a set skips, with the
  reason. The driver writes `sapo: automatic_<function>: skipped, since <reason>` before the
  proofs, when the arguments name no proof. A skipped function is not a proof of the count.
- Before it makes argument `n`, the proof calls the empty C function `sapo_argument_<n>`, and it
  calls `sapo_argument_0` before the call. The report names an input after a marker of an
  argument as `at argument <n> of <function>`. An input after the call, such as one of
  `sapo.allocator`, keeps the line of its caller.
- The proof is Sapo's code. So the calls of a failure end at the function, and a leak names the
  line of the function's declaration.
- The replay test calls `<set>.proof("<function>")`.
- `.exclude` excludes each alias of the names that it gives. These stop the build with an error:
  a name of `.exclude` that the module does not declare, two sets that prove one name,
  `.slice_len_max = 0`, and a set outside the `proofs` of a file that declares `proofs`.

Zig 0.16.0 makes a function generic when it returns a type or takes a `comptime` parameter. The
reason of the first is "it returns a type", and of the second "it is generic".

On 2026-12-18, the build ran a set of `std.ascii` on the machine of the spike. It gave 27 proofs
in 25 s: 24 PROVED and 3 FAILED. The 4 leaks of the spike are gone, since the proof frees a
returned slice. The failures are the precondition of `lowerString` and of `upperString`, and the
overflow of `findIgnoreCasePosLinear`.

The proposal follows.

A user writes each proof of Sapo by hand. Kani's `autoharness` writes a harness for each function
whose arguments it can make, and checks that no input makes the function panic. Sapo can do the
same when Zig compiles the proofs: `@typeInfo` gives the public declarations of a module and the
type of each parameter of a function.

The proposal:

- A proof file declares `pub const <name> = sapo.automatic(<module>, .{...});`. The proof build
  then makes one proof for each public function of the module that it can call, named
  `automatic_<function>`.
- The proof calls the function once, with any value for each parameter, and drops the result. It
  fails where a check of the function can fail. An error that the function returns is a result.
- Sapo makes a parameter of each of these types:
  - a type that `sapo.any` gives a value of;
  - a pointer `*T` or `*const T` to such a value;
  - a slice `[]T` or `[]const T` of such values, of any length up to `.slice_len_max`;
  - `std.mem.Allocator`, which takes `sapo.allocator`. The proof frees a slice that the function
    returns, since the caller owns it.
- Sapo skips a generic function, a function with a `comptime` parameter, a variadic function, a
  function that returns `noreturn` or a `type`, and a function with a parameter of another type.
  The report lists each function that it skips, with the reason.
- A name that holds the function of an earlier name, such as a deprecated alias, takes no proof.
- The options are `.unwind`, `.slice_len_max`, `.exclude`, a list of names, and the other options
  of a proof.
- An input names its argument, as `argument 2 of findIgnoreCasePosLinear`. `@typeInfo` gives no
  parameter names. A replay test calls `<name>.proof("<function>")`.

On 2026-12-18, a spike built the proposal in a scratch tree and ran it on two modules of Zig
0.16.0's standard library, on x86-64 Linux, with CBMC 6.11.0 and MiniSat. It took `.unwind = 8`
and `.slice_len_max = 4`. Each time is the sum of one run of each proof, on a machine that other
work shares.

| Module | Functions | Proofs | PROVED | FAILED | NOT DECIDED | Time |
| --- | --- | --- | --- | --- | --- | --- |
| `std.ascii` | 32 | 27 | 22 | 5 | 0 | 22 s |
| `std.unicode` | 50 | 41 | 15 | 16 | 10 | 370 s |

The 21 failures:

- 4 come from 3 panics of Zig 0.16.0's standard library. `calcWtf16LeLen` fails as
  `calcUtf16LeLen` does. A native test gives each panic again:
  - `std.ascii.findIgnoreCasePosLinear("a", 0, "abcd")` overflows at
    `haystack.len - needle.len`.
  - `std.unicode.calcUtf16LeLen("\xc4")` slices past the end of a cut sequence.
  - `std.unicode.wtf8ToWtf16Le(&out, "\x47\xe0\x96\x96")` stops at a `catch unreachable`:
    `wtf8ValidateSlice` takes the overlong form `e0 96 96`, and `wtf8Decode` refuses it.
- 13 are preconditions that the function states in its documentation or in a
  `std.debug.assert`, such as `output.len >= ascii_string.len` of `std.ascii.lowerString`. A user
  excludes such a function, or writes its proof with the matching `sapo.assume`.
- 4 are leaks of the slice that a function returns to its caller, such as
  `std.ascii.allocLowerString`. The spike did not free a returned slice, and the proposal does.

The column Functions counts each public function, and the column Proofs each function that took
a proof. The 10 proofs that CBMC did not decide are conversions between UTF-8 and UTF-16, which
passed the memory limit of 4096 MiB. Three proofs of `std.ascii` named an alias of an earlier
function, and the C backend wrote no symbol for them. The spike then gave each function one proof.
The walk of `std.unicode` passed Zig's quota of 1000 backward branches at compile time, so the
walk raises it. In the spike, the report gave each input at a line of the C, and not at a Zig
line.

The spike also found two faults of Sapo, which main fixes. The C backend writes a manifest of 4096
bytes or more as a list of characters (design §3). CBMC misreads a digit after an octal escape
(design §7), so the proof of `std.unicode.utf8ValidateSlice` failed on a check that holds.

The rulings asked:

1. Where a user asks for the proofs. Proposed: a declaration of a proof file,
   `sapo.automatic(module, options)`, beside the proofs that the user writes. The alternative is
   a field of `add_proofs`, `.automatic = &.{module}`, with no proof file.
2. Which functions. Proposed: the public functions of the module. The alternative also proves the
   public functions of each public struct type that the module declares, such as a method that
   takes `*Self`. That method then gets a `Self` with any value in each field, which can break
   the type's own invariants.
3. What a failure does. Proposed: an automatic proof that fails, fails the run, as each other
   proof does. The user excludes the function or writes its proof. The alternative prints each
   failure as a note, and the run exits 0.
4. The default bounds. Proposed: `.unwind = 8` and `.slice_len_max = 4`. The alternative takes no
   `.unwind`, as a proof that a user writes does, and the time limit stops a loop that does not
   end.

The alternative refused: a program that writes the Zig of each proof into the tree. Its proofs
go out of date when the module changes. The walk at compile time makes them again at each build.

## 32. A type that states how Sapo makes its values (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of rulings 1 to 4 at its end.
`src/sapo_type.zig` reads the declarations of a type, and
[`examples/type_values.zig`](../examples/type_values.zig) proves the types of
[`examples/type_values_ranges.zig`](../examples/type_values_ranges.zig).

What the build does:

- `sapo.any(T)` calls `T.sapo_any()` when `T` declares it. It assumes `T.sapo_invariant` of each
  value of a struct, an enum or a union that declares it, also of a packed struct. The rule can
  take a `T` or a `*const T`.
- A `sapo_any` or a `sapo_invariant` of another type stops the build with an error. Zig gives Sapo
  no private declaration of another file, so each one is `pub`. A build that does not call
  `sapo_any` does not need the module `sapo`.
- `sapo.any_new_slice(T, len_max)` calls the extern `sapo_new_memory`, whose body in the prelude
  is `__CPROVER_allocate`. A replay takes the memory from a buffer of 64 KiB,
  `replay_memory_bytes_max`, and panics when a proof needs more. A `T` with no bits stops the
  build with an error.
- After the call, an automatic proof checks the rule of the value at each pointer argument that
  is not `const`, and of the result. It reads the payload of an optional or of an error union.
- The check calls an extern with the prefix `sapo_invariant_` and the message in hexadecimal, as
  `sapo.assert` does. Its message is `<function> breaks the invariant of argument <n>`, or
  `<function> gives a result that breaks the invariant of its type`.
- The check is `[type_invariant]`, and a loop invariant has the check `[loop_invariant]`
  (decision 21 as amended on 2026-12-19). The owner chose the two names over one `[invariant]` for
  both, so that each name says which invariant failed. The report gives the check at the line of
  the function, with no call, and writes its replay.

On 2026-12-19, the example ran on x86-64 Linux with CBMC 6.11.0 and MiniSat. Of its 8 proofs, the
automatic proofs of `narrow` and `skip` failed at `[type_invariant]`, and the other 6 passed.

The proposal follows.

`sapo.any(T)` gives any value in each field of a struct. Many types allow fewer values than their
fields can hold. A range keeps its low end at most its high end. A reader keeps its index at most
the length of its bytes. A proof that a user writes states each such rule with `sapo.assume`. An
automatic proof of decision 31 cannot, since it calls a function with any value in each field. So
an automatic proof of a function that takes a range fails on a range that no caller can make.
Also, `sapo.any` gives no value of a type that holds a slice or a pointer. So an automatic proof
skips each function that takes such a type.

Kani has two traits for this. On 2026-12-19, Kani's source on its main branch held each name below.

- A type that implements `kani::Arbitrary` makes its own values in `any()`.
- A type that implements `kani::Invariant` states its rule in `is_safe()`.
- Kani's automatic harnesses assume `is_safe()` of each value that they make, through the model
  `assume_safe`.
- `kani::any_where(predicate)` assumes a predicate of one value, in a harness that a user writes.

The proposal:

- A struct, an enum or a union can declare two public functions. Sapo finds each one with
  `@hasDecl`.
  - `pub fn sapo_invariant(value: T) bool` states the rule of the type. `sapo.any(T)` gives any
    value in each field, and then assumes the rule.
  - `pub fn sapo_any() T` makes the values of the type. `sapo.any(T)` calls it, and then assumes
    the rule when the type declares one. A type that holds a slice or a pointer declares it.
- A value inside another value keeps its rule, since `sapo.any` of a struct takes each field from
  `sapo.any` of the type of the field.
- Inside `sapo_any`, a type takes each field from `sapo.any` of the type of the field. A call of
  `sapo.any(T)` of its own type calls `sapo_any` again.
- An automatic proof takes a parameter of a type that declares `sapo_any`, and a pointer to a
  value of such a type.
- After the call, an automatic proof checks the rule of each value that the call can change. These
  are the value at each `*T` argument, and the result. The proposal also checks the payload of a
  result that is an optional or an error union, which the spike did not do.
- A rule that the call breaks fails a new check, `[invariant]`. The report gives it at the line of
  the function, as it gives a leak.
- `sapo.any_new_slice(T, len_max)` gives a slice of new memory, of any length up to `len_max`. No
  other value shares the memory. CBMC gives it with `__CPROVER_allocate`, which the leak check does
  not track. A replay takes the memory from a buffer of `sapo_replay.zig`. The spike did not build
  the replay.

On 2026-12-19, a spike built the proposal in a scratch tree. It left out the replay, the name
`[invariant]` and the place of the report. It ran the automatic proofs of a scratch module of 9
functions on x86-64 Linux, with CBMC 6.11.0 and MiniSat. Each proof took less than 0.5 s.

- `Range` has the fields `low` and `high`, both `u32`, and the rule `low <= high`. `Span` has the
  same fields and no rule.
- `Reader` has the fields `bytes`, a `[]const u8`, and `index`. Its rule is
  `index <= bytes.len`. Its `sapo_any` takes the bytes from one static array of 4 bytes, through
  `sapo.any_slice`.
- `FreshReader` is the same type, with its bytes from `sapo.any_new_slice(u8, 4)`.

| Function | Result | Why |
| --- | --- | --- |
| `width(range: Range) u32` | PROVED | The rule keeps `range.high - range.low` from an overflow. |
| `span_width(span: Span) u32` | FAILED | `[integer_overflow]` at `span.high - span.low`. |
| `between(low: u32, high: u32) Range` | PROVED | The result keeps its rule. |
| `narrow(range: *Range, amount: u32) void` | FAILED | The low end can pass the high end. |
| `next(reader: *Reader) ?u8` | PROVED | The reader keeps its rule after the call. |
| `remaining(reader: Reader) usize` | PROVED | The rule keeps `len - index` from an overflow. |
| `skip(reader: *Reader, count: usize) void` | FAILED | The index can pass the length. |
| `first_equal(a: Reader, b: Reader) void` | PROVED | The function has a slip, which the next row finds. |
| `fresh_first_equal(a: FreshReader, b: FreshReader) void` | FAILED | The first bytes can differ. |

Each of the last two functions asserts that the first bytes of its two readers are equal. That
assertion is false for two readers whose bytes differ. Both values of `Reader` take their bytes
from one static array, so their bytes are always equal, and the proof cannot fail. The values of
`FreshReader` have new memory each, and CBMC gives `02` and `00` as their first bytes.

The spike reported the rule that `narrow` breaks at a line of `sapo_automatic.zig`:

```text
../sapo_any/src/sapo_automatic.zig:219:20: error: [assert] the function keeps the invariant of argument 1
    input u32 (2 values) = 2147483648, 2147483648 at argument 1 of narrow
    input u32 = 2194014395 (0x82c600bb) at argument 2 of narrow
    in check_invariants at ../sapo_any/src/sapo_automatic.zig:219
```

The proposal writes it at the line of `narrow`, line 22 of the scratch module:

```text
ranges.zig:22: error: [invariant] narrow breaks the invariant of argument 1
    input u32 (2 values) = 2147483648, 2147483648 at argument 1 of narrow
    input u32 = 2194014395 (0x82c600bb) at argument 2 of narrow
```

Decision 31's ruling 2 stays: an automatic set proves the functions of its module, and no method
of a type. With a rule, a method can get a value that keeps the rule of its type. A later decision
can prove the methods of a type that declares one.

The rulings asked:

1. The form. Proposed: two declarations, each one optional. `sapo_invariant` states the rule, and
   `sapo_any` makes the values of a type that holds memory or that has its own set of values. The
   alternatives:
   - `sapo_any` alone, which assumes the rule itself. Sapo then does not know the rule, so no
     automatic proof can check it after a call.
   - `sapo_invariant` alone. Sapo then gives no value of a type that holds a slice or a pointer.
   - `sapo.any_where(T, predicate)` alone, in a proof that a user writes. Each proof then states
     the rule again, and an automatic proof has no predicate.
2. The names. Proposed: `sapo_any` and `sapo_invariant`. The prefix keeps them apart from the
   names of the type's own API. The alternative is `any` and `invariant`, which a type can declare
   already for its own use. Kani's names sit in the namespace of a trait, and Zig has no traits.
3. The check after a call. Proposed: an automatic proof checks the rule of each value that the
   call can change, as `[invariant]`. The alternatives:
   - No check, so the rule only limits the inputs. Then `narrow` and `skip` are PROVED, and the
     next function gets a value that the rule says no caller makes.
   - Also a check of the rule of each value inside a changed value. That adds a walk of the type
     of each field, and a check for each value that has a rule.
4. The memory of a type that holds a slice. Proposed: `sapo.any_new_slice(T, len_max)`, with new
   memory for each value. The alternatives:
   - Static storage that the type declares, which works with no new name. Two values of the type
     then share their bytes, so a proof misses each failure that needs two different values. The
     row of `first_equal` shows it.
   - `sapo.allocator` in `sapo_any`. An allocation can fail, so `sapo_any` would return an error.
     Also, the leak check would report the memory, since no code frees it.

## 33. Automatic proofs of the methods of a type (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of rulings 1 to 4 at its end.
`src/sapo_automatic_walk.zig` walks the types of a module, and
[`examples/type_methods.zig`](../examples/type_methods.zig) proves the types of
[`examples/type_methods_counters.zig`](../examples/type_methods_counters.zig).

What the build does:

- The walk enters each type that the module declares, to a depth of 4, `types_depth_max`. It
  enters a type with no rule too, so that it finds a type with a rule inside it. It proves the
  functions of a type that declares `sapo_invariant` or `sapo_any`.
- `.exclude` takes a path, and the build refuses a path that the module does not declare.
- A set over a type proves each function of the type, with or without a rule, as before.
- The message of a broken rule names the path, as `Counter.add breaks the invariant of argument
  1`. The report names each input after the same path.

On 2026-12-19, the example ran on x86-64 Linux with CBMC 6.11.0 and MiniSat. Of its 6 proofs,
`Counter.add` and `Window.drop` failed at `[type_invariant]`, and the other 4 passed.

The proposal follows.

Decision 31 proves the public functions of a module, and no method of a type (its ruling 2). A
method of a type with no rule gets any value in each field. So it can fail on a value that no
caller makes. Decision 32 lets a type state its rule, and `sapo.any` keeps only the values
that keep it. So a method can now take a proof that starts from a value that a caller can make.

On 2026-12-19, a spike ran today's code on a scratch module of two types, on x86-64 Linux with
CBMC 6.11.0 and MiniSat:

- `Counter` has the fields `count` and `limit`, both `u8`, and the rule `count <= limit`. Its
  methods are `init`, `add`, `left` and `reset`. The slip: `add` can count past the limit.
- `Window` holds a slice from `sapo.any_new_slice(u8, 4)`, and the fields `start` and `end`. Its
  rule is `start <= end` and `end <= bytes.len`. Its methods are `init`, `len`, `first` and
  `drop`. The slip: `drop` can move the start past the end.

Zig reads a type as it reads a file, so `sapo.automatic(counters.Counter, .{})` works today:

- Each method got a value that keeps the rule, and the set checked the rule after each call.
  `add` and `drop` failed at `[type_invariant]`, at the line of the method, with a replay. The
  other 5 proofs passed. Each proof took less than 0.5 s.
- `left` subtracts `count` from `limit`. Without the rule, `left` failed at `[integer_overflow]`,
  and `add` passed.
- The set also proved `sapo_invariant`, as `automatic_sapo_invariant`. Its input comes from
  `sapo.any`, which calls the rule already, so the proof calls the rule twice.
- A second set, over `Window`, stopped the build. Both types declare `init` and `sapo_invariant`,
  and two sets may not prove two functions of one name (decision 31).

On 2026-12-19, the reference page of Kani's autoharness, on Kani's main branch, said:

- Kani takes "free functions, inherent methods, trait-implementation methods, and trait methods
  with default implementations". So it takes the methods of each type, with or without an
  `Invariant`.
- It names a function by its path, such as `my_crate::foo`, and its patterns of `--include` and
  `--exclude` match that path.
- Its `--check-invariants` checks the conditions that it mines from a type's methods, on the
  returned value alone. It does not "check modified input arguments". Sapo checks the rule of
  `sapo_invariant` on the result and on each argument that the call can change (decision 32).

The proposal:

- The set of a module also proves the public functions of each type that the module declares,
  when the type declares `sapo_invariant` or `sapo_any`. It walks the types inside a declared
  type the same way, to a depth of 4.
- A module declares a type when the type's name is the module's name, a dot, and the name of the
  declaration. On 2026-12-19, Zig 0.16 named `pub const Self = @This();` as its own type. It
  named `pub const Allocator = std.mem.Allocator;` as `mem.Allocator`. So an alias and a type of
  another module take no second proof.
- A proof of a method takes the path of the method from the set's module, as
  `automatic_Counter_add`. `proof("Counter.add")` gives it to a replay. `.exclude` takes
  `Counter.add`, or `Counter` for each function of the type. A message of the report names
  `Counter.add`.
- `sapo_any` and `sapo_invariant` take no proof, in the set of a module or of a type.
- A set over a type keeps working, for an instance of a generic type such as `List(u8)`, or for a
  type of another module.

What it leaves out:

- A function that returns a type, such as `fn List(comptime T: type) type`, makes no type that
  the walk can enter. An instance of it needs a set of its own.
- The walk proves no method of a type with no rule. A set over the type proves them, with any
  value in each field.

The rulings asked:

1. Which types the set of a module walks. Proposed: each type that the module declares, when the
   type declares `sapo_invariant` or `sapo_any`. The alternatives:
   - Each public struct, enum and union type, as Kani's autoharness does. A method of a type with
     no rule then gets any value in each field, which decision 31's ruling 2 refused.
   - No walk. A user writes a set over each type, as today's code allows.
2. The depth of the walk. Proposed: the types inside the declared types, to a depth of 4, with
   the test of ruling 1 at each depth. The alternative walks the types of the module alone.
3. The names of the proofs. Proposed: the path from the set's module, as `automatic_Counter_add`.
   The alternatives:
   - The name of the set first, as `automatic_counter_proofs_add`. Two sets never clash, but each
     name of decision 31 changes.
   - `automatic_<function>` alone. Two methods of one name are then a compile error, as two sets
     are today.
4. The declarations of decision 32. Proposed: `sapo_any` and `sapo_invariant` take no proof. The
   alternative proves them as each other function, as today's code does.

## 34. Automatic proofs of generic functions (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of rulings 1, 2 and 4, and the
alternative of ruling 3: Sapo gives an `anytype` parameter each type of `.types`, and an integer
`comptime` parameter the value 2. A user excludes each function that refuses. Built on
2026-12-19, as "What the build does" at the end of this entry says.

Decision 31 skips a generic function with the reason "it is generic". On 2026-12-19, the
reference page of Kani's autoharness said that Kani makes an instance of a generic function with
types that it chooses: `i32`, `u32`, `usize`, `u8`, `i64`, `u64`, `f64`, `f32`, `bool` and
`char`, in that order. It tries up to 256 of them, and keeps an instance that compiles.

On 2026-12-19, a spike asked Zig 0.16.0 what it tells of a generic function, on x86-64 Linux:

- `@typeInfo` gives no type to a parameter whose type depends on a `comptime` parameter. It has
  no flag for a `comptime` parameter either. `@typeName` names each `comptime` parameter, and it
  names a dependent parameter `anytype`. So `std.mem.eql` reads
  `fn (comptime type, anytype, anytype) bool`, and Zig does not say that its slices are
  `[]const T`.
- A comptime walk of 8 modules of std found 300 generic functions: `mem`, `fmt`, `math`,
  `ascii`, `unicode`, `sort`, `leb` and `base64`. 47 of them had a type for each runtime
  parameter, and 15 of these 47 return a type. Each of the other 253 had a parameter with no
  type: a dependent parameter or an `anytype` parameter.
- A script read the source of 5 files of std: `mem.zig`, `fmt.zig`, `math.zig`, `sort.zig` and
  `leb128.zig`. Of their 152 functions with a parameter `comptime T: type`, 117 had each
  dependent parameter in one of 6 shapes: `T`, `[]const T`, `[]T`, `*const T`, `*T` and `?T`. In
  `mem.zig`, 87 of 102 did.
- Zig cannot try an instance and drop it. When a function refuses a type with `@compileError`,
  as `std.mem.ReverseIterator` refuses `u8`, the build stops. Zig's build gives no public way to
  read the arguments of a compile. So the driver cannot compile again without an instance and try
  the next type, as Kani does.
- The script wrote the `u8` instance of each function of the 6 shapes as a wrapper. The wrapper
  took the type of each other parameter from `@typeInfo`. Decision 31's `sapo.automatic` then
  proved the wrappers, with `.unwind = 8` and `.slice_len_max = 4`:
  - `mem.zig`: each of the 81 wrappers that return no type compiled at the first try. 51 PROVED,
    28 FAILED and 2 were NOT DECIDED at the limit of 4096 MiB. The proofs took 838 s, and 11 min
    on 4 cores. Most failures are preconditions that std documents. `min` asserts that its slice
    is not empty, and `alignForward` asserts that its alignment is a power of two.
  - `math.zig`: each of the 21 wrappers compiled at the first try. Sapo skipped `maxInt` and
    `minInt`, which return a `comptime_int`. Of the other 19, 12 PROVED and 7 FAILED, in 7 s.
    `approxEqAbs` failed at its `assert` that `T` is a float.
- The script also gave `u8` to each `anytype` parameter of `mem.zig` and `math.zig`, and compiled
  each function apart. Of 44 functions, 16 compiled. The other 28 refused `u8`, as `std.math.sin`
  refuses each type but a float, and `std.mem.zeroInit` each type but a struct. Each such refusal
  stops the build.
- A comptime read of the 6 shapes needs the source in the proof build. `@embedFile` reads a file
  of the proof's own package alone, so a proof file cannot give the source of std. One pass that
  found each signature of a copy of `mem.zig`, 198 KB, took 4.7 s of compile time. A search for
  each name took 2 min 26 s.

The proposal:

- Sapo makes an instance of a generic function when each `comptime` parameter is a `type`. Each
  dependent parameter must have one of the 6 shapes. Each `comptime` parameter takes each type of
  the set's `.types`, `&.{u8}` by default. Sapo makes each runtime argument as decision 31 does.
- A step of the build reads the shapes from the source, before the proof build. It finds the
  file of each set's module from the proof file: an `@import` of a file, of `std`, or of a module
  that `add_proofs` gives, and the declarations that name it. The driver writes the shapes as a
  Zig file that the proof build and the replay build import. Sapo checks each shape against
  `@typeInfo`. A function whose shapes do not fit keeps the reason "it is generic".
- An instance takes its types in its path, as `eql(u8)`, and its proof is `automatic_eql_u8`.
  `proof("eql(u8)")` gives it to a replay. `.exclude` takes `eql`, for each instance, or
  `eql(u8)`.
- An instance that does not compile stops the build with Zig's error. The user excludes it, or
  gives the function types of its own, as `.types_of = &.{.{ "approxEqAbs", &.{f32} }}`.
- Sapo skips a function with an `anytype` parameter, or with a `comptime` parameter of another
  type than `type`, with the reason.
- The methods of decision 33 take instances the same way.

What it leaves out:

- A dependent parameter of another shape, such as `*const [@divExact(@typeInfo(T).int.bits,
  8)]u8` of `std.mem.readInt`, or `[]const []const T` of `std.mem.concat`.
- A set whose module the step cannot find, such as one that a function returns. Its generic
  functions keep the reason "it is generic".

The rulings asked:

1. Where Sapo reads the type of each dependent parameter. Proposed: a step of the build reads the
   source. The alternatives:
   - The proof file gives the source of its module, as `.source = @embedFile("bytes.zig")`, and
     Sapo reads it at comptime. It needs no step, but a set over std gets no instance, and a large
     file adds seconds of compile time.
   - The type of the function alone. It needs no source, but about 1 generic function in 10 of
     the 8 modules takes an instance.
2. The types that Sapo gives a `comptime` parameter. Proposed: each type of `.types`, `&.{u8}` by
   default, and `.types_of` for one function. `u8` compiled each instance of the spike that
   returns no type. The alternatives:
   - Kani's 10 types, one proof each. Many functions refuse a float or a signed type with
     `@compileError`, as `std.math.log2_int` refuses each type but an unsigned integer. Each such
     refusal stops the build.
   - `u8` alone, with no option.
3. An `anytype` parameter, and a `comptime` parameter of another type than `type`. Proposed: Sapo
   skips the function. In the spike, 28 of 44 functions refused `u8` in an `anytype` parameter.
   The alternative gives an `anytype` parameter each type of `.types`, and an integer `comptime`
   parameter the value 2, as Kani gives a `usize` const generic. A user then excludes each
   function that refuses.
4. The names. Proposed: the types in the path, as `eql(u8)` and `automatic_eql_u8`. The
   alternative names an instance as its function, as `automatic_eql`, when `.types` holds one
   type. A second type then renames each proof.

What the build does:

- `sapo shapes`, a command of the driver, reads each proof file that `add_proofs` and
  `add_replays` give it, and the file of each set's module. It writes the kind of each parameter
  of each public generic function: a `comptime` type, a `comptime` value, `anytype`, a type that
  names no `comptime` parameter, one of the 6 shapes, or another shape. On a proof file of two
  sets, over `std.mem` and `std.math`, it wrote 175 functions in 5 to 8 ms, on a machine of 4
  x86-64 cores.
- Each `comptime` type parameter and each `anytype` parameter takes each type of `.types` or of
  the function's `.types_of`. An integer `comptime` parameter takes 2. One function takes at most
  64 instances, `instances_max`.
- Sapo makes no instance that `.exclude` names, so an exclusion keeps a type that the function
  refuses out of the build. These are compile errors: an exclusion of an instance that the set
  does not make, a path of `.types_of` that the module does not declare, an entry of `.types_of`
  with no type, and an empty `.types`.
- A function that takes no instance keeps a skip, with one of four reasons in place of "it is
  generic": "it is generic, and Sapo read no shape of its parameters", "Sapo reads no shape of
  argument N", "Sapo gives no value to comptime argument N, of type T" and "it takes more than 64
  instances".
- `examples/automatic.zig` gives 6 proofs in place of 5: `larger` takes `automatic_larger_u8`,
  which passes. `examples/generic.zig` gives 6 proofs over 4 functions and 2 types. The proof of
  `last(u8)` fails at its overflow, and the set skips `midpoint`, whose second parameter is
  `@TypeOf(a)`.
- A set over `std.math` with no exclusion stops the build at `std/math.zig:249`, in `sin`, which
  refuses `u8`. The user excludes `sin(u8)` and each other instance that Zig refuses. Decision 35
  changes this: the set skips each instance that Zig refuses.
- A function that the module names from another file, as `pub const gcd =
  @import("math/gcd.zig").gcd;`, gets no shapes, since the step reads the functions that the file
  declares. Its set skips it.

## 35. Instances that Zig refuses (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

Decision 34 gives each `comptime` type parameter and each `anytype` parameter each type of
`.types`, and the user excludes each instance that Zig refuses. Zig stops the proof build at the
first refused instance. Its error names a line of the function, and not the path of the
instance. A set over `std.math` with `u8` stopped at `std/math.zig:249`, in `sin`. The user finds
each next refusal with one more build.

On 2026-12-19, a spike asked Zig 0.16.0 how it reports a function that it refuses, on a machine
of 4 x86-64 cores:

- Zig reports each function that it refuses, and then analyzes the next one. A file that exported
  a function for each of 5 functions of `std.math` over `u8` gave 2 errors, at `sin` and at
  `cos`.
- The reference trace of each error names the line of the `@export` that reached the function.
  Sapo exports each proof of a set from one line, so the trace does not tell which instance Zig
  refused.
- The spike compiled each instance of the `u8` set over `std.math` on its own, with
  `zig build-obj -fno-emit-bin`. Each root exported the proof of one instance, with Sapo's
  module, the shapes of decision 34 and the proof file. The spike wrote 54 paths, and the set
  makes 51 of them. Each compile took 0.04 to 0.05 s, and the 54 took 0.6 s, 4 at a time.
- Zig refused 13 of the 51 instances. `sin`, `cos`, `tan`, `exp`, `exp2`, `round`, `trunc`,
  `floor`, `ceil` and `lerp` take a float. `radiansToDegrees` and `degreesToRadians` take a float
  or a comptime number, and `wrap` takes a float or a signed integer.

The proposal:

- A step of the build runs after the step of decision 34. It compiles the proof file once to list
  the instances of each set, and then each instance on its own, as many at once as the machine
  has cores. It compiles no excluded instance.
- The step writes each instance that Zig refuses, with the first error of its compile, to a Zig
  file. The proof build imports that file, and the set skips each instance in it, as Kani keeps
  an instance that compiles. The proof build then compiles, and proves the other instances.
- The report names each refused instance: `sapo: automatic_sin_u8: skipped, since Zig refuses
  it: /root/zig/lib/std/math.zig:249:17: error: expected vector of floats or float type, found
  'u8'`.
- The build gives the driver the module graph of the proof file: the root file of each module,
  and the name and the module of each import. The driver runs `zig build-obj -fno-emit-bin` with
  that graph, for the target of the proof build.
- The step runs in each build that holds a set, as the step of decision 34 does.
- `.exclude` stays for an instance with a precondition, and for an instance that the user does
  not want proved.

What it leaves out:

- The flags of a module other than its root file and its imports, such as the include paths of
  an `@cImport`. An instance that needs them refuses in the step, and its set skips it with
  Zig's error. When the list of instances does not compile, the step writes no refusal, and the
  proof build stops at Zig's error as it does today.

The rulings asked:

1. What a set does with an instance that Zig refuses. Proposed: it skips the instance, with
   Zig's error as the reason. The alternatives:
   - A step of its own, which the user runs, prints the refused instances as an `.exclude` list
     to paste into the proof file. The proof build still stops at the first refusal until the
     user pastes the list.
   - The step fails the build and prints that list. Each refusal then needs an exclusion, so the
     proof file says which instances take no proof.
2. When the step runs. Proposed: in each build that holds a set, which costs 0.6 s for the set
   over `std.math`. The alternative keeps the result of each instance until a file that its
   compile read changes. It saves that time in a build that changes no file, but the step must
   record each file that each compile reads.
3. How the driver compiles an instance. Proposed: with the module graph that the build gives it.
   The alternative runs a `zig build` of the user's project for each instance, with a build
   option that names the instance. It keeps each flag of each module. But the driver must repeat
   the options of the user's command, and each run reads `build.zig` again.
4. The report of a refused instance. Proposed: the skip line with the first error of Zig. The
   alternatives:
   - Zig's whole error, with its notes and its reference trace, under the skip line.
   - A line in the form of a compiler note, at the place of the error:
     `/root/zig/lib/std/math.zig:249:17: note: [refused] Zig refuses sin(u8): expected vector of
     floats or float type, found 'u8'`.

What the build does:

- `sapo refusals`, a command of the driver, runs before each proof build. Each run of
  `add_proofs` gives it the module graph of its proof file, for its architecture. The graph holds
  each import that the modules have when `add_proofs` runs.
- For each proof file that calls `<x>.automatic(...)`, the step compiles a list of the instances
  of its sets. The list walks each set without making an instance, so it compiles where an
  instance does not. The step then compiles each instance on its own. An instance of one
  architecture, module and path compiles once.
- Each compile holds one slot of memory, under a memory limit of 1024 MiB and a time limit of
  600 s. Decisions 19 and 20 bound a run of CBMC the same way. The step runs at most `--jobs`
  compiles at once, the number of CPUs. The proposal said only the number of cores.
- The step writes Zig's first error of each refused instance, in a struct for its module inside a
  struct for its architecture. One step serves each proof build of a build, the two architectures
  among them. A set skips each instance of the table before it makes it, with the reason
  `Zig refuses it: <first error>`. A compile that the step stops at a limit refuses nothing.
- On a dependent's set over `std.math` with `u8` and no exclusion, the step found the 13 refusals
  of the spike. It took 0.8 s on 4 x86-64 cores. The proof build then compiled, and ran 37 proofs.
- `examples/generic.zig` excludes no instance now. Its report skips `is_even(i16)` with Zig's
  error at `examples/generic_items.zig:20:12`.
- The library's tests and the refused proof files read an empty table,
  `src/sapo_tables_empty.zig`, so `zig build test` runs neither step.

## 36. A cache of proof results (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

Each build runs CBMC on each proof again, also when nothing changed. A warm `zig build examples`
took 1 min 37 s on 4 x86-64 cores, and Zig's own cache served each compile. The same build with a
`cbmc` that answered at once took 7.3 s. So the runs of CBMC took 90 s of the build.

On 2026-12-19, a spike measured what a key and a stored result cost, on the same machine:

- The three proofs of `examples/parse_integer.zig` read the same preprocessed C, byte for byte:
  309 KB. The proof file decides the C, and the proof decides the arguments of CBMC.
- `proof_parse_matches_the_reference` took 1.0 s in CBMC. Two runs wrote the same JSON report,
  byte for byte. The report held 3.6 MB, most of it the traces of two covers. Deflate at its
  fastest level made it 143 KB.
- SHA-256 took 0.024 s over the 19 MB of `cbmc`, and 0.9 s over the 172 MB of `zig`.
- The C backend gives each function a number after its name. A helper added before two functions
  renamed the second one from `m_second__212` to `m_second__213`, though its code did not change.
  The `#line` of each function also moves with an edit above it.

The proposal:

- The driver keeps the result of each run of CBMC in the project's Zig cache, under
  `.zig-cache/sapo/results/`. The key of a result is the SHA-256 of these inputs:
  - the text of each file that a step of the run reads: the preprocessed C, and the contracts of
    a proof with loop invariants or a contract;
  - the arguments of each step, with the path of each file replaced by its text's hash;
  - the bytes of each program of the run: `cbmc`, `kissat`, `goto-cc` and `goto-instrument`;
  - the version that `zig version` prints, since CBMC reads the C of its own library with
    `zig cc` (decision 25);
  - a version of the format of the cache.
- The result is CBMC's own output: its standard output and its standard error, how it ended, its
  peak and its seconds. The driver writes it with stdx's gzip encoder at level 1, to a file of a
  new name. It then renames the file, so two drivers do not write one file at once. A run of
  coverage is a run of its own, with a key of its own (decision 30).
- Before it runs a proof, the driver reads the result of its key. The driver then reads that
  output as it reads the output of a run. So the code of the current driver writes its report. A
  proof whose result is in the cache takes no slot of memory.
- The report of such a proof adds `, from the cache` to its line:
  `sapo: proof_midpoint_stays_between: PROVED in 0.26 s, 4 checks, 37 MiB, from the cache`. The
  seconds and the peak are those of the stored run.
- `.cache = false` in the options of `add_proofs` turns the cache off. The driver run by hand keeps
  no result unless `--cache=<directory>` names one. The cache removes no file, as Zig's cache
  removes none.

What it leaves out:

- The steps of decisions 34 and 35 still run in each build, and so does the rewrite of the C. They
  took part of the 7.3 s of the build above.
- A change to any line of a proof file changes its C, and each proof of the file runs again.
- A proof that a limit of time or memory stopped runs again in each build.

The rulings asked:

1. What the key reads. Proposed: the preprocessed C of the whole proof file, with the arguments
   and the programs above. The alternative reads only the C functions that the proof reaches. An
   edit to one function would then run only the proofs that reach it. But the driver must give
   each function a name without the C backend's number. It must also give each `#line` a line
   that does not move. That is a second reader of the C backend's text, and a mistake in it gives
   a stale verdict.
2. The report of a result from the cache. Proposed: the line of the stored run, with
   `, from the cache` at its end. The alternatives:
   - The line of the stored run as it is. The report does not change, but a reader cannot tell
     that CBMC did not run.
   - A line with no seconds and no peak: `PROVED, from the cache`. The peak then no longer helps
     to set `.memory_mib`.
3. What the cache keeps. Proposed: each run that CBMC completed, whose verdict is PROVED, FAILED or
   NOT DECIDED by CBMC's own checks. It keeps no run that a limit stopped, no run that did not
   start, and no run whose output holds no result. The alternative also keeps a run that a limit
   stopped, under a key that holds the limit. A proof that ran out of time would then not take
   its 600 s in each build. But the time of a run depends on the machine and its load.
4. Where the cache is, and whether it is on. Proposed: in the project's Zig cache, on by default,
   with `.cache = false` to turn it off. The alternatives:
   - Off by default, with `.cache = true` to turn it on.
   - In Zig's global cache, which each project of the user shares, as the memory slots of
     decision 20 are.

What the build does:

- The key reads the file that CBMC's last step reads: the preprocessed C, or the goto program of
  a proof with contracts. The goto program holds what goto-cc and goto-instrument made of the C,
  so the key reads neither program. The proposal also read their bytes and each file of each
  step. The key reads the bytes of `cbmc` and of `kissat`, the version of `zig`, and a version of
  the format.
- The key reads the arguments of the last step. It reads the path of `cbmc`, of `kissat` and of
  the input as words. Zig gives a run of the driver a new work directory when its options or its
  checks change, and the C's `#line` holds that path. So the key reads each path of the work
  directory in the input as a word too. A stored output holds a NUL byte in place of that path,
  and a read writes the path of the current run back.
- The driver keeps each run that CBMC completed, and each run of coverage that gave its goals. A
  file of a new name takes the bytes, and a link then gives it the key's name. When two drivers
  keep one key, the first result stays.
- A proof finds its result only at the last step, so it holds its slots of memory while the steps
  before it run. The proposal said that it takes no slot.
- The number after a name in Zig's C changes between two compiles of the same inputs. One type
  ended in `_805306368` in one compile and in `_268435457` in another. Three compiles of
  `examples/basic.zig` gave three C files, and with `-j1` they gave one. A build cannot give its
  compile step `-j1`. So a result serves while Zig keeps the C that it compiled. An edit to
  `examples/bounds.zig` and its undo ran its proofs again on one of two architectures.
- The tables of decisions 34 and 35 take a copy at a path that their bytes decide. One run of
  `sapo refusals` reads each proof file. So an edit to one proof file moved the tables, Zig
  compiled each proof file again, and each result missed. `zig build test` checks that two
  tables with the same bytes get one path.
- When the driver cannot read `cbmc` or run `zig version`, it says
  `sapo: runs each proof without the cache: <reason>`, and runs each proof.
- `zig build examples` runs `examples/basic.zig` and `examples/loop_invariant.zig` a second time.
  Each proof of the second run must take its result from the cache.
- On the 4 x86-64 cores above, a warm `zig build examples` with no change took 21.6 s, against
  1 min 37 s. Each proof took its result from the cache. After a change to the driver, the build
  took 54.8 s, and each proof took its result from the cache. After an edit to
  `examples/bounds.zig`, it took 53.1 s, and the 6 proofs of that file ran on each architecture.
  Both of these builds also compiled the driver again.

## 37. Proofs named at the command line (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

`add_proofs` runs each proof of its file, or each proof that its `.proofs` names. To run one proof
while they write it, a user edits `build.zig`. The driver already takes `--proof=<name>`, and
refuses with exit status 2 a name that the file does not hold. No argument of `zig build` reaches
it.

On 2026-12-19 a spike read what Kani and Zig do:

- Kani's `--harness <filter>` runs each harness whose name holds the filter. The test
  `check_find_proof_harness_without_exact` of `kani-driver/src/metadata.rs`, on Kani's main, holds
  `check_three` to `module::not_check_three`. `--exact` matches the whole name. When no harness
  matches, Kani stops with "Failed to match the following harness(es)".
- Zig's `--test-filter` runs each test whose name holds the filter. A filter that matches no test
  of a binary gives `All 0 tests passed`, and exit status 0. Zig 0.16.0 gave both on
  2026-12-19.
- `zig build run -- <arguments>` gives the arguments after `--` to a run step, as `b.args`.
- The driver read the manifest of the 110 KB C of `examples/basic.zig`, and refused a name that it
  does not hold, in 2 ms.

The proposal:

- `zig build verify -- parse` runs only the proofs whose names hold `parse`. Each run of
  `add_proofs` in the build gives the driver the arguments after `--` as names. The names narrow
  `.proofs` when it names proofs too.
- One step of the build reads the manifest of each proof file of the build, before any run of
  CBMC. It stops the build with exit status 2 when a name matches no proof of any file, and names
  it. That step is one run of the driver that each run of `add_proofs` adds its C to, as the
  step of decision 35 is.
- A run whose file holds no proof that a name matches runs no CBMC, and writes
  `sapo: no proof of <file> matches <names>`.
- `add_replays` gives the same names to Zig's test filter. So `zig build verify -- parse` also
  runs only the replay tests whose names hold `parse`.
- The runs of Sapo's own `zig build examples` take no names, since their checks expect each proof.

What it leaves out:

- The step of the check compiles each proof file of the build to C, also a file of a step that
  the user did not ask for.
- A name of the command line cannot name a file. Two files that hold proofs with one name both
  run them.

The rulings asked:

1. Where the names come from. Proposed: the arguments after `--`, as `zig build run` takes them.
   The alternatives:
   - A build option, `-Dproof=<name>`, which `zig build --help` lists. But `add_proofs` would
     declare it among the project's own options, where the project can hold an option of that
     name.
   - Both.
2. How a name matches. Proposed: a part of the proof's name, as Kani's `--harness` and Zig's
   `--test-filter` match. `-- midpoint` then runs the three midpoint proofs of
   `examples/basic.zig`. The alternatives:
   - The whole name, as `.proofs` matches. A user then types each name in full.
   - A part of the name, and the whole name after `--exact`, as Kani does.
3. A name that matches no proof. Proposed: the step above stops the build with exit status 2, as
   Kani stops. The alternatives:
   - No check: each run writes its line, and the build passes, as Zig's test filter does. A name
     that a user types wrong then proves nothing, and the build still passes.
   - Each run whose file holds no match fails. A build of two proof files then fails for each
     name.
4. The replay tests. Proposed: `add_replays` takes the names too. The alternative: it takes none,
   and each replay test runs.

What the build does:

- The driver takes each part as `--name=<part>`. `src/driver/names.zig` holds the match: a proof
  runs when its name holds a part, among the proofs that `--proof=` names.
- `sapo names` reads the manifest of the C of each run. Each `--proof=` after a `--c=` narrows
  the proofs of that C, as the `.proofs` of its run do. For each part that no proof holds, the
  step writes `sapo: no proof of the build matches <part>`, and it exits with status 2. Zig then
  stops the build, and `zig build` exits with status 1.
- `build/names.zig` keeps the names of each build, with their step, in a map by the build. Zig
  gives the build of a dependency no `b.args`, so the proofs of a dependency take no names.
- A run whose file holds no proof that a part matches writes no skipped function either.
- A part that matches a replay test and no proof still stops the build at `sapo names`.
- `zig build examples` runs `examples/basic.zig` with the part `midpoint`, which must prove 3 of 3
  proofs. It runs `examples/architecture.zig` with that part too, which must run no CBMC. Each run
  asks `build/names.zig` for the names, as each run of `add_proofs` does, and the runs of both
  architectures share one check. A step of its own, whose part `naive` matches only a proof that
  `.proofs` leaves out, must exit with status 2. `tools/bundle_check.sh` runs
  `zig build verify -- kissat` and `zig build verify -- no_such` in a project that depends on
  Sapo, with a replay test.
- On 4 x86-64 cores, in `zig build examples`, the step read the C of four proof builds in 2 to
  3 ms.
- `build.zig` passed 500 lines. Where the build takes CBMC and Kissat from moved to
  `build/programs.zig`, and the table of the replay tests to `build/checks.zig`.

## 38. Vacuous proofs (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

A proof passes when no input makes one of its checks fail. It also passes when no input reaches
its checks. Such a proof is vacuous: it proves nothing, and the report still says PROVED. Each of
these slips makes a vacuous proof:

- a `sapo.assume` whose condition no input meets;
- a `sapo_invariant` of a type that no value meets, in an automatic proof (decision 32);
- a branch that each input takes before the assert, such as a return under a condition that each
  input meets.

Line coverage (decision 30) shows each line that no input reaches. But a build must ask for it,
and it runs CBMC a second time on each proof.

On 2026-12-19 a spike read what Kani does, on Kani's main at commit 9bf41c8:

- Kani's compiler puts a reach check before each property: each `kani::assert`, `kani::cover`
  and `kani::check`, and each check of Rust's MIR, such as an overflow. A reach check is an
  assertion of false, which fails when an input reaches it (`codegen_reachability_check`, in
  `kani-compiler/src/codegen_cprover_gotoc/codegen/assert.rs`).
- When a property passes and no input reaches its reach check, Kani's driver reports the property
  as UNREACHABLE (`annotate_properties_with_reach_results`, in
  `kani-driver/src/cbmc_property_renderer.rs`). The harness still passes.
- An automatic harness fails when no input reaches its function: "Vacuous harness: no generated
  input reaches" the function (`is_vacuous_harness_cover`, in the same file).
- `--no-assertion-reach-checks` turns the reach checks off.

The spike then wrote reach checks into the C of the examples, and ran CBMC 6.11.0 with MiniSat
on 4 x86-64 cores. It ran the 84 proofs for x86-64 that hold no stubs, loop invariants or
contract, as each is and with the checks:

- Zig writes each safety check as a branch of the C, and Sapo writes its property in the branch
  where the check fails. A reach check there fails only when the check fails, so it adds nothing.
- Neither batch below put a reach check before an assert of the constant false.
- A reach check before each `sapo.assert`, each `std.debug.assert` and each `sapo.cover`: the
  proofs took 54.9 s in place of 42.6 s. `proof_lower_bound_matches_a_linear_scan` took 8.92 s
  in place of 0.68 s. Two checks were not reached: two `std.debug.assert` calls of `std.unicode`,
  in branches that the 2-byte text of `proof_utf16_length_of_a_cut_text_fails` does not take.
  They are no slip of the proof.
- A reach check before each `sapo.assert` alone: the 72 proofs whose C holds a `sapo.assert`
  took 39.8 s in place of 38.3 s. Each check was reached. Of the 60 hand-written proofs, each one that does
  not set `should_fail` reaches a `sapo.assert`, but `proof_two_readers_hold_their_own_bytes`,
  which states a cover.
- A reach check at the call of each of the 24 automatic proofs: 8.4 s in place of 8.1 s. Each
  call was reached. With an assume of false before the call of `automatic_width`, each other check
  still passed, and the reach check was not reached.
- A reach check at the end of each proof: 48.2 s in place of 42.0 s. Most of the time went to
  `proof_lower_bound_matches_a_linear_scan`: 4.44 s in place of 0.61 s. That cost is MiniSat's:
  with CaDiCaL the proof took 1.19 s in place of 1.15 s, and with Kissat 1.68 s in place of
  1.32 s. Three proofs did not reach their end, and each one sets `should_fail` and fails on each
  path.
- CBMC writes a trace for each reach check that an input reaches. The JSON of
  `proof_array_list_copies_as_it_grows` grew from 857 KiB to 10 MiB with a check before each
  `sapo.assert`. With a check at the end too, it grew to 15 MiB.
- A driver whose rewrite put a reach check before each `sapo.assert` ran each example. Each check
  was reached but one, before `sapo.assert(false, "a fifth value does not fit")` in
  `examples/memory.zig`. That assert states that no input takes its branch, so no input reaches
  its check on purpose. Each proof with loop invariants, stubs or a contract reached each of its
  checks, through the steps of goto-instrument.

The proposal:

- The driver writes a reach check before each `sapo.assert`, and after the mark of the call of
  each automatic proof, `sapo_argument_0`. CBMC checks them in the same run as the proof. Two
  asserts take none:
  - an assert of the constant false, which states that no input reaches it, as Zig's
    `unreachable` does;
  - an assert in Sapo's own files, such as those of `sapo.allocator`.
- A proof that no check fails, and that holds a reach check that no input reaches, is
  `VACUOUS`, and the driver exits with status 1. The report writes a line for each such check:

  ```text
  sapo: proof_<name>: VACUOUS in <seconds> s, <count> checks, <MiB> MiB
  examples/basic.zig:46:16: error: [reach] no input reaches this assert: the midpoint is between its ends
  ```

  For an automatic proof, the line is at the line of the function:

  ```text
  examples/type_values_ranges.zig:17: error: [reach] no input reaches the call of width
  ```

- A proof that a check fails, or that CBMC did not decide, writes no reach check. A proof that
  sets `should_fail` and that no check fails writes each such line as a note. The line can tell
  why no check fails.
- The count of checks leaves the reach checks out, and the report writes no trace of a reach
  check that an input reaches. A run of coverage takes no reach check.
- `.reach_checks = false` in the options of a proof, or of an automatic set, turns the checks off.
  It is for an assert that no input of one proof reaches on purpose, such as an assert in a
  helper that several proofs share.

What it leaves out:

- A proof with no `sapo.assert` and an assume that no input meets. Only its safety checks would
  show it, and a reach check there adds nothing. A reach check at the end of each proof would
  find it (ruling 1).
- A `sapo.cover` that no input reaches. Its report already says UNSATISFIABLE, and it stays a
  note.
- A reach check shows that some input reaches an assert. It does not show that those inputs are
  the ones the user meant. Covers and line coverage show more.
- A `sapo.assert` in a function that several calls share is one check. Its reach check shows
  that some call reaches it.

The rulings asked:

1. Where the reach checks go. Proposed: before each `sapo.assert` but an assert of the constant
   false, and at the call of each automatic proof. The alternatives:
   - These, and at the end of each proof too. That finds a vacuous proof with no `sapo.assert`.
     It cost 48.2 s in place of 42.0 s over 84 proofs, most of it on one proof under MiniSat.
   - Before each check, as Kani does: also each `std.debug.assert` and each `sapo.cover`. The
     asserts of a library then give lines that are no slip, and the proofs took 54.9 s in place
     of 42.6 s.
2. The verdict of a proof that holds a reach check that no input reaches. Proposed: the proof
   fails, as `VACUOUS`. The alternatives:
   - A note, and the proof stays `PROVED`, as Kani reports UNREACHABLE. A build then passes with
     a vacuous proof.
   - Only an automatic proof fails, as Kani's automatic harness does, and a hand-written proof
     writes a note.
3. How a user turns the checks off. Proposed: `.reach_checks = false` in the options of a proof
   or of an automatic set. The alternatives:
   - An option of `add_proofs`, for each proof of the file, as Kani's
     `--no-assertion-reach-checks` turns them off for each harness.
   - Both.
   - No option. A proof must then leave out each assert that no input reaches on purpose.
4. The names in the report. Proposed: the check `[reach]` and the verdict `VACUOUS`. The
   alternatives:
   - The verdict `FAILED`, with the same `[reach]` lines.
   - The check `[vacuous]`. `[unreachable]` is the name of Zig's check of a reached
     `unreachable`, so it is not offered.

What the build does:

- `sapo.assert` calls the extern `sapo_assert_<hex>`, as before. The rewrite writes
  `__CPROVER_assert(0, "reach|<column>|<message>")` before its property, but before an assert of
  `false` or `0`. `sapo.allocator` calls `sapo_library_assert_<hex>`, which the rewrite writes as
  an assert with no reach check.
- After the statement that calls `sapo_argument_0`, the rewrite writes
  `__CPROVER_assert(0, "reach_call|0|<C name>")`. The C name is that of the next function that the
  statements after the marker call and that the locator maps. The C calls the marker by the
  internal name of its function, which a `#define` names (design §3).
- The manifest gives `reach_checks=` for each proof. The verdict leaves out each reach check, and
  gives VACUOUS when each other property holds and a reach check of the proof holds too.
  `src/driver/report_reach.zig` writes the lines `[reach]`. For a call, the line is the `decl_line`
  of the function that the C name maps to.
- The trace of each failure held the failure of each reach check on its path. The trail of
  `automatic_average`, `in average at examples/automatic_bytes.zig:15`, was lost, since the report
  stops a trail at the first failure. The trace reader now leaves out the failure of a reach check
  (design §7).
- A stub jumps over the body of the function that it replaces. A proof that stubbed a function
  that holds a `sapo.assert` was VACUOUS, so a reach check in a function that a stub of the proof
  replaces does not count.
- `examples/vacuous.zig` holds a proof whose assumes no input meets, the same proof without the
  slip, and a proof that sets `.reach_checks = false` for a helper that it reaches in part. Its set
  over `examples/vacuous_levels.zig` proves a function whose argument no value of `sapo_any`
  gives. `zig build examples` requires the two lines `[reach]` and the two VACUOUS verdicts.
- Each other proof of `examples/` reached each of its reach checks, for x86-64 and for aarch64.
  Each passing proof over `sapo.allocator` reached both of its asserts too, so no example showed
  the asserts of Sapo's own code. `examples/allocator.zig` now holds a proof whose list allocates
  nothing. With a reach check before the asserts of `sapo.allocator`, it was VACUOUS.
- On 4 x86-64 cores, with an empty cache of results, two runs of `zig build examples` took
  101.0 s and 101.2 s. At the commit before the build, they took 96.9 s and 94.9 s. The build also
  adds `examples/vacuous.zig`, whose 4 proofs run for each architecture.
- `src/driver/manifest.zig` passed 500 lines. The reading of the bytes of the manifest moved to
  `src/driver/manifest_bytes.zig`.

## 39. Contracts in automatic proofs (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

An automatic proof (decision 31) calls its function with each value of its arguments. A function
with a precondition then fails at a check that its caller keeps from failing. The user excludes
the function, or writes its proof by hand with a `sapo.assume`. `examples/automatic.zig` excludes
`at`, whose caller gives an index below the length. Decision 31's set of `std.ascii` failed at
the precondition of `lowerString` and of `upperString`.

A contract (decisions 15 and 22) already states a precondition, `requires`. A proof checks it
with `<contract>.check(arguments)` and the option `.contract = <contract>.checked`. But a set
cannot use it.

On 2026-12-19 a spike read what Kani does, in its guide to autoharness on Kani's main at commit
9bf41c8 (`docs/src/reference/experimental/autoharness.md`):

- When a function has a contract, autoharness makes a `#[kani::proof_for_contract]` harness in
  place of a `#[kani::proof]` one.
- The harness assumes each `#[kani::requires]` at the entry of the function, and checks each
  `#[kani::ensures]` on its return. Kani's other checks run too.
- Under `--constructor-args`, Kani covers the call to the function, and fails a harness that no
  input reaches as vacuous. It assumes `requires` inside the call, after that cover. So a
  `requires` that no input meets does not make the harness vacuous.

The spike then gave the options of a set a list of contracts, `.contracts`. For a function with a
contract there, the proof called the contract's `check` in place of the function, and its
manifest line gave the contract's places, as a hand proof's does. It ran on 4 x86-64 cores, with
CBMC 6.11.0 and MiniSat:

- The set of `examples/automatic_bytes.zig`, with a contract of `at` that requires
  `index < bytes.len` and ensures `result == bytes[index]`: `automatic_at` was PROVED in
  0.76 s. With `ensures` changed to `result == bytes[0]`, it FAILED at `[ensures]`. The report
  put the check in `src/sapo_automatic.zig`, at the call of `check`, and named Sapo's `check` in
  the trail.
- A contract of `increment` that states `modifies` and `old`: PROVED in 0.66 s. With no
  `modifies`, it FAILED at `[modifies]` at the line of the write, `examples/automatic_bytes.zig:20`.
- With `requires` changed to `index < bytes.len and bytes.len > 8`, which no slice of
  `.slice_len_max` 4 meets, `automatic_at` was PROVED. The spike called the marker of the call
  before `check`, so the reach check of decision 38 came before the assume of `requires`.
- The set of `std.ascii`, with a contract of `lowerString` that requires
  `output.len >= ascii_string.len`, modifies `output` and ensures `result.len ==
  ascii_string.len`: `automatic_lowerString` was PROVED in 4.21 s, at 360 MiB. `upperString`,
  with no contract, still FAILED at its assert, `std/ascii.zig:322`.
- `check` gives no result. So the spike checked no rule of the result (decision 32), and freed no
  slice that the function returned.
- A contract takes the steps of goto-instrument. In three runs each, a hand proof of `at` with
  `sapo.assume(index < bytes.len)` took 0.29 to 0.36 s, and the same proof through the contract
  0.56 to 0.64 s.

The proposal:

- `.contracts` in the options of `sapo.automatic` lists contracts, each as `<contract>.checked`:

  ```zig
  const at_contract = sapo.Contract(bytes_module.at, struct {
      pub fn requires(bytes: []const u8, index: usize) bool {
          return index < bytes.len;
      }
      pub fn ensures(result: u8, bytes: []const u8, index: usize) bool {
          return result == bytes[index];
      }
  });

  pub const bytes = sapo.automatic(bytes_module, .{ .contracts = &.{at_contract.checked} });
  ```

- The proof of a function with a contract there checks the contract: it assumes `requires`,
  calls the function, checks `ensures`, and checks `modifies` through goto-instrument, as a hand
  proof with `.contract` does. Then it checks the rule of each value that the call can change,
  and frees a returned slice, as each automatic proof does. The library needs a form of `check`
  that gives the result.
- The report puts a failed `[ensures]` at the line of the function, as it puts
  `[type_invariant]`, since the call of `check` is in Sapo's code. The trail leaves out Sapo's
  `check`.
- A contract whose function the set does not prove stops the build with an error, as an unknown
  name of `.exclude` does. So does a contract of a function that `.exclude` names.
- A method takes a contract as a function does: `sapo.Contract(Counter.add, ...)`.

What it leaves out:

- A generic function. `sapo.Contract` takes one function, and an instance such as `last(u8)` has
  no name that it takes. The set proves each instance with a plain call, as before.
- A function that several sets prove takes the contract of each set that lists it.
- A contract that the module declares itself. The contract stays in the proof file, as decision 15
  put it (ruling 1).

The rulings asked:

1. Where a set finds the contract of a function. Proposed: `.contracts` in the options of the
   set, as a hand proof names its contract in `.contract`. The module then needs no Sapo. The
   alternatives:
   - Each `pub` contract of the proof file, with no option. A contract that is not `pub`, as each
     one of `examples/contract.zig` is, stays out, and the report cannot say why.
   - A clause that the module declares beside its function, as Kani reads `#[kani::requires]` on
     the function, such as `pub fn sapo_requires_at(bytes: []const u8, index: usize) bool`. Each
     set over the module then uses it, but the module names Sapo's clauses among its public
     declarations.
2. What the proof of a function with a contract checks. Proposed: the whole contract, as `check`
   does, and the rules of the values that the call changes. The alternative: `requires` alone, as
   an assume before the call. The proof then takes no steps of goto-instrument, but a hand proof
   must still check `ensures` and `modifies`.
3. A `requires` that no input of the set meets. Proposed: the proof is VACUOUS. The reach check
   of the call comes after the assume of `requires` (decision 38). Such a `requires` can come from
   a `.slice_len_max` that is too small, as in the spike. The alternative: as Kani, the reach
   check comes before the assume, and such a proof is PROVED.
4. The stub of the contract. Proposed: the automatic proof checks the contract, so another proof
   of the file may use its stub, as decision 15 lets a proof do when a hand proof checks the
   contract. The alternatives:
   - A hand proof must still check the contract before another proof uses its stub.
   - Each other proof of the set uses the stub too, at each call of the function, so a set
     proves its functions one at a time.

What the build does:

- The proposal asked for a form of `check` that gives the result. A call of it would put a
  function of Sapo's between the marker and the function under the contract. The rewrite, the
  place of a check, and the trail would read that function as the one that the proof proves.
  So the proof calls the function itself, between two steps of the contract.
- `sapo.ContractCheck` holds three more pointers: `requires`, `before_call` and `after_call`.
  `before_call` keeps the value of `old` and the places of `modifies`, and `after_call` checks
  `ensures`. `check` holds the same steps as inline functions, so a trace of `check` holds no
  call of Sapo's own.
- The proof assumes `requires` before it calls the marker of its call (ruling 3). The manifest
  gives `contract=<places>`, and the proof root exports the pointers of the contract, as for a
  proof with `.contract`. The driver then runs the steps of goto-instrument on the proof.
- The rewrite passes over a call of `before_call` or `after_call` of `sapo_contract.zig`. So do
  the place of a failed `ensures`, of a leak and of a rule of a type, and the trail. The report
  puts a failed `ensures` at the line of the function, as it puts a rule of a type.
- `src/sapo_automatic_contract.zig` finds the contract of each function, and refuses a contract
  of a function that the set does not prove, excludes or skips, and a second contract of one
  function. A stub of a contract that a set checks needs no hand proof (ruling 4).
- `examples/automatic.zig` gives `at` a contract in place of its exclude, and `automatic_at` is
  PROVED. In `examples/automatic_contracts.zig`, `automatic_copy`, with `modifies`, is PROVED, and
  `automatic_last` fails at `[ensures]` at the line of `last`. `automatic_header_sum` is VACUOUS,
  and a proof that uses the stub of `copy` is PROVED.
- A contract of the method `Counter.add` of `examples/type_methods_counters.zig` gave a PROVED
  proof. With `modifies` alone, the proof FAILED at `[type_invariant]` at the line of the method.
- In a set of `std.ascii` with contracts of `lowerString` and `upperString`, 26 of the 27 proofs
  passed. `findIgnoreCasePosLinear` failed at its overflow, as before.
- On 4 x86-64 cores, with an empty cache of results, two runs of `zig build examples` took
  109.7 s and 113.1 s. At the commit before the build, they took 99.8 s and 100.5 s. The build
  adds 10 proofs: `automatic_at` and the 4 of `examples/automatic_contracts.zig`, for each
  architecture.

## 40. Sentinel arguments in automatic proofs (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

An automatic proof (decision 31) makes an argument of a value type, of a pointer `*T` or `*const T`
to one, and of a slice `[]T` or `[]const T` of them. It skips a function with a parameter of a
pointer type with a sentinel, such as `[:0]const u8` or `[*:0]const u8`. Zig names a C string with
these types. In Zig 0.16.0's `std.ascii`, a set skips `orderIgnoreCaseZ` and
`boundedOrderIgnoreCaseZ`, whose parameters are `[*:0]const u8`, with the reason `Sapo makes no
argument of type [*:0]const u8`.

On 2026-12-19 a spike read what Kani does, in its guide to autoharness on Kani's main at commit
9bf41c8 (`docs/src/reference/experimental/autoharness.md`, "Bounded argument generation"):

- Kani makes a `&CStr` argument only under `--bounded-arguments`, beside `&str` and slices of
  other types than primitive integers and floats.
- A C string holds up to 15 bytes and the terminating NUL. The bound of a slice, 16, counts the
  NUL.

The spike gave the walk of a set two more kinds of argument: a slice with a sentinel, `[:s]T`, and
a many-item pointer with one, `[*:s]T`, for each `T` that `sapo.any` makes. The proof gives such an
argument a storage of `.slice_len_max + 1` elements. It fills a slice of up to `.slice_len_max` of
them with `sapo.any_slice`, and writes the sentinel after it. A `[*:s]T` takes the pointer of that
slice. Each element before the sentinel takes any value, the sentinel's value included. It ran on 4
x86-64 cores, with CBMC 6.11.0 and MiniSat:

- `length(text: [*:0]const u8) usize`, a count of the bytes before the sentinel, was PROVED in
  0.96 s. `upper_in_place(text: [*:0]u8) void` was PROVED in 0.91 s, and `words(text: [:0]const
  u16) usize` in 0.90 s.
- `copy_terminated(out: []u8, text: [:0]const u8) usize` copies the sentinel too. It FAILED at
  `[index_out_of_bounds]` where `out` is as long as `text`. The report named the 4 values and the
  length of each argument, as for a slice. The replay test that the report wrote stopped at
  `index out of bounds: index 5, len 4`.
- A set of `std.ascii` gave 29 proofs and skipped no function. `orderIgnoreCaseZ` and
  `boundedOrderIgnoreCaseZ` were PROVED in 1.13 s each. The 3 failures of decision 31 stayed.
- Each argument of an automatic proof has a storage of its own, so no two arguments share memory.
  `boundedOrderIgnoreCaseZ` returns early when `lhs == rhs`, and no input reached that branch. The
  same holds for two slices today. The guide does not say it.

The proposal:

- The walk makes an argument of each pointer type with a sentinel of size slice or many, `[:s]T`
  and `[*:s]T`, `const` or not, for each `T` that `sapo.any` makes. A `[*c]T`, which can be null,
  and a `[*]T` with no sentinel, which has no length, stay skipped.
- The argument holds up to `.slice_len_max` elements before its sentinel, as a slice holds up to
  `.slice_len_max` elements.
- The library gives the same values to a hand proof and to `sapo_any`:
  `sapo.any_sentinel_slice(T, sentinel, storage)` beside `sapo.any_slice`, and
  `sapo.any_new_sentinel_slice(T, sentinel, len_max)` beside `sapo.any_new_slice`.
- The guide says that no two arguments of an automatic proof share memory, and names a hand proof
  as the way to prove a call whose arguments share it.

The rulings asked:

1. Which types the walk makes. Proposed: `[:s]T` and `[*:s]T`, `const` or not, for each sentinel
   and each `T` that `sapo.any` makes. The alternative: `[:0]const u8` and `[*:0]const u8` alone,
   the C strings that most code takes.
2. The elements before the sentinel. Proposed: any value, the sentinel's value included, since the
   type allows it. A `[*:0]` with a 0 before its end is a shorter string, which the proof also
   gives. A `[:0]` with an inner 0 is a value that a Zig caller can make, and a contract excludes
   it when the callers never make it (decision 39). The alternative: no element before the end
   equals the sentinel, as Rust's `CStr` requires. A function that treats `[:0]` as a C string then
   takes no contract, but the proof never gives a `[:0]` with an inner 0.
3. The bound. Proposed: `.slice_len_max` elements before the sentinel, so the storage holds one
   more. The alternative: the sentinel counts, as in Kani, so the argument holds up to
   `.slice_len_max - 1` elements.
4. The library. Proposed: `sapo.any_sentinel_slice` and `sapo.any_new_sentinel_slice`. The
   alternatives:
   - `sapo.any_sentinel_slice` alone. A `sapo_any` then writes its own sentinel after
     `sapo.any_new_slice`.
   - No new name. The set alone makes these values, and a hand proof writes the two lines itself.

What the build does:

- The walk of a set gives a `[:s]T` and a `[*:s]T` the kinds `sentinel_slice` and
  `sentinel_many`, for each `T` that `sapo.any` makes (ruling 1). A `[*]T` and a `[*c]T` stay
  skipped.
- The proof gives such an argument a local of `.slice_len_max + 1` elements (ruling 3).
  `sapo.any_sentinel_slice` fills up to `.slice_len_max` of them with any values, and writes the
  sentinel after them (ruling 2). A `[*:s]T` takes the pointer of that slice.
- `sapo.any_new_sentinel_slice` takes new memory of `len_max + 1` elements, as
  `sapo.any_new_slice` does (ruling 4). A replay takes it from its own buffer.
- The shapes of decision 34 stay as they are. A generic function with a parameter such as
  `[:0]const T` takes no shape, and the set skips it. A test of the shapes reader pins it.
- In `examples/sentinel.zig`, `automatic_copy_terminated` fails at `[index_out_of_bounds]`,
  where `copy_terminated` writes its 0 past the end of `out`. The other 3 automatic proofs and
  the 2 hand proofs are PROVED. A hand proof over a text needs `.unwind`: without it, CBMC did not
  end the proof of `length` in 600 s.
- A set of `std.ascii` gave 29 proofs and skipped none. 26 passed, and the 3 failures of decision
  31 stayed. With the contracts of decision 39, 28 of the 29 passed. On 4 x86-64 cores, two runs
  of `sapo verify` on the 29 proofs took 17.8 s and 17.2 s.
- On 4 x86-64 cores, with an empty cache of results, two runs of `zig build examples` took
  116.2 s and 121.6 s. At the commit before the build, they took 112.2 s and 113.6 s. The build
  adds 12 proofs: the 6 of `examples/sentinel.zig`, for each architecture.

## 41. Shapes through aliases and imports (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-19, as "What the build does" at the end of this entry says.

Decision 34 reads the shape of each parameter of a generic function from the source of the set's
module. It reads each function that a container declares with `fn`. A module can also name a
function with a declaration, and Zig 0.16.0's std does it often:

- `std.mem` declares `pub const indexOfScalar = findScalar;`, a deprecated alias.
- `std.math` declares `pub const sqrt = @import("math/sqrt.zig").sqrt;`.
- `std.math` declares `pub const floatMax = float.floatMax;`, where `const float =
  @import("math/float.zig");`.

The library looks up the shapes of a function by the name of its declaration in the module. It
finds none for these functions, so the set skips each one with the reason `it is generic, and sapo
read no shape of its parameters`. Decision 34 records this for `std.math.gcd`.

On 2026-12-19 a census gave sets with no option to 10 modules of std: `mem`, `math`, `fmt`,
`unicode`, `ascii`, `sort`, `fs.path`, `base64`, `leb` and `Uri`. It wrote the tables with
`sapo shapes` and `sapo refusals`, compiled the proof file to C, and read the manifest and the
skips. It gave 223 proofs and 196 skips:

- 99 generic functions with no shapes. 78 of them are declarations: 19 name a function of their
  own file, 46 name one as `@import("<file>").<name>`, and 13 name one through a declaration
  of an import, as `float.floatMax`.
- 32 instances that Zig refuses, 20 arguments of other types, 18 functions that return a type,
  15 `comptime` parameters with no value, 8 parameters of another shape, and 4 instances that
  stay generic.

Kani has no such gap. Its autoharness considers each function that the crate defines, and
instantiates a generic one from the compiler's types (`docs/src/reference/experimental/
autoharness.md` at commit 9bf41c8, "Selecting functions"). A re-export makes no new function.

A spike then gave the step a pass over each public declaration of the set's module. When the value
of the declaration names a function, through a name of the container or of its file, a field
access or an `@import`, the step reads that function's parameters under the name of the
declaration. It follows each name as the step follows the module of a set, to
`follow_depth_max`. On 4 x86-64 cores, with CBMC 6.11.0 and MiniSat:

- 75 of the 99 functions took shapes. The census gave 254 proofs and 165 skips. Zig refused 75
  instances in place of 32: most are functions of `std.math` that take no `u8`, the default type.
- Of the 31 new proofs, 20 were PROVED, among them `indexOf(u8)` and the other searches of
  `std.mem`, `sqrt(u8)` and `powi(u8)`. 11 FAILED, each at a precondition or an overflow:
  - `indexOfMin`, `indexOfMax` and `indexOfMinMax` assert a slice that is not empty;
  - `log`, `log2`, `log10` and `log10_int` assert a value that is not 0, `log_int` a base above 1
    and a value above 0, and `gcd` an argument that is not 0;
  - `pow` fails at `[unwrap_error]`, where it calls `powi(T, x, y) catch unreachable` and `powi`
    returns an error, and `lcm` overflows.
- The 31 proofs took 354 s in all on a C file of 4.9 MB, 9 to 27 s each, and `indexOf(u8)` 150 s.
- The proof of `log(u8)` also failed at `[no-body]`: CBMC has no body for `__floatunsidf`, the
  conversion of an unsigned integer to a double that the C backend calls.
- The step of the shapes took 16 ms on the census in place of 12 ms. The step of the refusals
  took 4.0 s in place of 2.6 s, since it compiles 43 more instances.
- 24 generic functions still take no shapes. 16 take a `comptime` function, such as
  `std.sort.binarySearch`. 4 are declarations whose value is a `switch` on the byte order, as
  `readPackedIntNative`. 4 have parameters of other shapes, as `[]const []const T`.

The proposal:

- The step reads each public declaration of each container that it reads, as it reads each `fn`.
  When the value names a function, the step reads that function's parameters under the name of
  the declaration and the `@typeName` of the container. It reads the function whether or not it
  is `pub`, since a program calls it through the public name.
- A value names a function when it is a name of the container or of its file, a field access of
  such a value, or `@import` of a file, of `std`, or of a module that the proof file imports by
  name. The step follows at most `follow_depth_max` declarations, 32, from the module to the
  function. A value of another form, such as a `switch`, names no function.
- The walk names the proof after the first declaration of the function, as decision 31 rules. In
  `std.mem` that is the deprecated name: `automatic_indexOfScalar_u8`.
- An example module names a generic function from another file and an alias of a function of
  its own, and the guide says where the step looks.

The rulings asked:

1. The declarations that the step follows. Proposed: each value that names a function through
   names, field accesses and imports, the three forms of the census. The alternative: a name of
   the same file alone, as `pub const indexOfScalar = findScalar;`. That gives 19 of the 78.
2. The containers. Proposed: each container that the step reads, the module and each public type
   inside it to `types_depth_max`, as for each `fn`. The alternative: the module's top level
   alone, as the spike reads.
3. A function that is not `pub`, which a public declaration names. Proposed: the step reads it,
   since the declaration makes it a function of the module. The alternative: the set skips it,
   as the step skips a function that is not `pub`.
4. The name of a proof whose function has two names. Proposed: the first declaration, as decision
   31 rules, so `std.mem`'s proofs take its deprecated names. The alternative amends decision 31:
   the name that `fn` declares, when the module declares it. `std.mem`'s proofs then take
   `findScalar`, and the proof of `std.ascii.indexOfIgnoreCasePosLinear` becomes
   `automatic_findIgnoreCasePosLinear`. That changes a name in the report, a breaking change.

What the build does:

- `sapo shapes` reads each public declaration of the module, and of each public type of the
  module to `types_depth_max` (ruling 2). When the value names a function, the step writes that
  function's parameters under the name of the declaration and the holder of its container. It
  reads the function whether or not it is `pub` (ruling 3).
- The step follows a name, a field access and an `@import`, to `follow_depth_max` steps
  (ruling 1). It looks up a name in the container of the declaration, and then at the top level
  of the file. A name that only a container between the two declares names no function. A field
  access of a container that the file declares, as `Inner.add`, reads that container.
- The walk and the names of the proofs stay as they are (ruling 4).
- On the census of the 10 modules of std, the step wrote the same 306 entries as the spike. So
  the census gives 254 proofs and 165 skips, as above.
- In `examples/aliases.zig`, a set with `.types = &.{u8}` proves 4 functions that its module
  names with declarations. One is a function of the same file that is not `pub`. Two are
  functions of another file, through a declaration and through an `@import`. One is `Range.has`
  of a type. `automatic_midpoint_u8` fails at `[integer_overflow]`, and the other 3 are PROVED.
- On 4 x86-64 cores, with an empty cache of results, four runs of `zig build examples` took
  113.4 s to 121.1 s. At the commit before the build, a run took 124.2 s. The build adds 8
  proofs: the 4 of `examples/aliases.zig`, for each architecture.

## 42. Float conversions under CBMC (2026-12-19)

**Ruled** on 2026-12-19. The owner took the proposed answer of each of the four rulings. Built on
2026-12-20, as "What the build does" at the end of this entry says.

Zig 0.16.0's C backend writes each conversion between an integer and a float as a call of a
function of compiler-rt. It also writes each cast between two float types as such a call. `zig.h`
declares each function with its macro `zig_convert_builtin`. For example:

- `__floatunsidf` for `@floatFromInt` of a `u32` to an `f64`;
- `__fixunsdfsi` for `@intFromFloat` of an `f64` to a `u32`;
- `__truncdfsf2` for `@floatCast` of an `f64` to an `f32`;
- `__extendsfdf2` for an `f32` that becomes an `f64`.

An integer of 8 or 16 bits converts through the function of 32 bits.

CBMC 6.11.0 has a body for none of them. It takes each result as any value. So the proof fails at
`[no-body]`, and also at each check that reads the result. A proof that a `u16` comes back through
an `f64` fails, though Zig gives it back for each value. In the census of decision 41, the proof of
`std.math.log(u8)` failed at `[no-body] no body for callee __floatunsidf`.

On 2026-12-19 a census proved 86 small proofs on x86-64:

- a conversion from and to each of `u8`, `u16`, `u32`, `u64`, `u128`, `i8`, `i16`, `i32`, `i64`
  and `i128`, for `f32` and for `f64`;
- each cast between `f32` and `f64`;
- 14 math builtins, `@mod`, `@rem`, `@mulAdd`, `@min` and a division, for `f32` and for `f64`;
- an addition of 1 and a conversion from a `u32`, for `f16`, `f80` and `f128`.

The census gave:

- 47 FAILED. 45 fail at a conversion or a cast, at each width. The proofs of `@tan` fail at
  `[no-body]` for `tan` and `tanf`: CBMC's library has no `tan`.
- 38 PROVED: the arithmetic of `f16`, `f32`, `f64` and `f128`, and each other math builtin. These
  are `@sqrt`, `@floor`, `@ceil`, `@trunc`, `@round`, `@abs`, `@sin`, `@cos`, `@exp`, `@exp2`,
  `@log`, `@log2`, `@log10`, `@mod`, `@rem`, `@mulAdd` and `@min`.
- 1 VACUOUS: the proof that adds 1 to an `f80`, since no value of `sapo.any(f80)` is between 1 and
  4.

CBMC's own models of the math library hold two kinds of function (`src/ansi-c/library/math.c` at
the tag `cbmc-6.11.0`):

- Exact models: `fabs`, `sqrt`, `floor`, `ceil`, `trunc`, `round`, `fmod`, `fmin`, `fmax` and
  `fma`.
- Bounds: `sin` and `cos` give any value from -1 to 1, with `sin(0)` 0 and `cos(0)` 1. `exp`, `log`,
  `log2`, `log10` and `pow` give any value between two bounds of an approximation, such as
  Schraudolph's of 1999 for `exp`. `exp2` calls `pow`. So a proof that `@exp(0)` is 1 fails, and
  proofs that `@sin(0)` is 0 and `@log(1)` is 0 pass.

An `f80` is not the type of the machine under CBMC. On x86-64, `zig.h` names an `f80` `long double`,
since `LDBL_MANT_DIG` is 64 under `zig cc`. CBMC 6.11.0 sets the width of `long double` to 128 bits
on x86-64 (`set_arch_spec_x86_64` in `src/util/config.cpp`). It holds such a type as an IEEE
binary128 (`long_double_type` in `src/util/c_types.cpp`). So CBMC computes an `f80` with 113 bits of
significand in place of 64. The x87 bits of 1.0, `0x3fff8000000000000000`, are another value under
CBMC, so `sapo.any(f80)` covers no value above 0.5. On aarch64, `zig.h` has no type for an `f80`
and calls compiler-rt for its arithmetic and its comparisons, such as `__addxf3` and `__gexf2`.
CBMC has no body for them.

A spike gave the prelude of the driver a body for each conversion of `zig.h`. Each body is the C
cast: `zig_f64 __floatunsidf(uint32_t arg) { return (zig_f64)arg; }`. It wrote 80 bodies. Each of
`f16`, `f32`, `f64`, `f80` and `f128` has 12 conversions, from and to an integer of 32, 64 or 128
bits, signed or not. The other 20 are the casts between two of them. Each is under
`zig.h`'s `#if zig_has_f<bits>`, and the 128-bit ones also under `zig_has_int128`. The prelude
follows the C of `zig.h`, so its types and its tests are known there. On 4 x86-64 cores:

- 83 of the 86 proofs PROVED. The 2 proofs of `@tan` still failed, and the `f80` proof stayed
  VACUOUS.
- CBMC gives the value that Zig gives, since it computes a C cast as IEEE 754 does. A `u32` of
  16777217 rounds to the even 16777216.0 in an `f32`, and the largest `u64` rounds up to 2^64 in
  an `f64`. The least `i128` is exact. `@intFromFloat` of -2.9 gives -2. `@floatCast` of `1 +
  2^-24` gives 1.0 in an `f32`. A proof that each `u32` comes back through an `f64` PROVED. The
  proof for a `u64` FAILED at `0xfffffffffffffeaa`, which an `f64` does not hold.
- An `f64` out of the range of a `u8` failed at `[float_to_int_out_of_bounds]` alone, at the Zig
  line: Zig's own check is before the call, and CBMC writes no check of its own in the cast.
- On aarch64, the same proofs gave the same results, except the 2 proofs of an `f80`. Each failed
  at `[no-body]`.
- The proof of `std.math.log(u8)` failed at its preconditions alone, `x != 0` among them.
- The 4 proofs of `examples/basic.zig` convert no float. Three runs of them took 1.69 s to
  1.92 s, and 1.71 s to 1.91 s without the bodies.

The proposal:

- The prelude holds a body for each conversion and each cast of `zig.h`, as the spike wrote them.
- `sapo.any(f80)` refuses at compile time, with the reason, and a set skips a function with a
  parameter of type `f80`.
- `tan`, `tanf` and `tanl` get bodies in the form of CBMC's `sin`.
- The guide and the README's trusted base list the functions that CBMC models by bounds.
- An example shows a proof of a conversion, and a slip that it finds.

The rulings asked:

1. The conversions that get a body. Proposed: each conversion and each cast that `zig.h` declares,
   for each float type that the C has, as the spike wrote them. The alternative: those of `f32`
   and `f64` alone, 24 conversions and 2 casts, the widths that CBMC computes with the bits of the
   machine.
2. `f80`. Proposed: `sapo.any(f80)` refuses at compile time, and a set skips a function with an
   `f80` parameter. The guide says that CBMC computes an `f80` as a binary128 on x86-64. The
   alternative: the guide alone, so `sapo.any(f80)` stays and gives only values near 0.
3. `@tan`. Proposed: a body in the form of CBMC's `sin`: NaN for NaN or an infinity, 0 for 0, and
   any value for each other input. Then a proof that reaches `@tan` only for a check of memory
   passes. The alternative: no body, so each proof that reaches `@tan` fails at `[no-body]`, which
   says that CBMC has no model of it.
4. A failure through a function that CBMC models by bounds, such as `@exp`. Proposed: the guide
   and the README's trusted base name each such function. They say that the replay test of a
   failure shows whether the failure is real. The alternative: the report also writes a note at
   each failure whose trace calls one of them.

What the build does:

- The prelude holds a body for each conversion and each cast that `zig.h` declares, 80 in all
  (ruling 1). `rewrite_floats.zig` writes them at compile time, each under the guards of its
  types in `zig.h`.
- `sapo.any` of an 80-bit float is a compile error that gives the reason (ruling 2). That holds
  for `f80`, and for `c_longdouble` on x86-64. An automatic set skips a function with such a
  parameter, as `Sapo makes no argument of type f80`.
- `tan`, `tanf` and `tanl` give NaN for NaN and the infinities, and 0 for 0 (ruling 3). For each
  other input they give a finite value, not any value: the tangent of a finite float is a finite
  number. A first body that gave any value failed the census's proofs of `@tan`, at a check that
  the result is not NaN.
- The guide's section "Floats" and the README's trusted base name each function that CBMC models
  by bounds. They say to run the replay test of a failure through one of them (ruling 4).
- With the build, the census holds 85 proofs, since the proof that adds 1 to a `sapo.any(f80)`
  no longer compiles. On x86-64 each of the 85 PROVED. On aarch64, 84 PROVED, and the proof of an
  `f80` from a `u32` failed at `[no-body]` for `__floatunsixf`: `zig.h` has no type for an `f80`
  there, so the prelude gives it no bodies.
- The list above names `fmod` an exact model, and it is not. CBMC 6.11.0's `fmod` gives 0.0 for 7
  and 3, for 8.5 and 3, and for -8.5 and 3, also in C with no Zig. The census's proofs of `@rem`
  passed, since they check only that the result is not NaN. A proof that `@rem` of 7.0 and 3.0 is
  1.0 fails. Sapo gives `fmod` no body of its own, and the guide, the README and design §7 name the
  fault.
- Zig 0.16.0 writes no check of a NaN in `@intFromFloat`. Of a NaN to a `u8`, the native Debug
  build gave 0 and the C gave 255, with no panic. So the first slip of the example, a NaN that
  reached the conversion, PROVED. Design §11 lists the gap.
- `examples/floats.zig` holds 5 proofs. `proof_percent_byte` fails at
  `[float_to_int_out_of_bounds]` for the input 100.0, and its replay test stops with Zig's panic.
  A `u32` comes back through an `f64`, and not through an `f32`, where 33726210 rounds to another
  value. The tangent of 0 is 0.
- The census's file of 86 proofs did not compile. Its manifest passed Zig's default quota of 1000
  backward branches in `src/sapo_proofs.zig`, so the census holds its proofs in three files.
- On 4 x86-64 cores, with an empty cache of results, three runs of `zig build examples` took 129.3 s
  to 139.3 s. At the commit before the build, two runs took 122.7 s and 122.9 s. A first run there
  took 170.1 s, since it also filled Zig's cache. The build adds 10 proofs, the 5 of
  `examples/floats.zig` for each architecture, and a replay test.

## 43. Float inputs as values (2026-12-20)

**Ruled** on 2026-12-20. The owner took the proposed form of a value. Built on 2026-12-20.

`sapo.any` of a float took the bits of its width from the nondet function of an unsigned integer,
and cast them. So the trace named the integer, and the report gave a float input as an integer. The
input 100.0 of `examples/floats.zig` showed as `input u64 = 4636737291354636288
(0x4059000000000000)`, and a reader had to decode the bits.

The report now gives `input f64 = 100 (0x4059000000000000)`.

### How the report learns the type

Each float takes the bits of its width from a function of its own name: `sapo_nondet_f16`,
`sapo_nondet_f32`, `sapo_nondet_f64` and `sapo_nondet_f128`. Each returns an unsigned integer of
the width, and the prelude gives it the body of the integer's function. An `f128` calls its
function twice, the high 64 bits first, as `sapo.any(u128)` takes its two values. The replay does
not change: it reads the bits of each nondet value in order, and a native `sapo.any` of a float
takes them as it takes those of an integer.

This beat two alternatives:

- A nondet function that returns the float, as `zig_f64 sapo_nondet_f64(void)`, so that CBMC writes
  the value in its trace. `zig.h` names `f16` and `f128` with types that depend on the target and
  the C compiler. The replay would also need the bits from CBMC's text of a float.
- A marker call before each float input, as the arguments of an automatic proof have. It adds a
  step to each input and a state to the reader of the trace. The name of the function gives the
  same fact.

### How the report writes a value

The ruling: Zig's shortest decimal that gives back the float (`{d}`), from a magnitude of 1e-6 up
to 1e21, and Zig's scientific form (`{e}`) outside. JavaScript writes a number with the same bounds.

- A zero is `0` or `-0`. Both forms write a NaN and an infinity as `nan`, `inf` and `-inf`.
- A single value keeps its bits in parentheses, so the sign and the payload of a NaN show. A run of
  values, as `sapo.any([3]f32)` gives, shows the values alone, as a run of integers does.
- Zig's decimal form of 1e300 writes each of its 301 digits. Of an `f128` of 1e4000, it writes
  `(float)`. The bound of 1e21 keeps both away.
- The shortest text is not always the exact value. The largest `f16`, 65504, shows as `65500`, the
  shortest decimal that gives it back. The bits give the exact value.

This beat two alternatives:

- Zig's scientific form for each value. `1e2` and `2.5499999999999997e2` read worse than `100` and
  `254.99999999999997`.
- C's hexadecimal form, as `0x1.9p6` for 100. It is exact, but few readers decode it at a glance.

### What the build does

- The report of a failure names the float type of each float input, and gives its value. The two
  parts of an `f128` show as one input.
- A filter of the report that reads `input u64` for an `f64` input must read `input f64`.
- `examples/floats.zig` holds 8 proofs. Three new proofs fail as they expect, at an `f128` of 0.1
  that does not come back through an `f64`, at the largest `f16` plus 32, and at a sum of three
  `f32` values in two orders. Their reports show `input f128 = 0.1
  (0x3ffb999999999999999999999999999a)`, `input f16 = 65500 (0x7bff)` and `input f32 (3 values) =`
  with three values.


## 44. Integer inputs in their own type (2026-12-20)

**Ruled** on 2026-12-20. The owner took the proposed name of a type: its signedness and its width.
Built on 2026-12-20.

`sapo.any` of an integer took its bits from the nondet function of its unsigned storage: `u8`,
`u16`, `u32` or `u64`. So the report named the storage type, and gave the value of each bit of it.
The input -1 of `sapo.any(i32)` showed as `input u32 = 4294967295 (0xffffffff)`. A `u7` showed the 8
bits of its byte. CBMC can give the eighth bit any value, since the proof does not read it, so the
report could give 255 for a `u7`.

The report now gives `input i32 = -1 (0xffffffff)` and `input u7 = 127 (0x7f)`.

### How the report learns the type

Each integer type other than the four storage types takes its bits from a function of its own name:
`sapo_nondet_`, then its signedness and its width, as `sapo_nondet_i32` and `sapo_nondet_u7`. The
function returns the unsigned storage of the width, since an integer of another width cannot cross
an extern call (§3 of the design). An integer of more than 64 bits calls its function once for each
64 bits, the high bits first, as before.

The library declares each function with `@extern`, so the C declares it as `zig_extern uint8_t
sapo_nondet_u7(void);`. The driver gives each such declaration that the prelude does not define a
body with no value. The replay does not change: it reads the bits of each nondet value in order.

The ruling: the name holds the signedness and the width. So `usize` shows as `u64`, and `c_int` as
`i32`, on x86-64 and aarch64. This beat two alternatives:

- The name of the type in the proof, as `sapo_nondet_usize` and `sapo_nondet_c_int`. The width of
  `usize` and of `c_int` depends on the target, so the driver would need a table of the widths of
  each target to read the bits.
- A marker call before each input, as for a float (decision 43). It adds a step to each input and a
  state to the reader of the trace. The name of the function gives the same fact.

### How the report writes a value

- The report takes the bits of the type's width, the low bits of the storage, and gives their value
  in the type: two's complement for a signed type. The hexadecimal holds the same bits, as `0x10`
  for an `i5` of -16.
- A run of bytes keeps two hexadecimal digits for each byte.
- The parts of an integer of more than 64 bits show as one input. The standard library's big
  integers give its decimal at any width, as for a `u256`.

This beat the decimal of a value of up to 128 bits through a `u128`, and its hexadecimal alone past
128 bits. A reader compares a value with the decimal constants of the proof, and the big integers
cost the driver no dependency.

### What the build does

- The report names each integer input by its signedness and its width, and gives its value in that
  type. A filter of the report that reads `input u32` for an `i32` input must read `input i32`.
- `examples/inputs.zig` holds 6 proofs. Five fail as they expect, at a `c_int` of -2147483648,
  which shows as an `i32`, a `u7` of 127, an `i5` of -16, a `u128` of 2^128 - 1 and an `i100` of
  -2^99. Two replay tests give the values of the `c_int` and of the `i100` to their proofs, and each
  stops at the overflow.

## 45. An exact remainder of a float (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer. The answers: an exact body with its
bounds assumed, the same body for an `f128`, an `f16` through `fmodf`, and a note on `@mod`. Built
on 2026-12-20.

`@rem` of a float calls `fmodf`, `fmod`, `fmodq` or `__fmodh`, for an `f32`, an `f64`, an `f128` or
an `f16` (design §3). CBMC 6.11.0 computes `fmod` and `fmodf` as `x - (x / y) * y`, with each step
rounded. Its source says that this "matches neither fmod() nor IEEE"
(`src/solvers/flattening/boolbv_floatbv_mod_rem.cpp`). So 7 rem 3 gave 0, where the remainder is 1.
CBMC has no body for `fmodq` and `__fmodh`, so a proof that reached one failed at `[no-body]`.
Decision 42 named the fault and gave `fmod` no body.

### The body

The prelude now gives `fmodf`, `fmod` and `fmodq` a body each, from one C macro
(`rewrite_remainder.zig`). The body reads the bits of its two values. It gives each significand its
top bit, and then the remainder is `x * 2^d mod y`, where `d` is the difference of the exponents.
The body computes `2^d mod y` by squares and doublings, one bit of `d` a step. It computes each
product modulo `y` by doublings and sums, one bit of a factor a step. Each value stays less than
`y`, so the result is exact, as IEEE 754 states.

The body also assumes the bounds of its result: its magnitude is less than that of y, and at most
that of x. Each fmod meets these bounds, and with them CBMC proves a bound of a proof's own at once.

`__fmodh` converts its two values to `f32`, calls `fmodf`, and converts the result back. Each `f16`
converts to an `f32` exactly, and the remainder fits in an `f16`, so the result is exact.

The ruling beat these alternatives:

- The same body with no assumed bounds. With the long division below, CBMC did not prove the
  bounds over each pair of `f32` values in 900 s.
- Bounds alone, as for `tan` (decision 42): any value less than y in magnitude, with the sign of x.
  It never lets wrong code pass, but a proof that 7 rem 3 is 1 fails.
- `[no-body]` for an `f128` or an `f16`, as before.

### The steps of the body

The owner ruled on a long division of the significands, one bit of the quotient a step. That body
needs a step for each value of `d`: 276 for an `f32`, 2,097 for an `f64` and 32,877 for an `f128`.
Through Sapo, with MiniSat, a proof that 7 rem 3 is 1 for an `f128` gave no result in 600 s, and
held 6,683 MiB. At the default limit of 4,096 MiB it stopped at the limit. So the build takes the
remainder by squares: `d` has at most 9, 12 or 16 bits, and a product takes one step for each bit
of the significand. The result is the same exact value.

Each measure is of CBMC 6.11.0 on 4 x86-64 cores, on C of the body with no Zig:

| Check | Long division | Squares |
| --- | --- | --- |
| 7 rem 3 is 1, `f64` | 2.4 s, Kissat | 1.5 s, MiniSat |
| 7 rem 3 is 1, `f128` | 83 s, Kissat | 7.7 s, MiniSat; 18.3 s, Kissat |
| Bounds over each pair of `f32` values | 6.4 s, Kissat | 2.0 s, MiniSat; 6.5 s, Kissat |
| Bounds over each pair of `f64` values | 279 s, Kissat | 62.7 s, MiniSat; 65.9 s, Kissat |
| A pair of `f32` values whose remainder is 0.5 | found in 10 s, Kissat | found in 2.5 s, MiniSat; 6.6 s, Kissat |
| A pair of `f64` values whose remainder is 0.5 | not run | found in 84.9 s, MiniSat |
| A pair of `f128` values below 10^6 whose remainder is 0.5 | not run | no result in 900 s, MiniSat |

Natively, the long division gave the bits of libc's `fmod` and `fmodf` on 20,000,000 pairs of each
width, and of libquadmath's `fmodq` on 2,000,000 pairs. The squares gave the bits of all three on
5,000,000 pairs of each width.

### Loops under an `.unwind`

The body has five loops, each with a fixed count. A proof that sets `.unwind` would cut them, and
its unwinding assertions would fail. So the driver gives each loop of each body its count and one
more with `--unwindset`, beside the loop of CBMC's write set (`cbmc_contracts.unwindset`). CBMC
takes an entry for a function that the program does not hold, with no warning.

### `@mod`

zig.h writes `@mod` of a float as `lhs - floor(lhs / rhs) * rhs`, with each step rounded. LLVM's
`@mod` takes a remainder, adds `rhs`, and takes a second remainder. So `@mod(-1e-20, 1.0)` gave 0
with LLVM, and 1 with Zig's own x86-64 backend and with the C. The ruling keeps zig.h's formula,
and the guide says that a proof of `@mod` of a float checks it. This beat two alternatives:

- LLVM's steps for each `@mod` of a float. Sapo would then check another computation than the C
  that it reads.
- No change and no note.

### What the build does

- A proof that reads `@rem` of an `f32` or an `f64` gets the exact remainder, so its verdict can
  change. A check that failed on correct code passes. A check that passed on a wrong value fails.
  A proof that reached `@rem` of an `f16` or an `f128` no longer fails at `[no-body]`.
- `@rem` of an 80-bit float calls `__fmodx`, which still has no body (decision 42).
- `examples/remainder.zig` holds 4 proofs. A function that wraps an angle into degrees from 0 to
  360 meets its bounds. A proof that the angle is less than 360 fails as it expects, since a small
  negative remainder plus 360 rounds to 360. Its replay test stops at the same assert. 7 rem 3 is
  1 for an `f16`, an `f32`, an `f64` and an `f128`. A proof with `.unwind = 2` proves that 10 rem
  4 is 2.
- A test compiles the bodies natively. It holds them to Zig's own `@rem` on 200,000 pairs of
  `f32`, `f64` and `f16` values, and on 50,000 pairs of `f128` values. There the assumed bounds
  stop the test where they do not hold.
- A search over many `f128` values can pass its time limit and end NOT DECIDED, as the table shows.
- Decision 42's note on `fmod` is history: Sapo now gives `fmod` a body.

## 46. Composite inputs as Zig values (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer. The answers: the type's name as
`@typeName` gives it, values with no bits inside a composite input, bytes as a string literal, and
a slice cut to its length. Built on 2026-12-20.

The report gave each scalar part of an input on a line of its own. `sapo.any(Point)` of a struct of
an `i16`, a `u8` and an `f32` gave three lines with no names of fields:

```text
    input i16 = -5 (0xfffb) at struct_proof.zig:7
    input u8 = 7 (0x7) at struct_proof.zig:7
    input f32 = 0 (0x0) at struct_proof.zig:7
```

An enum gave the number of its tag, and an optional a bool and then its payload. A slice gave each
element of its storage, then its length. The report now gives one line for each call of `sapo.any`:

```text
    input struct_proof.Point = .{ .x = -5, .y = 7, .scale = 0 } at struct_proof.zig:7
```

### How the report learns the shape

`sapo.any` of a composite type marks its value in the trace. A mark is a call of an extern that
takes nothing and gives nothing, whose name holds a kind and a name in hexadecimal, as the name of a
check holds its message (decision 4). The driver gives each mark an empty body, so CBMC's trace
holds each call in order, among the calls of the nondet functions:

- `sapo_input_<kind>_<type>` starts the value. The kinds are a struct, a list, which is an array, a
  vector or a tuple, the bytes of an array of `u8`, a slice, the bytes of a slice of `u8`, an
  optional, an error union, an error, an enum, a union, a packed struct and a type that declares
  `sapo_any`.
- `sapo_input_field_<name>` comes before each field of a struct.
- `sapo_input_name_<name>` names the tag of an enum or an error. An `inline for` compares the tag
  with each field, and calls the mark of the field that the tag names. So the driver needs no table
  of the values of an enum.
- `sapo_input_end` ends the value.

The makers of composite values moved to `src/sapo_composite.zig`. The driver maps an inline
function of that file to the line of its caller, as it maps one of `sapo.zig` (design §4). Each
mark's name is a declaration of its own, since Zig counts the backward branches of each declaration
apart. With the names in the caller's count, an enum of 256 tags passed Zig's limit of 1000.

This beat two alternatives:

- A table of the shape of each type in the manifest, which the driver matches with the nondet calls
  in order. A proof can call `sapo.any` in a branch or a loop, so the order of the calls does not
  follow from the text of the proof. And Zig's comptime has no list that grows across calls, so the
  library cannot collect each type.
- The name of the type and the field in each nondet function, as decision 44 names an integer
  type. The trace still would not say where a struct ends, or where the elements of a slice stop.

### The rulings

1. The line names the type as `@typeName` gives it, which is the name that the Zig compiler gives
   in an error: `struct_proof.Point`. This beat the name with no path of its module, as `Point`.
   Sapo would need a rule of its own to shorten the name of a generic type.
2. A value inside a composite input shows no bits. The replay test holds every bit, and a scalar
   input on its own line keeps its bits. This beat each value with its bits, which makes the lines
   about twice as long.
3. An array or a slice of `u8` shows as a string literal, as Zig's `std.zig.fmtString` writes it:
   `"h\n"`. This beat hexadecimal bytes in a literal, at six characters for each byte, and the
   hexadecimal digits of a run of bytes, which are not a Zig value inside a struct.
4. A slice shows its elements up to its length, the last value inside its marks. The proof reads
   no element past the length. This beat each element of the storage, then the length.

### Choices with no ruling

- A packed struct shows the value of its backing integer, with its bits. Its fields are bits of one
  nondet value, and the driver would need the width and the type of each field.
- A type that declares `sapo_any` shows the inputs that its `sapo_any` took, as `sapo_any(3, 9)`.
  Code of the proof makes its fields from them, and the trace holds the inputs alone.
- A `bool` inside a composite input shows as `true` or `false`, as Zig writes it. A `bool` on its
  own line keeps `TRUE` or `FALSE`.
- An enum's tag that names no field shows as `@enumFromInt(7)`. A union's tag with no payload shows
  alone, as `.none`, and a payload of no bits as `{}`.
- Inputs of one type from one line still join into a run, composite inputs as well: a loop of
  `sapo.any(Point)` gives `input p.Point (3 values) = .{ .x = 0 }, .{ .x = 6 }, .{ .x = 0 }`.
- A trace that ends inside a composite input shows the values that came.
- The name of an anonymous struct holds a number that Zig picks, as
  `kinds.proof_custom_and_open__struct_3436`. The guide asks for a named type.

### What the marks cost

Each mark is a call, so CBMC has more steps to run. Three proofs with many composite inputs, each
PROVED, CBMC 6.11.0 with MiniSat, the median of three runs on 4 x86-64 cores:

| Proof | Before | After |
| --- | --- | --- |
| `sapo.any` of an enum of 256 tags | 0.42 s, 43 MiB | 0.49 s, 49 MiB |
| `sapo.any([64]Point)` of a struct of 3 fields | 2.86 s, 139 MiB | 3.12 s, 146 MiB |
| `sapo.any([16]?struct { a: u8, b: ?u8 })` | 0.69 s, 51 MiB | 0.83 s, 59 MiB |

### What the build does

- The report of a failure gives each composite input on one line, in place of one line for each
  scalar part. A filter of the report that reads `input u8 (4 values)` for a slice must read
  `input []u8 = "..."`.
- The replay does not change: each mark does nothing in a native build, so the replay reads the
  same values in the same order.
- `examples/composite.zig` holds 3 proofs. A store of keys runs a put with a body, and no put
  without one. A proof that a put of up to 512 bytes runs fails as it expects, at a request of the
  put of 512 bytes. A lookup that compares the start of each key fails as it expects, at a key of
  one byte. Its replay test stops at the first assert.
- `examples/composite_kinds.zig` holds 4 proofs. Each one fails at one value of each of its
  inputs alone, so the check of the examples holds the whole line of an input of each kind.
  It also shows that a tuple and an error set take the names of their fields, as
  `struct { u8, bool }` and `error{Full,ReadOnly}`.

## 47. Loop termination (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer. The answers: an option of
`sapo.loop_invariant`, an unsigned integer or a tuple of them, the check `[loop_decreases]`, and no
change to a loop invariant without one. Built on 2026-12-20.

A loop invariant proves what holds when a loop ends (decision 21). CBMC replaces the loop with the
invariant, so a proof of a loop that never ends passed. `.decreases` names a function that gives a
value, and CBMC checks that each pass of the loop lowers it:

```zig
sapo.loop_invariant(count_grid, grid_holds, .{ .values = &.{ "row", "cell", "rows", "total" }, .decreases = grid_falls }),
```

### What CBMC checks

CBMC 6.11.0 reads a key `decreases` in the file of loop contracts, beside `invariants`. A spike on
2026-12-20 showed these facts:

- CBMC adds the property `<function>.loop_decreases.<n>`, "Check variant decreases after step for
  loop", of the property class `loop_decreases`. A pass that does not lower the value fails it.
- A list of values separated by commas is ordered field by field: `a0 - t1, 0` passed on a loop
  that raises `t1`, and `0, t1` failed.
- CBMC checks only that the value falls. A value of `-(long long)t1` fell below 0 and passed.
- A call `f(t1, a0)` in the expression works when the proof does not call `f`, so that DFCC gives
  it no parameter for its write set, and when each call that `f` makes is inlined. Otherwise the
  calls of zig.h's helpers got nondeterministic arguments. So the proof root exports a pointer to
  the function, as it does for `holds`, and the driver inlines it.
- The C backend names the fields of a tuple `f0`, `f1` and on (design §3). So a tuple's
  expression is `f(t1, a0).f0, f(t1, a0).f1`.

### The rulings

1. `.decreases` is an option of `sapo.loop_invariant`: a function that takes the values of `holds`
   and gives the value. This beat an entry of its own in `.loop_invariants`, which names the
   function and the loop a second time, and a name of a value in `.values`, which cannot give a
   difference such as `high - low`.
2. The value is an unsigned integer, or a tuple of 1 to 8 of them, which CBMC orders field by
   field. `sapo.loop_invariant` refuses each other type at compile time. An unsigned value cannot
   fall forever. This beat a signed value with a check that it stays at 0 or more, which adds a
   property that Sapo would write, and an integer alone, which cannot show a loop whose inner count
   starts again, as the grid of `examples/loop_termination.zig` does.
3. A pass that does not lower the value fails as `[loop_decreases] a pass of the loop does not
   lower its decreases value`, at the line of the loop. This beat `[decreases]`, which does not say
   which part of the proof failed, and the name of the check of a loop invariant, which says the
   wrong thing.
4. A loop invariant without `.decreases` keeps its meaning: the proof shows what the loop keeps,
   and not that it ends. The guide says so. This beat a refusal of a loop invariant without
   `.decreases`, which breaks each proof of v0.1.0 that has one.

### Choices with no ruling

- The function is checked as `holds` is: it may write only its own locals. A function that gives
  a tuple writes each field through a local pointer, `(*t1) = t2;` (design §3). The check accepts
  a write through a local pointer when each assignment gives the pointer the address of a local, at
  least one does, and no statement takes the pointer's own address. Such a pointer as an argument
  of a helper of zig.h counts as a pointer to a local too.
- The manifest gives the fields of a `.decreases` as a fourth part of each loop invariant: nothing
  for none, 0 for an unsigned integer, or the count of a tuple's fields. The driver refuses a loop
  invariant without its four parts.
- The struct that exports the pointer holds the name of the export. Zig gives two exports of one
  pointer from two proofs one struct, so the C held one pointer under two names.

### What it costs

`examples/loop_termination.zig`, CBMC 6.11.0 with MiniSat, on 4 x86-64 cores, each with its
expected result: `proof_lower_bound_ends` PROVED in 4.25 s and 194 MiB, and
`proof_count_grid_ends` PROVED in 3.38 s and 172 MiB. The two proofs with `.should_fail` failed at
`[loop_decreases]` in 3.90 s and 3.82 s.

### What the build does

- `examples/loop_termination.zig` holds 4 proofs. A search by halves ends, and the same search with
  `low = middle` fails at `[loop_decreases]`, with one item left that is too small. A loop counts
  the cells of a grid of any count of rows. The pair of the rows left and the cells left falls on
  each pass, and the same pair in the other order fails at the pass that ends a row.
- `src/sapo_refused_test.zig` holds a `.decreases` that is signed, that gives a tuple with a signed
  field or with 9 fields, that takes another count of values or another type than `holds`, that is
  generic, and that is no function, and an unknown option.

## 48. Each import builds for the proofs' target, in Debug (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer. The answers: a copy of each module
with no target and no mode, for the proofs and the replay tests, and no note for `.architecture`.
Built on 2026-12-20.

A project's build gives its modules a target and a mode, as `b.standardTargetOptions` and
`b.standardOptimizeOption` give them. `.imports` asked for modules that name no target (decision 7),
and nothing checked it. A project that passed the module it ships got no error, and its proofs
proved other code than the code that CBMC modeled.

### What Zig does with a module's target and mode

Zig 0.16.0 compiles each module of a compile with its own target and mode, when the module names
them. A spike on 2026-12-20 showed these facts:

- `std.Build.Module` gives a module `-target` and `-mcpu` when its target is not native. A module
  with the native target takes the target of the module that imports it. Each module that names a
  mode gets `-O<mode>`.
- In the C of the proofs, such a module's `@import("builtin")` gives its own target and mode. The C
  and CBMC keep the sizes of the proofs' target: a `usize` of 64 bits.
- A module built for `x86-linux`, `aarch64-linux` or `powerpc64-linux` failed a proof that its
  `builtin.cpu.arch` is the proofs' architecture. A module built in ReleaseFast, ReleaseSafe or
  ReleaseSmall failed a proof that its `builtin.mode` is Debug.
- Such a module kept its safety checks in the C. Built in ReleaseFast, the module of
  `examples/module_target.zig` still failed at `[integer_overflow]`. So the proofs went wrong in
  code that reads `builtin`: a size from `builtin.target.ptrBitWidth()`, or a branch on the mode.
- With its target kept, the same module made Zig 0.16.0 stop with SIGSEGV as it compiled the
  replay test, for the host.

### The rulings

1. `add_proofs` builds each module of the imports, and each module that they import, from a copy
   with no target and no mode. Each copy takes the target and the mode of the module that imports
   it: the C of `.architecture`, in Debug. This beat a refusal of a module that names a target or a
   mode, which stops each project that passes the module it ships. It also beat a note in the
   report, which leaves the proofs on the wrong code.
2. The copy drops the target and the mode alone. It keeps each other setting of the module, such as
   its C sources, its macros and `single_threaded`, and copies the modules that it imports. This
   beat a copy that also drops `code_model`, `red_zone`, `pic` and the other settings of a target.
   A project sets each of them on purpose.
3. `add_replays` builds the same copies, for the host in Debug. So a replay test runs the code that
   the proof ran, with its safety checks. This beat replay tests with the module as its build makes
   it, which crashed Zig for a module of another architecture.
4. The report gives no note, and the build refuses no module, when a module's target differs from
   `.architecture`. The guide says that `.architecture` alone chooses the architecture of the proofs.
   This beat a note on each run of a project that builds for one target and proves for another. It
   also beat a refusal, which stops that project.

### Choices with no ruling

- Sapo's module stays itself. A copy of it held its tables, which are the outputs of the steps of
  shapes and of refusals (decisions 34 and 35). A project module that imports Sapo, for
  `pub const proofs`, then made a dependency loop: the step of refusals read its own output.
- A module that two modules import has one copy, and modules that import each other end.
- The copies hold the imports that each module has when `add_proofs` or `add_replays` runs. An
  import that the build adds later does not reach the proofs. The step of refusals already read the
  module graph at that time (decision 35).

### What it costs

The copies add no run of CBMC and no compile. Each run of `add_proofs` and of `add_replays` makes
its own copies, a struct for each module of the graph.

### What the build does

- `examples/module_target.zig` imports `examples/module_target_machine.zig`, which the build makes
  for 32-bit x86 Linux, in ReleaseFast. Its 4 proofs hold the module to the architecture and the
  mode of the proofs, and to a word of 8 bytes. Its replay test must stop at the overflow of a count
  of 2^61 words, which a word of 4 bytes does not reach.
- The unit tests of `build/imports.zig` hold the copies to no target and no mode. They also hold
  them to one copy of a module that two modules import, to Sapo's own module, and to modules that
  import each other.
- `tools/bundle_check` makes `codec` with the build's target and mode, as the README shows.

## 49. A stub of a private function names it by its path (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer. The answers: a path,
`sapo.stub_private` beside `sapo.stub`, a comparison of the C types, and a refusal that names other
functions. Built on 2026-12-20.

`sapo.stub` names its original as a Zig function (decision 15). A proof file cannot name a private
function of another file, so it could not stub one. A loop in such a function then made each proof
of its callers unwind it.

### The spike

colibri's h11 scanner calls the private `line_content_len` of `message/message_scan.zig` once for
each line. A spike on 2026-12-20 proved the scanner on any input of 16 bytes:

- With `--unwind 17`, CBMC stopped at 12 GB of memory after 155 s.
- A bound for each loop, `--unwindset line_content_len.3:2`, stopped at 12 GB after 63.5 s. The
  loop of the scanner and the tail loop of each call give a formula that grows as the square of
  the length.
- On 8 bytes, a stub of `line_content_len` that was edited into the C by hand ran in 20.9 s at
  302 MiB. With no stub, the run took 28.2 s and 1,096 MiB.
- With `sapo.stub_private`, the proof on 16 bytes proved in 20.4 s at 347 MiB.

So the spike chose stubs of private functions over a bound for each loop.

### The rulings

1. A stub names a private function by its path, as a string. The path gives its file inside its
   module, with a `.` for each `/` and no `.zig`, then its containers and its name. The C backend
   makes the function's C name from that path. This beat a pointer that the function's file
   exports, which each project would have to add. It also beat a C name, which changes with each
   build.
2. `sapo.stub_private(path, replacement)` makes the stub, and a proof lists it in `.stubs` beside
   the stubs of `sapo.stub`. This beat an option of `sapo.stub`, whose original then would be
   `anytype` or a string. A private function has no contract to stub: no proof outside its file
   can call the function to check one.
3. The driver compares the C types of the original and of the replacement: the result and each
   parameter. A difference stops the run with exit status 2, and the message gives both. Zig cannot
   compare the types, since it cannot name the original. This beat no check, where CBMC would read
   a call with arguments of other types.
4. A path that names no C function, or more than one, stops the run with exit status 2. For no
   function, the message gives each C function whose name is the last part of the path, with its
   path and line. This beat a warning and a proof with no stub, which proves other code than the
   code the proof names.

### Choices with no ruling

- The library refuses at compile time a path that is not two or more Zig identifiers joined by
  `.`, or that passes 256 bytes. It refuses two stubs of one path in one proof, as it refuses two
  stubs of one function.
- The manifest gives `stub_paths=`, the index and the path of each stub of a private function. The
  proof root exports no pointer to its original. So `sapo.Stub.original` is now optional, and
  `sapo.Stub.path` holds the path.
- The C name writes each `.` as `_`, so two paths can give one C name. When the locator finds the
  Zig function of a C function, the function's path must be the path of the stub.
- The driver reads a definition only for a name of the C backend, `<name>__<index>`. It compares
  the C types without `static` and `zig_cold`, which do not change a type (design §3).
- A stub of a private function and a stub of the same function by its name stop the run. Only the
  C shows that the two name one function.
- A refusal names at most 8 functions, and the count of the others.

### What it costs

The driver reads the definitions of the C once, at the first stub of a private function. A proof
file with no such stub reads nothing more.

### What the build does

- `examples/private_stub.zig` stubs the private `line_len` of `examples/private_stub_lines.zig`.
  One proof proves `rest` on texts of 64 bytes, and one finds the slip of `rest_slip` at the line
  of the module.
- Four proof files of `src/sapo_refused_test.zig` hold the refusals of the library: a path with
  no `.`, a part that is not an identifier, a path of 257 bytes, and one path twice.
- The unit tests of `src/driver/stubs_private.zig` hold each refusal of the driver, and the
  comparison without the words that change no type.

## 50. The driver reads each module of the import graph (2026-12-20)

**Ruled** on 2026-12-20. The owner asked for this fix after decision 49. Built on 2026-12-20.

The driver gets the root file of some modules. It finds the Zig function of each C function in the
`.zig` files under the directories of those roots (design §4). `add_proofs` gave it the root of
the proof file, of Sapo's module and of each module of `.imports`. It did not give the root of a
module that an import imports. Such a root can sit in a directory of its own. A failure in its
code then printed at a line of the C, and the trail named none of its functions.

### What a project saw

colibri's module `colibri` has its root in `src/colibri/`, and it imports `h11`, whose root is in
`src/h11/`. On 2026-12-20, a proof over `colibri` failed in h11's scanner:

- Before the fix, the report gave the failure at `proofs.sapo.c:8039`, and the trail named only
  the proof. The header counted 26 checks, since it counts only the checks at a Zig line.
- After the fix, the report gave line 110, column 40, of h11's `message/message_scan.zig`, and the
  trail gave `in scan` at line 110. The header counted 594 checks.

### What the build does now

- `add_proofs` gives the driver the root of each module of the graph of `.imports`. The graph
  holds each import, each module that it imports, and so on. Each module comes once.
- The walk does not enter Sapo's module. Its imports are the tables of shapes and of refusals,
  which steps of the build write (decisions 34 and 35). The driver already gets Sapo's root.
- A module with no root file holds no Zig, so it gives no root.
- The walk reads the copies of decision 48. So it sees the imports that each module has when
  `add_proofs` runs.

This beat an option in which a project names each module root by hand. That option repeats the
graph that the build already holds, and a module that the project forgets prints at C lines again.

### A limit

A C name holds no module. Two modules can each hold a file at the same path from their roots,
with the same declarations, such as `constants.zig`. The locator then takes the first file, in the
order of the roots, whose declarations hold the name. A report can then give the line of the wrong
module. The locator already had this limit for two modules of `.imports`.

### What it costs

The driver indexes more files: each `.zig` file under the directory of each root of the graph.
Two roots in one directory index it once. The locator reads a file's syntax only when a C name
leads to it.

### What the build does

- `examples/module_graph.zig` imports `checksum`, which imports `digits`. The root of `digits` is
  `examples/module_graph/digits.zig`, in a directory of its own. Its failure must print at the line
  of `digits`, with each call in the trail.
- A unit test of `build/imports.zig` holds the walk to each module once, to no module with no root,
  and to no module of Sapo.

## 51. A proof reads a private declaration of a module by its path (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer: a copy of the module with an
accessor in each file, and a path in the form of `sapo.stub_private`'s. Built on 2026-12-20.

Zig lets only a file read its private declarations. A proof file could prove the public functions
of a module, and decision 18 let a file prove its own private functions in `pub const proofs`. A
proof of colibri's QPACK insert count could not call it. The functions of
`src/qpack/insert_count.zig` are public in their file, and the root of `qpack` names no file but
`constants`. A function that no public name reaches was out of reach of each proof file.

### The rulings

1. The build gives the proof a copy of the module. Each `.zig` file of the copy ends with an
   accessor of its own declarations, and the root file also ends with an index of the files. Code
   at the end of a file reads the file's private declarations, as `@field(@This(), name)` shows.
   This beat two other options:
   - A second module whose root is the file of the declaration. That module gives the file's public
     declarations alone. Zig also refuses one file in two modules of a compile.
   - `pub const proofs` in each file of the module. A project then keeps its proofs among its
     library's code, and its own build compiles them.
2. `sapo.private(module, path)` gives the declaration that `path` names. The path gives the file
   inside the module, with a `.` for each `/` and no `.zig`, then the containers and the name, as
   for `sapo.stub_private` (decision 49). A method is a declaration of its type. This beat a call
   that takes the file's type and a name: the root of a module does not export each file's type.

### What a project saw

On 2026-12-20, a proof file outside colibri named `qpack` in `.private_imports`, and read the
private `insert_count.full_range_of` with `sapo.private`. The folder of `qpack` holds 19 `.zig`
files.

- The first build stopped at a compile error. A parameter of the accessor, `start`, shadowed a
  function `start` of `decoder_stream.zig`, and Zig refuses that.
- Each parameter, local and capture of the added text now starts with `sapo_private`. The proof
  of `full_range_of` then proved in 0.25 s.

### What the build does now

- `ProofOptions.private_imports` names imports of `.imports`. For each one, the build copies the
  folder of the module's root file, and the driver's step `sapo open` writes a copy of that copy.
  The first copy's path changes with its contents, so `sapo open` runs again when a file changes.
- The copy of decision 48 takes the root file of the opened folder. So each module that imports
  the module reads the opened copy too. `add_replays` opens each module in the same way.
- The accessor walks the path through the containers of its file. Its refusals name the whole
  path: a file that no name of the index starts, a name that the file does not declare, a part
  that is not a type, and a type with no declarations.
- The index takes the longest file name that starts the path. A file thus hides a container of
  the same name in a file of a shorter name.

### Choices with no ruling

- The driver and the shapes step get the module's own root, not the root of the copy. So a report
  names the module's own files. The copy keeps each line of a file at its number, and adds its text
  after the last line.
- The walk of decision 31 passes over each name that starts with `sapo_private`. So an opened
  module takes the same automatic proofs as the module.
- Each name that the added text declares starts with `sapo_private`: each declaration, and each
  parameter, local and capture. Zig refuses a parameter or a local that shadows a declaration of
  the file. A declaration inside a container of the added text may share a name with one of the
  file, and the index's names of files do.
- `sapo open` refuses a file that holds the text `sapo_private`, and two files whose paths give
  one name. The build refuses a module whose root file is at the top of its build's folder: the
  copy would hold the whole project. It also refuses a name that `.imports` does not hold.
- The stack trace of a replay test names the file of the copy, at the line of the module's file.

### A limit

The index imports each `.zig` file of the folder, and Zig parses each file that a file imports. A
file of the folder that does not parse thus stops the proof's compile, even if no proof reads it.
Zig resolves the imports of a file only when code reads them. On 2026-12-20, a file that imported
a module that the module did not have compiled, since no code read that file.

### What it costs

Each module of `.private_imports` takes two copies of its folder in the project's Zig cache, and
one run of the driver. Zig parses each `.zig` file of the folder.

### What the build does

- `examples/private_import.zig` reads private declarations of `examples/private_import/`: a
  function of the root file, a function, a constant, a type and a method of `text/word.zig`. One
  proof finds the slip of `short_len_slip`, and the report gives the line of `text/word.zig`. Its
  replay test stops with the panic of the slip. Its automatic set proves `count_words` alone.
- A unit test of `src/sapo_automatic_walk.zig` holds the walk of an opened module to the module's
  own functions.
- Two proof files of `src/sapo_refused_test_private.zig` hold the refusals of the library: a path
  with a `/`, and a module that the build did not open. Four more read the opened module of the
  example, and hold the four refusals of the accessor and the index.
- The unit tests of `src/driver/open.zig` and `src/driver/open_text.zig` hold the copy, the index,
  and each refusal of `sapo open`. One test gives Zig's AstGen a file that declares each
  identifier of the added text, then holds the text, and requires no error.

## 52. A stub gives an extern C function a body in its proof (2026-12-20)

**Ruled** on 2026-12-20. The owner took each proposed answer: `sapo.stub` as it is, a call with no
stub that still fails, and no contract of an extern function. Built on 2026-12-20.

A proof builds no C library. colibri's TLS and QUIC code calls chapulin's C through `stdx.crypto`,
and an `extern` function has a declaration in the proof's C and no body. CBMC gives each call of
it any result, models no write through its pointers, and fails the call as `[no-body]`. So a proof
that reached a C call could not prove, and `sapo.stub` refused a function of C's calling
convention.

### The spike

On 2026-12-20 a proof called `extern fn c_fill(value: *u32) c_int` and then asserted that the
value did not change.

- With no stub, the proof failed at `[no-body]`, at the call.
- A definition of `c_fill` that called the replacement was added to the C under the macro of
  decision 15. The proof then failed at its own assert, with the input of the stub at the stub's
  line, and no line of `c_fill` in the trail.

### The rulings

1. `sapo.stub(original, replacement)` takes an extern function, with a replacement of the same
   type, C's calling convention included. This beat a call of its own, such as `sapo.stub_extern`:
   a proof names an extern function in Zig as it names any other, and the driver reads its C name
   from the pointer that the proof root exports.
2. A call of a function with no body still fails the proof at `[no-body]`. The report adds how to
   stub the function. This beat a call that gives any result and passes: a C function can write
   through its pointers, and a proof that passes over that write proves less than it says.
3. An extern function has no contract. A stub states what the C function does, and no proof can
   check a contract against the C. A contract still takes Zig's calling convention alone.

### What the build does now

- `sapo.stub` takes a function of Zig's calling convention or C's, and refuses an inline one. The
  check reads the calling convention only when it is not Zig's, since a file of 500 stubs holds
  Zig's quota of comptime branches.
- `src/driver/stubs_extern.zig` adds a definition at the end of the C for each original of a stub
  that the C declares and does not define. The definition takes the C's declaration line, whose
  parameters the C backend names `a0`, `a1` and so on, and calls the macro of decision 15. It
  stays under `#ifdef SAPO_STUB_<C name>`, so the other proofs keep the declaration alone.
- The report writes `; give the proof a stub of it with sapo.stub` after CBMC's message of a
  `[no-body]` check. A failed proof with such a check prints no replay. A native test needs the C
  library, and the failure came from a result that the C function may not give.

### What the build does

- `examples/extern_stub.zig` stubs `device_read`, a C function that gives a count of bytes or -1.
  One proof proves a reader under the stub. One finds the slip of a reader that takes -1 as a
  count, and the report gives the stub's input at the stub's line. One proof has no stub, and
  fails at `[no-body]` with the hint.
- A unit test of `src/driver/stubs_extern.zig` holds the definition of an extern original and no
  definition of a defined one. A unit test of `src/driver/report.zig` holds the hint, and no
  replay for a proof with a `[no-body]` failure.
- The refused proof files `stub_inline` and `contract_extern` hold the two messages of the calling
  convention: an inline function in a stub, and a function of C's in a contract.

## 53. Sapo's fills run in full (2026-12-21)

**Ruled** on 2026-12-21. The owner took each proposed answer: Sapo's fills run every pass, and no
bound for one loop yet. The owner first ruled that the rewrite write out each loop over the lanes
of a vector operation, then ruled against it once its cost showed. Built on 2026-12-21.

colibri's h11 scanner finds the end of a line 16 bytes at a time with a `@Vector`, and Zig's
standard library compares vectors in `std.mem.eql` and `std.mem.indexOfScalar`. `.unwind` bounds
each loop of a proof, and it must cover the longest one. That is the fill of the input: 128
passes for 128 bytes. CBMC then unrolls each other loop as far, also where few passes are possible.

### What the cost was

On 2026-12-21 a proof scanned 128 bytes for a CR or an LF, with a copy of the scanner's loop and
with a scan of one byte a step.

- The C backend writes each vector operation as a C `for` loop over its 16 lanes. The scan's loop
  holds five such loops, and `std.simd.firstTrue` three.
- With `.unwind = 129`, the vector scan took 44.9 s and 1,455 MiB, and the scalar scan 2.6 s. At 32
  and 64 bytes the vector scan took 3.3 s and 11.2 s. Its loop of chunks runs 9 passes at most, and
  CBMC unrolled it 129 times.
- CBMC was run by hand on the same C. A bound of 129 for the fill alone and 17 for every other
  loop took 1.9 s, with the same result. A bound of 10 for the loop of chunks too took 1.2 s.

### The rulings

1. Sapo's fills run every pass, whatever `.unwind` says: `any_slice`, `any_sentinel_slice`,
   `any_new_slice`, `any_new_sentinel_slice`, and `any` of an array or a vector. This beat one
   bound for every loop, which makes each loop pay for the length of the input.
2. A loop over the lanes of a vector operation stays a loop that `.unwind` bounds. So a proof that
   reaches a vector operation sets `.unwind` to its count of lanes plus one. The owner first ruled
   that the rewrite write each lane as statements of its own, and this ruling replaced it (below).
3. A proof does not bound one loop of a function yet. The first ruling took the measured proof from
   44.9 s to 2.25 s, and a bound for one loop would take it to 1.2 s. Such a bound is a call and an
   option that a proof must keep in step with its code.

### What the lanes written out cost

The first form of ruling 2 wrote each lane of a vector loop as statements. The scan then proved
at `.unwind = 16` in 2.06 s. With the loops kept, it proves at `.unwind = 17` in 2.25 s.

- The two proofs of `examples/varint.zig` went from 4.5 s to the limit of 600 s, NOT DECIDED.
- They compare at most 11 bytes with `std.mem.eql`. Its loop of 16-byte chunks runs no pass on
  them, and CBMC unwinds it 12 times all the same. With the loops kept, `.unwind = 13` cuts each
  16-lane loop on that path, and the formula held 297,058 variables. With the lanes written out,
  each pass was whole, and the formula held 2,512,794.

### What the build does now

- `fill` of `sapo_composite.zig` gives each element of a storage any value. It is a function and
  not inline, so its loops have C names of their own. `src/driver/fills.zig` gives each loop of
  each C function of `fill` the bound 4,097 in `--unwindset`. A proof with no `.unwind` gets no
  such bound, since CBMC then unrolls each loop until it ends.
- A fill of more than 4,096 elements fails at `[unwind]`. So does a fill whose storage has a
  length that the proof sets at run time, after 4,096 passes.
- Decision 67 gives a fill of integers of 8, 16, 32 or 64 bits no loop, so this bound is for the other
  types alone.

### What the build does

- `examples/vector.zig` proves a scan of 128 bytes in chunks of 16 with `.unwind = 17`, in 2.6 s.
  A slip that compares a whole chunk while any byte remains fails at `[index_out_of_bounds]`. With
  `.unwind = 16`, the scan fails at `[unwind]` at the line of its vector operation.
- A unit test of `src/driver/fills.zig` holds the names of the loops of a fill, and no loop of
  another function.

## 54. Proofs named by the stem of their file (2026-12-21)

**Ruled** on 2026-12-21. The owner took the proposed answer. Built on 2026-12-21, as "What the
build does" at the end of this entry says.

Decision 37 lets `zig build verify -- <part>` run the proofs whose names hold the part. It left
one case out: a part cannot name a file. colibri keeps its proofs in `spec/sapo/wire_proofs.zig`
and `spec/sapo/h11_proofs.zig`, and no name of a proof holds `wire` or `h11`. So
`zig build verify -- wire_proofs` stopped at `sapo names`.

On 2026-12-21 a spike read how Zig 0.16.0 names a test. Its test filter matches a part of a
test's whole name, which starts with the stem of the root file: `wire_proofs.test.replay
proof_a`. `--test-filter wire_proofs` ran each test of the file, from `zig test` and from a
build's `addTest` alike.

The ruling asked how a part names a file. Proposed: a part matches a part of `<stem>.<name>`,
as Zig's test filter matches `<stem>.test.<name>`. The alternatives:

- A part also matches the file's path from the build root, as `-- spec/sapo/wire_proofs.zig`.
  A short part such as `-- spec` then matches each file of the build.
- A prefix, as `-- file:wire_proofs`, names files alone. No part matches both a file and a
  name, but Kani and Zig have no such syntax.

What it leaves out:

- Two files of one stem in two folders both match a part of that stem, as Zig's filter does.
- A part does not match the extension: `-- wire_proofs.zig` matches no proof.

What the build does:

- `src/driver/names.zig` matches a part to the name, or to `<stem>.<name>`, with no allocation.
  The driver takes the stem from its first `--module=`, which the build gives as the proof file.
- `sapo names` takes `--file=<proofs.zig>` after the `--c=` of each run, and matches each part to
  the stem of that file.
- `add_replays` gives Zig's test filter each part. A part with a `.` takes `test.replay ` after
  its last `.`, since a proof's name holds no `.`. So `wire_proofs.proof_enc` becomes
  `wire_proofs.test.replay proof_enc`, which Zig matches to the replay test of the same proofs.
  A replay test inside the struct `proofs` takes the name `<stem>.proofs.test.replay <name>`, so
  a part with a `.` does not match it.
- `zig build examples` runs `examples/basic.zig` with the part `basic.proof_midpoint`, which must
  prove 3 of 3 proofs, and `examples/architecture.zig` with it, which must run no CBMC. Each
  replay check of `zig build examples` takes its test through the same rewrite, with the part
  `<stem>.<proof>`, and must stop with its panic.

## 55. Each path apart (2026-12-21)

**Ruled** on 2026-12-21. The owner took the proposed answer to the first question. On the second,
the owner first took the model, then left it out once an A/B showed that it saved almost no time.
Built on 2026-12-21, as "What the build does" at the end of this entry says.

On 2026-12-21 a spike ran Sapo on connect-zig's protobuf and connect modules. Proofs of the wire
format took about 1 s each. A proof of a line that `std.Io.Writer` formats stopped at the memory
limit of 4096 MiB in 13 to 17 s. This happened with `bufPrint`, `Writer.printInt` and connect-zig's
gRPC timeout, even for the digits of a `u8`.

The spike found the cause, with CBMC 6.11.0 on x86-64:

- `printInt` writes the digits into a `[65]u8` at places that depend on the number. Then
  `alignBufferOptions` calls `writeAll` on the slice of digits.
- `writeAll` loops over `write` and `drain`. Its second pass slices at the count that the first
  `write` gave, so CBMC models two copies of a length that depends on an input.
- The digit loop alone took 0.9 s, and `writeAll` alone about 2 s. The digits and then
  `writeAll` ran out of memory as one formula. CBMC's other array encodings and Z3 did not help.
- With `--paths lifo`, CBMC checks each path apart. On one path the count of digits is a
  constant. The digits and then `writeAll` took 1 s, and `bufPrint` of a `u8` 100 s.
- Path mode costs a proof with many paths much more: the varint round trip of connect-zig went
  from 1 s to more than 120 s, and the envelope round trip from 2 s to 18 s.

The first question asked how a proof asks for path mode. Proposed: an option, `.paths = true`, of
a proof and of an automatic set, off by default. A run that stops at the memory limit names it in
its error. The alternatives:

- Path mode for each proof. Each proof with many paths would take a hundred times longer.
- A second run in path mode after a run stops at the memory limit. Each proof that does not fit
  either way would take its time twice, and the time of a proof would depend on its memory limit.

The second question asked about a stub of `writeAll` that copies once for a fixed writer. The
spike had timed `printInt` of a `u8` with it in 6 s, against `bufPrint` without it in 100 s. The
owner took `sapo.models.write_all`, a stub that Sapo would export, with a unit test that holds it
to std. Then an A/B timed the same proof with the stub and without it, each with `.paths`:

| Proof | With the stub | Without it |
| --- | --- | --- |
| `printInt` of any `u8` | 6.7 s | 7.2 s |
| The header line of `examples/formatting.zig`, of any `u16` | 23.4 s | 26.1 s |
| `bufPrint` of any `u64` | 352.8 s | 352.9 s |

On one path the second pass already slices at a constant, so the stub has little left to save.
Without `.paths`, `printInt` of a `u8` with the stub still stopped at a limit of 2000 MiB, after
102 s. The spike's two times came from two different calls. So the owner left the stub out: it
would add a public name, a stub in place of code that the program runs, and a check at each Zig
update, for at most a tenth of the time.

What it leaves out:

- Line coverage runs CBMC on every path at once. With `--paths lifo`, `--cover location` gave 8
  of 336 locations of a proof in under 1 s.
- A model of a function of std. A new model takes a decision of its own, with an A/B.

What the build does:

- `sapo.Options` and `sapo.AutomaticOptions` take `.paths`. The manifest carries it as `paths=`,
  and the driver passes `--paths lifo` to CBMC for such a proof. The argument goes into the key of
  the cache, so a result of one mode does not stand for the other.
- A run past its memory limit adds `, or set .paths = true to check each path apart` to its error,
  unless the proof already sets `.paths`.
- `examples/formatting.zig` proves a header line that `Writer.print` writes, with `.paths`, and
  finds a buffer one digit short. `zig build examples` runs it.

## 56. Contracts of recursive functions (2026-12-21)

**Ruled** on 2026-12-21. The owner took the proposed answer to both questions. Built on
2026-12-21, as "What the build does" at the end of this entry says.

The spike of decision 55 tried the `skip` of connect-zig's protobuf decoder, which calls itself
through `skip_group` for each nested group. A proof of the whole recursion of any 3 bytes took 97
to 119 s, and the solver took about 26 s of it. With 5 bytes it gave no result after 9 minutes.
DFCC refused a contract of `skip`: it reads the recursive call as `no_recursive_call`, and Sapo
reported it as `[contract]`.

A hand copy of `skip` and `skip_group`, with each inner call replaced by a stub of the contract,
took 1.9 s for any 3 bytes, 7.1 s for 8 and 277 s for 32. It covers each tag, depth and position.
DFCC's own `--enforce-contract-rec` replaces a recursive call with the C contract, which holds an
assigns clause alone and none of the Zig clauses, so the result of the inner call is any value.

The first question asked when an inner call takes the stub. Proposed: always, in the proof of a
contract, with no option. The call from `check` runs the body, and each other call of the
function, direct or through another function, takes the contract's stub. The `[contract]`
refusal of a recursive call goes. The alternatives:

- An option, `.recursion`, that turns it on. A proof of a function that does not call itself
  sees no difference, so the option would add a name for no choice.
- `--enforce-contract-rec`. The stub would not assume `ensures`, so most proofs would fail.

The second question asked how a proof shows that the recursion ends. Proposed: an optional clause,
`decreases`, as for a loop (decision 47). It gives an unsigned integer or a tuple of them, and the
stub asserts at each inner call that the value is lower than at the call of `check`. A contract
with no `decreases` proves the function for each run that ends. The alternatives:

- A `decreases` that each contract of a recursive function must give. Sapo cannot see from the
  Zig that a function calls itself, so it could not require one.
- A bound on the depth through `--unwindset`. On `skip_group` it gave no gain, and it shows
  nothing about the end of the recursion.

What it leaves out:

- A replay runs the whole recursion natively, with no stub, so a failure at an inner call may not
  repeat there.
- A call through a pointer does not pass through the macro of the dispatcher, and DFCC refuses it
  as `[contract]`, with a message that names that cause.
- Contract proofs keep 12 object bits (decision 10). The contract proof of connect-zig's `skip`
  ran out of 4,000 MiB in 40 s with 12 bits, and took 42 s and 3,400 MiB for 8 bytes with 10.
  Decision 57 starts them at 10 bits.

What the build does:

- The rewrite gives each function under a proof's contract a dispatcher under `#ifdef
  SAPO_CONTRACT_<C name>`, and a macro that sends each call of the function to it (design §9).
  The dispatcher runs the body on the first call, and calls the macro's value while the body
  runs. The driver passes `-D SAPO_CONTRACT_<C name>=<stand-in>` for the proof of the contract,
  and DFCC sees no recursive call.
- `sapo.Contract` takes `decreases`, and `ContractCheck` gives `inner`, the stand-in of inner
  calls, which asserts `decreases` and then does what `stub` does. The report names the check
  `decreases`, and puts it, as `requires`, at the line of the inner call.
- The trail leaves out `inner` and `abstraction`, which are Sapo's code, and the call of the body
  from DFCC's wrapper, `<C name>_wrapped_for_contract_checking`. Before, a trail through the body
  of a function under a contract gave the line of the function and not the line of the call.
- `examples/recursion.zig` proves the contract of a skip over nested groups for any 8 bytes in
  11 s. It finds a skip with no check of the depth, a `decreases` that rises, and a call through a
  pointer. `zig build examples` runs it.

## 57. Object bits by retry (2026-12-21)

**Ruled** on 2026-12-21. The owner chose the retry, and took the proposed answer to each of its
three questions. Built on 2026-12-21, as "What the build does" at the end of this entry says.

Decision 10 gives a proof with loop invariants or a contract 12 object bits. At 12 bits, the
contract proof of connect-zig's protobuf `skip` ran out of 4,000 MiB in 40 s. At 10 bits, it
proved 8 bytes in 42 s and 3,400 MiB. At 8 bits, CBMC stopped after 6 to 11 s with "too many
addressed objects", so the proof holds more than 256 objects.

No proof of `examples/` with loop invariants or a contract ran out of objects at 8 bits. Each bit
costs time and memory. One run of each file, one file after another, on 4 x86-64 cores:

| proof | 8 bits | 10 bits | 12 bits | 16 bits |
|---|---|---|---|---|
| `proof_skip_contract` | 4.0 s, 275 MiB | 6.1 s, 447 MiB | 16.1 s, 1139 MiB | over 4000 MiB at 49 s |
| `proof_count_cells` | 2.8 s, 101 MiB | 3.3 s, 125 MiB | 6.0 s, 256 MiB | 61.8 s, 2891 MiB |
| `proof_lower_bound_ends` | 2.7 s, 73 MiB | 2.5 s, 97 MiB | 4.7 s, 221 MiB | 40.4 s, 2181 MiB |
| `automatic_copy` | 1.8 s, 100 MiB | 1.9 s, 108 MiB | 2.0 s, 143 MiB | 6.9 s, 841 MiB |

The question asked how Sapo picks the bits. Ruled: a proof with loop invariants or a contract
whose bits nothing sets starts at 10 bits, 1024 objects. When CBMC stops with "too many addressed
objects", the driver runs the proof again at 12 bits, then at 16. The alternatives:

- A default of 10 bits, with a hint when CBMC runs out of objects. A proof that needs more objects
  then stops until its author sets the bits.
- Bits from a count of the objects of the goto program. CBMC numbers each object as it runs the
  program, so no count before the run is exact.
- A start at 8 bits. The `skip` of connect-zig holds more than 256 objects, so its first run
  fails, and a failed run costs time.

Three more questions, each ruled as proposed:

- The time limit. Each run takes the time that the runs before it left, since decision 11 sets one
  limit for a proof. A limit for each run was refused: a proof could take three times its limit.
- The report. A proof's line ends with `, at 12 object bits` when the run that the line gives is
  not the first. The mark names the bits to set, so that a later build runs the proof once. A note line of its own, and no
  mark, were refused.
- The cache. It keeps a run that ran out of objects, since the same C and arguments give the same
  run. A later build reads it, and goes on to the next bits. A cache of results alone, as decision
  36 rules, was refused: each build would run the attempt at 10 bits again.

What it leaves out:

- A proof with no contract and no loop invariants keeps 16 bits and runs once. Its run holds no
  arrays of 2^bits elements.
- A proof whose bits its options, `add_proofs` or `--object-bits` set runs once, at those bits.
- A run that a limit of time or memory stops runs no more. More bits cost more memory, so a run
  that passes its memory limit at 10 bits gains nothing at 12.

What the build does:

- `cbmc_limits.zig` holds the steps, 10, 12 and 16, and the start of CBMC 6.11.0's error.
  `main_prove.zig` runs a proof again at the next step while CBMC's errors hold that text, with
  the time that the runs before it left. The run of coverage takes the bits of the last run.
- `cbmc.Outcome.object_bits` names the bits of a run after the first. The report ends the proof's
  line with `, at <bits> object bits`, which changes the report.
- The cache keeps a run that ran out of objects (`cbmc.is_kept`).
- `examples/object_bits.zig` proves the contract of a read from a table of 1100 pointers, each to
  a constant of its own. The run at 10 bits stops at "too many addressed objects" after 5 s, and
  the run at 12 bits proves the contract in 7 s. `zig build examples` runs it, and checks the mark.

## 58. Reads of undefined memory (2026-12-21)

**Ruled** on 2026-12-21. The owner took the proposed answer to each of the four questions below.
Built on the same day. The owner then amended the first ruling: a run follows one undefined byte, and
no byte has a mark in shadow memory. "The first design" below gives the reasons.

In Debug, Zig writes the byte 0xaa into memory that a program sets to `undefined`. A read of that
memory gives a value, and no safety check of Zig fails. So a proof passes on a value that the code
never wrote, as in a parser that leaves a field undefined on one path.

The questions, each ruled as proposed:

- How Sapo finds a read. Ruled, as amended: each run of CBMC follows one undefined byte, which CBMC
  chooses. The `memset` of 0xaa that Zig writes for `undefined` can start one. A store over the byte
  drops it. A copy can move it: an assignment of a struct, `memcpy` and `memmove`. A read of a
  scalar that holds the byte fails as `[undefined] a read of undefined memory`, at its Zig line. A
  check of the value 0xaa at each read was refused: a program can write 0xaa itself.
- Who turns it on. Ruled: it is off by default. `.undefined_reads = true` turns it on for one
  proof, and the `.undefined_reads` of `add_proofs`, or `--undefined-reads`, for each proof whose
  options set none. So no verdict of an existing configuration changes.
- A literal of all 0xaa bytes. The C backend writes a byte array of 0xaa bytes and an undefined
  one as the same text. Ruled: the literal counts as undefined, and the guide names this limit.
- Calls. Ruled: the byte crosses a return of a struct or a union, and an argument of one, through a
  global holder of each type and position.

One byte is enough. A failed read needs one undefined byte, with one origin and one chain of copies,
and some choice of CBMC follows that chain. So no read is missed. The byte that a run follows is
undefined on each path, so no read fails falsely.

What the build does:

- `undefined.zig` reads the types, the holders and the tracked locals of the C, and writes the
  macros and the bodies of the prelude. `undefined_statement.zig` writes the C of each statement,
  `undefined_conditional.zig` finds the condition of a read in an arm, `undefined_place.zig` reads
  the places of a statement, `undefined_literal.zig` judges each constant and writes the mask of a
  literal, and `undefined_types.zig` reads the structs.
- Each piece of C goes inside `SAPO_UNDEFINED(...)` on the line of its statement, so each `#line`
  holds. The macro writes nothing unless the run of a proof that checks reads defines
  `SAPO_UNDEFINED_READS`.
- Two globals hold the byte: a pointer into its object, and its offset. The prelude has no loop, so a
  copy of any length needs no bound. It has no branch, so `.paths` checks no more paths.
- A check asserts that the scalar does not hold the byte, then drops the byte, so one read fails
  once. An assumption in place of the drop made MiniSat slow.
- A check of a read in an arm of a conditional expression runs under the condition of the arm. The
  comparison of two optionals reads each payload only when both have one.
- `.undefined_reads = true` with loop invariants or a contract is a compile error. The
  `.undefined_reads` of `add_proofs` leaves such a proof out.
- A read of a pointer takes no check. `std.mem.Allocator` and other code of `std` set a pointer to
  `undefined` on purpose.
- A read of an undefined packed struct does not fail: the C backend writes it with `memset` of 0x00.
- A read whose value the code drops does not fail: the C backend writes no read.
- An undefined integer that no memory holds, as the result of `return undefined;`, does not fail.
- The C backend reads an element of a constant array from a literal, `(struct arr_3_u16_7){...}
  .array[t0]`. `undefined_statement.zig` checks the element against the mask of the literal. A
  constant that a pointer reads takes its undefined parts at the start of the run, as a variable does.
- The C backend writes a `@memset` of items wider than a byte as a loop on one line. Until later on
  2026-12-22 the rewrite passed over it. A read of such an item then failed, although the `@memset`
  gave it a value. `undefined_fill.zig` now puts the marks of the store into the loop, with the
  braces that they need inside `SAPO_UNDEFINED(...)` too.
- `examples/undefined.zig` holds seventeen proofs.

The first design gave each byte a mark in CBMC's shadow memory, the field `sapo_undefined`. It ended
for these reasons, each met with CBMC 6.11.0:

- CBMC stopped at an invariant of its own when a write of marks met memory from an allocator, as in
  `automatic_sealed` of `examples/automatic.zig`. A test of `__CPROVER_DYNAMIC_OBJECT` before the
  write did not prevent it.
- A copy of a length that the proof sets needed a loop over its bytes. The two copy proofs of
  `examples/undefined.zig` took 570 s and 2,982 MiB each.
- Two proofs of `examples/formatting.zig` passed 600 s.

Measured on 4 x86-64 cores, with CBMC 6.11.0:

- Each proof of `examples/undefined.zig` takes 3 s or less, for each architecture.
- The two proofs of `examples/formatting.zig` took 74 s and 44 s with the option, on a build of the
  prelude just before the last one.
- `zig build examples` with the option on for each proof kept each verdict, for both architectures.
  The run took 13 min 22 s, beside other runs on the same cores.

## 59. Quantifiers (2026-12-21)

**Ruled** on 2026-12-21. The owner took the proposed answer to each of the three questions below.
Built on the same day.

A proof often states a fact about each item of a slice, or about some item. A proof wrote a loop for
such a fact, or picked one free index. `sapo.forall` and `sapo.exists` give the fact a name, and
need no `.unwind`.

What CBMC 6.11.0 does, tried by hand on C:

- `__CPROVER_forall` and `__CPROVER_exists` need a range with constant ends, as `0 <= i && i < 64`,
  under a SAT solver. With an end that the proof sets, CBMC prints `warning: ignoring forall` and
  drops the fact. A true assertion then fails.
- A quantifier holds one expression. CBMC stops at a function call in it, and at a statement in it.
  The C backend writes a Zig predicate as a function of many statements. In Debug, each index in it
  is a branch and a call of the panic handler.

Measured on 4 x86-64 cores, before the build. The loop invariant of a function that fills a slice
says that each item before `index` has the value. The proof then asserts the fact at one free index.
"By hand" is C that a person wrote, with no Zig checks:

| the fact in the invariant | 16 items | 256 items | 1024 items | 4096 items |
|---|---|---|---|---|
| a loop in `holds` | 1.7 s | 22.9 s | not run | not run |
| one free index | 1.6 s | 2.3 s | not run | 62.3 s, 2131 MiB |
| `__CPROVER_forall`, by hand | not run | 0.8 s | 10.2 s | over 90 s |
| no invariant, the loop unwound | 0.5 s | 49.8 s | not run | not run |

The free index needs nothing new. The proof sets a global to `sapo.any(usize)`, `holds` states the
fact at that index alone, and the proof asserts the fact at that index. CBMC checks each index, so
the proof holds for each item. It cannot prove a loop whose pass needs the fact at another index.

The questions, each ruled as proposed:

- How Sapo checks the fact: Sapo's library calls the predicate at each index. It is exact in an
  assertion, in an assumption, in `holds` and in a contract, and a replay runs it as it is. It takes
  any predicate. The alternatives:
  - CBMC's quantifier. The driver would write the C of the predicate as one expression, and refuse a
    predicate that holds a branch or a call. That refuses each predicate that indexes a slice in
    Debug. It is faster at 256 items, and it too passes 90 s at 4096.
  - One free index in place of the loop. In an assumption it would keep the fact at one index only,
    so a true proof could fail, and the name `forall` would say more than it does.
- The form: `sapo.forall(len_max, len, context, predicate)`, and the same for `exists`. Each gives a
  `bool`. `predicate` is a function of `context` and an index, since Zig has no closures. `len_max`
  is known at compile time, so the proof needs no `.unwind` for it. A `len` above `len_max` fails
  the proof. The alternative takes a slice and a predicate of one item. It is shorter, and it cannot
  state a fact about two slices or about the order of items.
- The free index: a section of the guide and an example, with no new function, because it is three
  lines of a proof. The guide names it as the first choice above about 100 items. The alternative
  is a function `sapo.assert_each`, which picks the index and names it in the report.

What the build does:

- The compiler writes out each call of the predicate, up to `len_max`, with an `inline for`. The
  proposal had a loop that the driver gives a count, as it does for Sapo's fills. That loop also ran
  in `holds`, where the inline step gives it another name, and it took more time. The proof of the
  table below states the fact in the invariant and in its last assertion:

  | the form | 64 items | 256 items |
  |---|---|---|
  | each call written out | 3.9 s, 151 MiB | 63.4 s, 942 MiB |
  | a loop with a count | 6.0 s, 240 MiB | 121.5 s, 836 MiB |
  | written out, with a `return` at `len` and at the first item that decides | 5.6 s, 369 MiB | past 3500 MiB |

- The last form of the table is the one that suits `.paths`: with it, 12 items took 1.2 s. The form
  that Sapo has makes more paths at each index, and had no result in 100 s. A proof with `.paths`
  writes a loop of its own, and the guide says so.
- `len_max` is at most 1,024. An assumption about 1,024 items took 60 s.
- The first trials of `forall` in `holds` had no result at 16 items. The cause was not the
  quantifier: `holds` called `memcpy`, and DFCC gives `memcpy` a parameter when other code of the
  proof calls it too. A loop of one's own over a slice of constant items had no result either. The
  fix is a commit of its own, and §10 of the design has the reason.

What it leaves out: a range with no bound at compile time. That needs an SMT solver, which is the
next proposal. The answer here may change when CBMC's quantifiers run under one.

## 60. SMT solvers (2026-12-22)

**Ruled** on 2026-12-22. The owner took the proposed answer to the first and the third question
below. For the second the owner chose the alternative: Z3 comes in Sapo's bundles. Built on the same
day.

`.solver` took MiniSat, CaDiCaL and Kissat, which are SAT solvers. CBMC turns each product, each
division and each array into single bits for them. An SMT solver reads the operations as they are,
so it can use the rules of arithmetic. CBMC 6.11.0 writes its formula for one with `--z3`,
`--bitwuzla` or `--cvc5`, and runs the solver as a program of its own.

Tried by hand with Z3 5.5.0, Bitwuzla 0.11.1 and cvc5 1.5.0, on 4 x86-64 cores.

First, whether each solver gives the right verdict. A C file held each of `__builtin_add_overflow`,
`__builtin_sub_overflow` and `__builtin_mul_overflow` to its known results, for signed and unsigned
integers of 32, 64 and 128 bits. The C backend writes these for `+`, `-` and `*` in Debug:

- Z3 and cvc5 gave each right verdict.
- Bitwuzla did not. It proved 2 false statements for each product and for each signed `-`, and it
  refused true ones for each product and for each signed `+` and `-`. The cause is CBMC, not
  Bitwuzla. The formula that CBMC writes with `--bitwuzla` puts the overflow flag in the lowest bit,
  and then reads it from the highest. With the two parts swapped in the text of the formula, each
  verdict was right.

Second, the examples: 107 proofs, for x86-64, with 20 s for each. No solver gave a verdict that
another one contradicts. Kissat did not run here. Each time of Bitwuzla, here and below, is for the
formula with the swap:

| | MiniSat | CaDiCaL | Z3 | Bitwuzla | cvc5 |
|---|---|---|---|---|---|
| proofs with no result | 1 | 2 | 6 | 8 | 17 |
| time, against MiniSat's on the same proofs | 1 | 1.4 | 1.7 | 1.5 | 2.8 |

So an SMT solver is no better default. Third, proofs of arithmetic, with 30 or 40 s for each:

| the proof | MiniSat | CaDiCaL | Kissat | Z3 | Bitwuzla |
|---|---|---|---|---|---|
| `a * b == b * a`, from `u32` to `u64` | none | none | none | 0.7 s | 0.6 s |
| the low half of `a * b` in a `u128` is `b *% a` | none | none | none | 0.8 s | 0.6 s |
| Horner's form of a polynomial of degree 2 | none | none | none | 0.5 s | 0.6 s |
| an unrolled hash of 4 bytes is the loop's | none | 10.9 s | 3.0 s | 0.5 s | 0.6 s |
| a checked `u32` product is the `u64` product | none | 5.4 s | 1.0 s | 1.0 s | 0.8 s |
| `value * percent / 100 <= value` | 2.0 s | 2.2 s | 2.8 s | none | 2.5 s |
| no two factors above 1,000 give a product (false) | 1.8 s | 2.1 s | 2.0 s | 26.7 s | 1.0 s |

No solver had a result for four more: a quotient and a remainder give the value, a division undoes a
product, a product by halves, and a division by 10 as a product. So Z3 adds one kind of proof: two
forms of one product.

Fourth, the open question of decision 59. With `--z3`, `__CPROVER_forall` takes a range that the
proof sets. It proved a fact about 1,000,000 items in 0.05 s. But CBMC cannot read the value of a
quantifier back from Z3, and answers `ERROR` for each check of a run where one check fails. Each
`sapo.assert` has a reach check that must fail (decision 38). So each proof would get `ERROR`, and
`sapo.forall` stays as it is.

The questions, with the answer that was proposed for each:

- Which solvers. Proposed, and ruled: Z3 alone, as `.solver = .z3`. The alternatives:
  - Bitwuzla too. It has the best times of the arithmetic, and Sapo would have to correct CBMC's
    formula on its way to the solver. A form that the correction misses gives a false proof. It can
    come when a release of CBMC has the fix.
  - cvc5 too. It has the most examples with no result, and none ran 1.5 times as fast as under
    MiniSat. It also refuses some formulas with an array unless it gets `--arrays-exp`, which CBMC
    does not pass.
  - None. The gain is one kind of proof, and Kissat covers some of the others.
- Where Z3 comes from. Proposed, and refused: `z3` on PATH, or the option `.z3` of `add_proofs`, as
  Kissat came before the bundles. Ruled: Z3 is in each bundle of decision 23. Then no user installs
  it, but its program is about 30 MB, each fetch of the bundle grows for the users who never choose
  it, and it needs a new release.
- How Sapo keeps the wrong formula out. Proposed, and ruled: an example that runs the overflow
  checks of each width under each solver of `.solver`, with the false statements as `should_fail`
  proofs. A CBMC that writes a wrong formula for Z3 then fails `zig build examples`. The alternative
  trusts CBMC.

What the build does:

- `.z3` of `add_proofs` names the program. Without it, the build takes Z3 as it takes Kissat: from
  the bundle when CBMC comes from it, else from PATH. Decision 23 as amended on 2026-12-26 adds the
  bundle after PATH. The driver checks that Z3 starts before the
  first proof that chose it, and gives CBMC `--z3 --external-smt2-solver <z3>`.
- The key of a cached result reads the bytes of Z3 for the runs of Z3 alone. They take 0.1 s to
  hash, and Kissat's take 1 ms.
- `tools/cbmc_bundle.sh` builds Z3 5.5.0 from its source, with its library in the program, for the
  same hosts as CBMC. Before it writes the archive, CBMC proves a small claim with Z3 too.
- The macOS programs need macOS 13.3, and needed macOS 11 before. Z3 writes text with
  `std::format`, whose numbers need a function that the C++ library of macOS holds since 13.3. The
  owner ruled it on the same day, after a build for macOS 11 failed. Zig 0.16 itself needs macOS
  13.0.
- `examples/solvers.zig` runs `+`, `-` and `*` on five pairs for each of six integer types, under
  each solver. A free index picks the pair, so CBMC cannot compute a result itself. With CBMC's
  wrong formula for Bitwuzla in place of Z3's, `proof_z3_overflow` failed and
  `proof_z3_overflow_slip`, a false statement, proved. So the example would catch the same fault in Z3's formula.
- A Z3 that stops, prints nothing, or answers `unknown` or an error gives NOT DECIDED. One that
  answers `unsat` to all proves nothing that has a `sapo.assert`: the reach check gives VACUOUS.
- Loop invariants, contracts, `.paths`, `.undefined_reads` and line coverage run under Z3. Of 51
  proofs of six examples, one gave no verdict: `proof_allocated_kind_reads_undefined` fails, as it
  must, and CBMC then stops on a check of its own as it writes the inputs. Sapo gives NOT DECIDED.
  The two proofs with `.paths` took 88 s and 49 s, and 27 s and 19 s under MiniSat.
- The archive for x86-64 Linux grows from 8.2 MB to 15.3 MB. Z3's program is 26 MB there.

What it leaves out: Z3 as a default, and a choice of the solver by Sapo.

## 61. A SARIF file of the failures (2026-12-22)

**Ruled** on 2026-12-22. The owner took the proposed answer to each of the three questions below.
Built on the same day.

Sapo's report is text. SARIF 2.1.0 is the JSON format of OASIS for the results of analysis tools.
GitHub reads it, shows each result as an alert, and marks the line in a pull request. Today a user
who wants this must parse Sapo's text.

What a file needs, from GitHub's page "SARIF support for code scanning":

- GitHub reads the file's `tool.driver` with its rules, and for each result `ruleId`, `level`,
  `message.text`, the first of `locations`, and `codeFlows`. It ignores each property that its page
  does not name.
- A location needs a path from the root of the repository, and the line and column of its start and
  of its end. GitHub matches the path with a file that the repository holds.
- Two files of one tool for one commit need two categories. `runAutomationDetails.id` names one.
- GitHub matches a result with the same result of an earlier run by `partialFingerprints`. Its
  action `upload-sarif` writes them when the file has none.
- GitHub takes SARIF for public repositories, and for those of an organization that has its Code
  Security.

Tried by hand: a file with a rule, a result, its inputs and its calls, written by stdx's
`encode_value` from a Zig struct. The schema of OASIS decided whether it is valid. No file was
uploaded to GitHub.

- stdx 0.12.0, which Sapo pins, writes an optional field with no value as `null`. The schema refuses
  it.
- stdx 0.13.0 can leave such a field out, and its file is valid. Sapo's tests pass with it.

The proposal:

- `add_proofs` takes `.sarif = true`. The driver then writes
  `zig-out/sarif/<proof file>.<architecture>.sarif`, as `.coverage` does with its LCOV file
  (decision 30). It writes the file when a proof fails too. The text report, each verdict and the
  exit status stay as they are.
- The name of a rule is the check name of the report, such as `integer_overflow`. The message is
  the report's, then the name of the proof, the inputs and the replay test. The calls are a code
  flow, from the proof to the check.
- A check with no column, such as one of CBMC's own, gets column 1. The end is the end of the line.
- The category is `sapo/<proof file>.<architecture>/`, so a folder of files uploads as it is.
- A byte of a message that is not UTF-8 becomes U+FFFD, since JSON holds UTF-8 alone. Since
  2026-12-22 the driver reads such a byte of CBMC's report as text, `\xff`, and the file holds that
  text (design §7).
- The guide shows the step of a workflow that uploads the folder, also after a proof fails.

The questions:

- What becomes a result. Proposed: what fails the build, and nothing else. A check that fails is an
  `error`. A check that CBMC did not decide, a vacuous proof, and a `should_fail` proof that passes
  are each a `warning`, at the line of the proof where the report names no line. The alternative
  adds each `note` of the report, such as a cover and the failure that a `should_fail` proof
  expects. GitHub would then show an alert for a proof that gives the result it should.
- Where a result points when the check is outside the project, as in Zig's `std`. Proposed: the
  innermost call in a file under the directory of the build. The message and the code flow name the
  line of the check. The alternative is the line of the check, as in the text report. The
  repository holds no such file, so GitHub would have no line to mark.
- What writes the JSON. Proposed: `encode_value` of stdx 0.13.0, so Sapo's pin of stdx moves by one
  release. The alternative keeps the pin, and writes each member with `TextWriter`. It is more code,
  and a test must hold each member to the schema's names.

What it leaves out: line coverage, which the LCOV file holds, one file for all the runs of a build,
and an upload by Sapo.

What the build does:

- The text report and the file take the checks, their messages and the calls from the same
  functions. Each failure of a proof has its own result, and its own replay test where it has one.
  The text report gives one replay for each proof.
- A folder whose name starts with a dot, `zig-pkg`, `zig-cache`, `zig-out` and `node_modules` are
  outside the project. A file outside the repository gets a `file:` URI in the code flow.
- A proof with no verdict and no undecided check has the rule `not_decided`. A `should_fail` proof
  that passes has the rule `should_fail`. Each other rule is a check name.
- The columns count characters, and the file says so.
- `examples/automatic.zig` and `examples/vacuous.zig` write their files in Sapo's own checks, which
  hold parts of each one. One run by hand gave each of 41 example files a SARIF file on both
  architectures. The schema of OASIS took all 82, and each of their 28 results ends where its line
  ends.
- No file was uploaded to GitHub.

Two choices of the build that the proposal did not hold:

- Each path starts from the nearest directory that holds the project and a `.git`. With the
  directory of the build, the paths of a project in a folder of its repository would name no file.
- SARIF asks for `{{` in place of a literal brace in a message, since `{0}` names an argument. Sapo
  writes one brace. GitHub's page does not say that it reads the two as one, and a replay test that
  a person copies from an alert must compile. A replay test holds no digit after a brace, but the
  message of an assert or a string input can hold `{0}`. The owner ruled one brace on 2026-12-22.

## 62. Gaps that connect-zig showed (2026-12-22)

**Ruled** on 2026-12-22. The owner took the proposed answer to each of the four questions below.
All four are built.

What the build does:

- For question 1, the library writes the legal values of each value of `.values` in the manifest,
  and the driver adds them to the invariant. An integer of an odd width had the same fault as a
  `bool`, which the trial did not show: a `u5` could hold 200, and Zig removes `low <= 31` from
  `holds`. So its values are added too. An enum that is not exhaustive takes the values of its tag
  type. A type of more than 64 bits keeps any value.
- For question 2, `src/sapo_automatic_value.zig` makes the arguments. Each struct, optional and slice
  is a level, so `[]const Header` has 3. Structs that share one array in new memory cost too much:
  CBMC joined their pointers from single bytes, and a proof of 2 headers passed 4 GiB. So only a
  slice of plain elements takes new memory. A slice whose elements hold slices points to a typed
  array in the frame of the proof.
- 19 of the 27 functions that the trial's sets skipped for the type of an argument now take a proof.
  With a limit of 12 s, 4 are PROVED: `find_header`, `origin_permitted`, `deadline_of_query` and
  `selected`. With slices of up to 1 element, 90 s and an `.unwind` that covers each loop, 6 are.
  The other 13 reach a limit of time or of memory.
- One run ended some paths early, at the wrappers of decision 63 that the driver did not take yet.
  In it, `write` of `error_json.zig` failed at checks of stdx's JSON writer. The function takes a
  writer, whose fields hold the state of a text, and the set gives them states that the writer never
  makes. The guide tells the user to state a rule, or to exclude such a function.
- 8 of the 27 stay skipped. 5 take a type that holds a pointer to one item or to a function, and
  one a type that holds an array of slices. 2 take a type of 5 levels, as `?RpcError`: an optional
  of a struct of a slice of structs of slices.
- The limit stays at 4 levels, as the owner ruled on 2026-12-22, after the build. A limit of 5 adds
  proofs of those 2 functions. But `encode_status` takes the same type with one level less, and its
  proof already reaches its limit.
- A pointer or a slice of more alignment than its item, as `*align(16) u32`, stopped the compile of
  the whole set. The set now skips the function, and the report names it.
- The build breaks no function of the trial: each one that had a result before has the same one.
- For question 3, the walk takes an enum as a type with a rule. A set over connect-zig's `code.zig`
  now gives the 5 proofs that the set over the enum gave. 3 passed, and 2 failed at the same
  asserts.
- For question 4, the line of a type counts its functions, but not those that `.exclude` names. The
  C of a file with no proof holds `sapo_architecture`, and no manifest. So the driver tells such a
  file from a C that Sapo's root did not make, which still stops with `ManifestMissing`.

On 2026-12-22, Sapo ran on connect-zig at the commit `9bb5b17`: on its `protobuf` module, the
runtime of protocol buffers, and on its `connect` module, the core of the RPC protocols. A scratch
project held the proofs, on x86-64 Linux with CBMC 6.11.0 and MiniSat. The trial found no bug in
connect-zig.

- Hand proofs passed for the round trips of the wire format: a varint of any `u64`, zigzag, and a
  value of each of seven scalar kinds. Each took less than 3 s.
- One automatic set for each of 22 files gave 28 proofs. 18 passed, and 6 had no result after 12 s.
  4 failed: 2 at an assert that the function's caller must meet, and 2 at an `.unwind` too small.
- The sets skipped 49 functions. 27 of them take an argument of a type that Sapo makes no value of.

One failure was Sapo's own. CBMC gave a `bool` of `sapo.any` any byte, and not only 0 and 1, so a
proof of right code failed. The commit `a4fb6a0` fixes it. These gaps remain:

- **A loop invariant frees a `bool` or an enum to a value that the type does not have.** After the
  loop, a `bool` was neither true nor false, and a `switch` on an enum failed at
  `[corrupt_switch]`. A user can state the values of an enum in `holds`. No `holds` can state them
  for a `bool`, because Zig removes `seen == true or seen == false`.
- **A set makes no value that holds a slice.** At least 22 of the 27 functions take only values and
  slices, as `[]const Header` does, where a `Header` holds two strings. A set also proves no
  method of `wire.Reader`, which holds the bytes that it reads. A `sapo_invariant` in the type does
  not help: Sapo then names each method as skipped.
- **A set proves no method of an enum with no rule.** Decision 33 left out a type with no rule,
  because each of its fields gets any value. An enum has no field, and each of its values is legal.
- **The report does not tell what a set left out.** A file whose sets give no proof stops with
  `ManifestMissing`, and tells the user to build it from Sapo's proof root, which the user did. The
  report names no type that has no rule. `parse_timestamp` passed with texts of up to 6 bytes, but
  it refuses each text under 20 bytes at its first line.

Tried by hand:

- The driver added `seen == 0 || seen == 1` to the invariant of a loop. The proof of the `bool` then
  passed, with one check more.
- Four functions that the sets skip took arguments made with `sapo.any_new_slice`: `find_header`,
  `origin_permitted`, `deadline_of_query` and `selected`. Each proof passed in less than 2 s.
- A set over the enum itself, `sapo.automatic(code.Code, .{ .unwind = 20 })`, proves its methods
  today. 3 of 5 passed, and 2 failed at an assert that the caller must meet.

The questions:

1. What a loop invariant frees. Proposed: the driver adds the legal values of each `bool` and each
   enum of `.values` to the invariant. The check of the invariant then also covers them, and the
   user writes nothing. An enum that is not exhaustive keeps any value. The alternative is a line in
   the guide. It gives a user no way to state a `bool`.
2. Arguments that hold slices. Proposed: a set makes a struct, an optional or a slice whose parts
   are values and slices, to a depth of 4. Each slice inside is new memory of up to
   `.slice_len_max` items, as `sapo.any_new_slice` gives. A type with a rule keeps its rule. The
   alternative is that a type declares `sapo_any`, as today. That puts Sapo's calls in a library
   that a project may not want to change.
3. Methods of an enum. Proposed: the set of a module also proves the methods of each enum that the
   module declares. The new proofs can fail at an assert that the caller must meet, so a project's
   run can fail after it moves to this version. The alternative keeps a set over each enum.
4. The report of a set. Proposed: a file with no proof says so, and exits with status 2 as today. A
   type with functions and no rule gets one line, as a skipped function does. The alternative adds
   a check that finds each automatic proof that ends before most of its function. Line coverage
   shows that today, for a second run of CBMC.

What it leaves out:

- A value for a `comptime` parameter that is an enum, such as `comptime kind: Kind`. 7 functions
  have one, and each also takes a type that must fit the kind.
- An argument that holds a function pointer or a pointer to one item, which 4 functions take.
- Text that `std.fmt` writes. 3 proofs that format a number stopped at a limit, as in decision 55.

## 63. The two safety checks that the C leaves out (2026-12-22)

**Ruled** on 2026-12-22: the owner took each proposal below. The build reads the lists that Zig
writes, and this decision comes before question 2 of decision 62. Built on the same day, as "What
the build does" at the end of this entry says.

Sapo gives PROVED for code that panics. The example of an enum for decision 62 showed it. Its method
gave `@enumFromInt(8)` for an `enum(u8)` whose names are 1 to 7. A native program panics there with
`invalid enum value`, in Debug and in ReleaseSafe. The proof passed.

The cause is Zig's compiler. Two of its checks need help of the backend: a test of a number against
the names of an enum, and a test of an error against a set. Zig 0.16.0's C backend has neither test,
so the compiler leaves both checks out and says nothing.

A sweep then ran 38 functions in a native ReleaseSafe program and under Sapo. They reach each panic
of `std.debug.FullPanic` but `noreturnReturned`. 34 gave the same result. 4 panicked and passed the
proof:

- `@enumFromInt` of a number that fits the tag's bits and has no name.
- `@tagName` of an enum whose number has no name.
- `@errorCast` of an error, and of an error union, to a set that does not hold the error.

What it touches:

- Seven Zig projects of the owner, connect-zig and colibri among them, hold 581 lines with
  `@enumFromInt` and 11 with `@errorCast`. The count includes tests and generated code.
- Colibri's 4 proofs convert no number to an enum. The conversions that connect-zig's trial reached
  are right by hand: `Code.from_number` refuses each number over 16, and 0 to 16 have names.
  `WireType` is not exhaustive, so each number is legal.

**What Zig itself gives.** Its LLVM backend writes both checks. In a trial, `zig build-obj -fllvm
-femit-llvm-ir -fno-emit-bin` in Debug took 1.5 s for a file of 5 functions, and wrote:

- One function for each enum that a check needs, `__zig_is_named_enum_value_ir.Day`, with each legal
  number. It wrote one for an enum inside a function and one for the enum of a generic type too. The C
  gives the same name beside its type: `/* ir.Day */`.
- One `switch` for each `@errorCast`, with the numbers of the set, and the line and the column of the
  call.
- Each error with its number, as `!DIEnumerator(name: "error.One", value: 1)`. The C names them too,
  as `zig_error_One = 1u`. Two lines more in the file moved `error.One` from 1 to 3, so the numbers
  of two compiles can differ.

The questions:

1. The check of an enum. Proposed: `add_proofs` compiles each proof file a second time, to LLVM IR,
   and the driver reads the numbers of each enum. It then writes the check at each conversion to
   that enum in the C, and at each `@tagName`. The alternatives:
   - Read the enum's names from the Zig source. The driver would have to compute each value itself,
     and it cannot for an enum that `@Enum` makes or a generic type holds.
   - Fail each conversion that a proof reaches, unless the enum has a name for each number of its
     bits. It is simple, but correct code then fails, and 581 lines are too many for that.
   - The text in the guide alone. Sapo then keeps a verdict that can be false.
2. The check of `@errorCast`. Proposed: the same IR gives the set of each call, by its line and
   column. The driver joins the numbers of the two compiles by the names of the errors. The
   alternative fails each `@errorCast` that a proof reaches, with the message that Sapo cannot check
   it, as inline assembly does.
3. An enum or a call that the driver finds in the C and not in the IR. Proposed: the proof fails
   there, at `invalid_enum_value` or `invalid_error_code`, with a message that Sapo does not know the
   legal values. The alternative is a note beside PROVED, which a user can miss.
4. The order of the work. Proposed: this decision comes before question 2 of decision 62, because a
   false PROVED is worse than a missing proof.

What it costs: a second compile of each proof file. A proof that passed can fail, and the failure is
true.

What the build does:

- The proposal named two checks. The IR showed a third with the same cause: the check of a corrupt
  value at a `switch` with an `else`, and at each `continue` to a labeled `switch`. The C keeps the
  check of a `switch` with no `else`, or with `inline else`. Sapo puts back all of them, as
  `corrupt_switch`.
- `add_proofs` makes two objects of one root: the C, and LLVM IR for the same target. The driver
  takes the IR as `--ir=<file.ll>`, which it requires.
- The two compiles must hold the same code, and code can branch on `builtin.zig_backend`. The first
  build of this decision gave PROVED for a conversion in the branch of the C backend, since the IR
  held the other branch. It also failed each function that only the C held. So `sapo zig-lib` writes
  a Zig library of links, and one file of its own, `std/builtin.zig`. There the name
  `CompilerBackend.stage2_llvm`, which Zig's generated `builtin` reads, gives `.stage2_c`. The
  alternatives were a module `builtin` of Sapo's, which Zig refuses, and a failure at each branch
  on the backend, which fails correct proofs. `examples/backend.zig` holds the shapes.
- `builtin.object_format` still differs, `.c` in one compile and `.elf` in the other, and no file of
  Zig's library decides it. A conversion in a branch that only `.c` takes has no check. No source
  that Sapo saw has such a branch.
- The driver joins the two by place and by type, not by the text of a statement alone. The C also
  makes an enum of a number with no check in Zig: a read from a packed struct, and code under
  `@setRuntimeSafety(false)`. The IR holds no check for them, so Sapo writes none.
- For question 3, the rule reads from the other side. A check of the IR that finds no statement in
  the C fails the proof at its place. A function of the C that the IR lacks fails as
  `missing_checks`. Each message starts with `sapo cannot`. The C backend also writes functions
  that no Zig source holds: one for each `@tagName`, and a wrapper for a `@call` with
  `.never_inline` or `.never_tail`. A wrapper only calls its function, so none of them fails.
- An enum with a tag of more than 64 bits always fails so. No enum of the projects that Sapo saw has
  one.
- C keeps an error and a `u16` in one type. So a copy of a `u16` at the place of an `@errorCast` is
  checked as an error, and can fail with no fault. The alternative was to check the first copy
  alone, and that could miss the right one.

What showed that it holds:

- The sweep of 38 functions again: each one that panics fails its proof, and the one that returns is
  PROVED.
- 61 shapes of code around these checks, as the operand of a call, a field, an optional, an inline
  function, a generic function and a loop. A native ReleaseSafe program ran each shape on all 256
  values of a byte. Sapo proved the values that return and failed the values that panic, for 60
  shapes. The one left is the enum with a tag of 100 bits, which fails on each value.
- Names of functions, enums and errors that are no identifiers, and names longer than the 100 bytes
  at which the C backend cuts them.
- Automatic sets over nine modules of connect-zig, with 17 proofs: 10 are PROVED, 3 fail at an
  assertion of connect-zig's own, and 4 reach a limit of 12 s. No message starts with `sapo cannot`.
  A later set gave a proof 90 s, and reached a `@call` with `.never_inline` in stdx. Its wrapper
  failed as `missing_checks`, on code with no fault, until the driver took the wrappers.
- 51 mutations of the new code. A test or an example fails for each one.

What it cost, on a machine with 4 CPUs: each of the two compiles takes 0.06 s to 0.25 s for three
examples. A module of connect-zig that imports the codecs of stdx takes 4 s with an empty cache,
against 2 s for the C. The first compile with a new version of Sapo also reads Zig's library again,
since its path is new.

## 64. A change to CBMC in Sapo's bundles (2026-12-22)

**Ruled** on 2026-12-22: the owner took each proposed answer below.

CBMC 6.11.0 can stop with an invariant violation when it reads an array back from Z3 for its
report. Decision 60 named one such proof. The verdict is then NOT DECIDED. It is never a false
PROVED.

The cause is in `smt2_convt::parse_array` of CBMC. Z3's model can leave out the value of an item.
CBMC then gives that item an expression with no type, and stops when it writes the trace. The
development version of CBMC of 2026-12-22 still stops. A pull request of 2026-09-10,
https://github.com/diffblue/cbmc/pull/9161, gives the item its type and the value `unknown`. No
maintainer has merged it. It adds 8 lines to one source file and removes 1. It starts from the
commit that `tools/cbmc_bundle.sh` pins.

A trial compared CBMC 6.11.0 with the same version and this change, on x86-64 Linux with Z3 5.5.0:

| proofs under Z3 | NOT DECIDED before | NOT DECIDED with the change |
|---|---|---|
| 10 small proofs of `alloc`, `dupe`, `@memset` and a list | 0 | 0 |
| 13 such proofs with `.undefined_reads` | 3 | 0 |

- One of the 3 proofs has no fault. Each `sapo.assert` has a reach check that must fail (decision
  38), so CBMC writes a trace for a correct proof too.
- The other 10 of the 13 gave the same verdict with both. Two of them, over `u32`, fail at a read of
  memory that `@memset` did set. That was a fault of Sapo with each solver, which decision 58 names
  and which is corrected.
- The proof of decision 60 stopped in each of 5 runs before, and in none with the change.
- CBMC ran alone on the C of 194 proofs of the examples, with 12 s for each. No check that both
  builds decided changed its result.

The questions:

1. What Sapo does about it. Proposed, and ruled: each bundle holds CBMC 6.11.0 with this one
   change. The alternatives:
   - Wait for a release of CBMC with the fix. It costs nothing, and no verdict is false. But the
     last three releases came 2 to 5 months apart, and the change is not merged.
   - Run the proof again when CBMC stops, with the report as plain text, which does not stop. This
     helps a user whose own `cbmc` is on PATH too. But the driver then needs a second reader, and a
     failure has no inputs.
   - Pin a commit of CBMC's development version. It does not hold this change, and it brings each
     other change since August.
2. How the script applies it. Proposed, and ruled: `tools/cbmc_9161.patch` holds the change to
   `src/solvers/smt2/smt2_conv.cpp`, and names its author and its commit, `fcc347cc`. The script
   checks CBMC's commit as today, then runs `git apply`, and stops when that fails. So the patch
   cannot stay by accident once a release has the change. Before it writes the archive, the script
   gives CBMC a short C file that stops 6.11.0, and requires its trace. The README of the
   bundle names the patch. The alternative is a fork of CBMC, which Sapo would have to keep.
3. The name. Proposed, and ruled: `cbmc-6.11.0-sapo1-kissat-4.0.4-z3-5.5.0`, for the archive and
   the release. The alternative keeps the archive's name and changes the tag alone. Two different
   programs then have one name.
4. When. Proposed, and ruled: now. The build of the three bundles took 52 minutes last time. Each
   user of a bundle then downloads 13 MB to 16 MB again, and proves again what the cache holds,
   since a key reads the bytes of `cbmc`. The alternative waits for the next change of a bundle.

What the build does:

- `check_trace` of the script gives CBMC the C file, and requires the exit status 10 and a report
  that is JSON. The C and Z3 are fixed, so the result is too: the CBMC of the bundle before failed
  it with status 134 in 5 runs of 5, and one with the patch passed in 5 of 5.
- `tools/bundle_check` holds no proof for this. Whether 6.11.0 stops depends on the model that Z3
  finds, and a small change of the C moves it. Of five proofs of correct code, two stopped 6.11.0,
  and one of the two passed under it as a proof of `tools/bundle_check`.
- The hash in `build.zig.zon` holds each archive to the one whose script ran the check.

What it leaves out:

- A `cbmc` on PATH. It comes before the bundle (decision 23), so it can still stop. The guide keeps
  its text about this.
- A second stop under Z3, at a cast of a struct to another struct type. The proof
  `proof_lookup_takes_whole_keys` of `examples/composite.zig` reaches it when it runs under Z3. The
  development version of CBMC stops there too.
- Bitwuzla. The fix for its wrong formula, https://github.com/diffblue/cbmc/pull/9145, is merged and
  in no release. Decision 60 waits for one.

## 65. Proofs of a parser of a wire protocol (2026-12-22)

**owner**: ruled on 2026-12-22. The owner took the proposals of questions 1, 2 and 3, and the order
of question 5. Question 4, a bound for each loop, stays out. Questions 1, 2 and 3 are built.

The owner asked for the features that a parser of the Postgres wire protocol needs. A trial wrote
proofs of one such parser with the Sapo of today. It has three parts:

- The header of a message: a tag byte and a length word.
- The startup packet: a length word, a code, and pairs of C strings up to an empty name.
- A scanner that takes each read of a socket, and keeps a part of a message between two reads.

The times are from a machine of 4 x86-64 cores, with a limit of 3,000 or 4,096 MiB for each proof.
The trial imitated items 1, 2 and 4 below by hand, in a copy of the parser. So a time with a feature
is an estimate of what the feature gives.

What works today:

- The header needs nothing new. Each header is PROVED in less than 1 s, and `write_header` gives
  back the bytes that `parse` read.
- A loop invariant proves the parse of each startup packet of up to 2,048 bytes in 22 s, and that
  its loop ends. The proof replaces `std.mem.findScalarPos`, the search for the zero byte, by a stub
  with no loop. `sapo.stub_private("mem.findScalarPos", ...)` names it.
- With `.unwind = 10` and no stub, a packet of up to 16 bytes takes 13 s. With `.unwind = 18` it had
  no result in 170 s. So a larger bound does not lead to the packets of 10,000 bytes that Postgres
  takes.

What stops the other proofs:

1. A `@memcpy` of a free length. CBMC's `memcpy` copies through a new array of that length. One copy
   of up to 8 bytes into a buffer of 130 takes 18 s and 466 MiB, and four take 114 s and 1,715 MiB.
   The same copies as a loop take 2 s and 94 MiB, and 13 s and 223 MiB. A scanner makes such a copy
   for each part of a message. One read of 1 byte from any state of the scanner takes 37 s and
   2,456 MiB, and 2 s and 112 MiB with loops. A read of up to 5 bytes runs out of memory, and takes
   11 s with loops.
2. A loop of a generic function takes no invariant. The scanner gives each message to a function
   that its caller names at compile time, so its loop is in a generic function. With that function
   made plain, and a buffer of 4 bytes, an invariant proves each read of up to 1,024 bytes in 23 s, from
   any state that a read can leave.
3. A stub of a function of `std` is trusted. `sapo.Contract` takes no generic function, so no proof
   checks what the stub of `findScalarPos` gives.
4. One `.unwind` for each loop. The scanner's loop runs 5 times where a copy runs 8 times. The proof
   that a split of 8 bytes into two reads changes no message ran out of memory with one bound. With
   a bound for each loop, it takes 69 s, and 10 bytes take 79 s.

The questions:

1. The copies. Proposed, and ruled: an option of a proof, `.copy_len_max`. With it, the driver writes each
   `@memcpy` and `@memmove` of a free length as a loop of up to that many items, whatever `.unwind`
   says. A longer copy fails as `[unwind]`. The alternatives:
   - A loop for each such copy with no option. A proof with a small `.unwind` that copies more bytes
     passes today, and would fail.
   - Text in the guide that tells the user to write a loop. The code under proof then changes for
     its proof.
2. Generic functions. Proposed, and ruled: `sapo.loop_invariant_private` and `sapo.Contract` take a function by
   its path, as `sapo.stub_private` does (decision 49). A path of a generic function with two
   instances in one proof stops the run, as it does for a stub. The alternative is
   `sapo.instance(function, .{ u8 })`, which names the types. For a function that takes another
   function at compile time, the proof must then repeat each such argument.
3. The searches of `std`. Proposed, and ruled: Sapo holds a contract of `std.mem.findScalarPos` for bytes, and
   its own examples check it. A proof then names `sapo.std_contracts.find_byte`. It needs question
   2. The trial did not check that contract, so the build must show first that CBMC can. The
   alternative is that each user writes the contract.
4. A bound for each loop. Proposed, and ruled out: `.unwinds`, a list of a function's path, the number of its loop
   and the bound. Each other loop takes `.unwind`. The alternative, which the owner took, is
   to leave it out, since questions 1 and 2 remove the need in most proofs of the trial.
5. The order. Proposed, and ruled: 1, 2, then 3, each in a commit of its own, with an example of a parser
   of messages and C strings that Sapo's repository holds.

What the build does for the copies:

- `src/driver/copies.zig` reads the copies of a slice from the C, and writes a function for each type
  of item. A piece before the copy calls it, under a macro that only a proof with `.copy_len_max`
  defines. The driver writes the C as before when no proof of the file sets the option.
- The piece holds the checks that CBMC's `memcpy` and `memmove` make: the source is readable, the
  target is writable, and a `memcpy` does not overlap. They have the same names, and the report now
  gives their column too. Zig checks an overlap itself, but not under `@setRuntimeSafety(false)`.
- A copy past the limit fails as `[unwind]`, with a message that names `.copy_len_max`. The message
  of a loop names `.unwind`, which does not bound the copy.
- The function holds a statement for each item, and no loop. The first build had a loop. A copy in a
  loop with an invariant then failed `[modifies]`, since CBMC 6.11.0 took the counter of the inner
  loop for memory of the outer one. CBMC's commit `09fe1949` of 2026-09-14 treats this case, and no
  release holds it.
- An item has two forms. With an `if` around it, four copies into 130 bytes took 6 s, and 11 s when
  the function returned after the last item. With `.paths`, one copy took 19 s with the `if`, and 1 s
  with the return. So a proof with `.paths` takes the second form.
- The largest limit is 4,096, as for a fill of Sapo (decision 53).
- On the unchanged code of the trial's scanner, one read of up to 5 bytes takes 12 s and 430 MiB. The
  proof that a split of 10 bytes changes no message takes 87 s and 2,240 MiB, at an `.unwind` of 5.
  Both ran out of memory before.

What the build does for the generic functions:

- `sapo.loop_invariant_private` takes the path of the function, and so does `sapo.Contract`.
- A file with two proofs often holds two instances of one function, one for each proof. So the
  driver walks the C from each proof, and takes the instance that the proof reaches. It refuses the
  path only when one proof reaches two. The same rule now holds for `sapo.stub_private`.
- A proof whose code calls the function through a pointer in a table still finds it, since the walk
  follows each global that a function names.
- On the unchanged code of the trial's scanner, one read of up to 64 bytes from any state takes about
  2 minutes and 3,600 MiB with an invariant of its loop. That proof uses CBMC's own copy. With
  `.copy_len_max` at 16, it passes 4 GiB. So the option helps small copies, and costs more than
  CBMC's copy for large ones.

What the build does for a contract by a path:

- `ensures` gives the types of the function, since no Zig expression does. `check` calls a function
  of those types in the library, and the driver sends each call of it to the function of the path,
  with the jump of a stub.
- The proof that checks the contract may not reach the function. So the driver takes the instance
  whose C types are those of the contract, in the whole file. It refuses two such instances: the
  check would hold for one, and the stub could replace the other.
- The C types are not enough. C writes a `u3`, an `enum(u8)` and a `u8` as one type. In a trial, a
  contract for a `u3` was PROVED over a function of a `u8`. Its stub then proved a false fact about the
  value 9. The LLVM IR of the proofs, which the build makes since decision 63, names the Zig type of
  each function. The driver compares the two, and refuses a contract whose types differ.
- The contract of a recursive function holds by its path too: a check of 900 levels takes 3 s.
- `loops.zig` now counts each loop over the lanes of a vector operation, as CBMC does. Before, an
  invariant of a loop after such an operation went to another loop, and the proof failed.

What the build does for the search:

- `sapo.std_contracts.find_byte` is a contract by the path `mem.findScalarPos`. A file checks it in a proof
  of its own before another proof takes its stub, as for each contract.
- `ensures` states that no earlier byte holds the value for one free index, since a quantifier in the
  stub cost more than the search. `check` itself gives that index any value. With the index left to the
  proof, a check that forgot it would cover the first byte alone, and pass.
- CBMC checks the contract for each start in a slice of up to 40 bytes in 86 s, and of up to 64 in 215
  s. From the start of the slice alone, up to 256 bytes take 30 s, and up to 1,024 take 194 s. The
  examples hold the checks of 40 and 256 bytes.
- The example's parser keeps its state in a struct, and its loop calls a method of it. The driver
  refused each invariant that named such a `var`, because the C sets it field by field. It now
  follows the pointers back to the local.
- With the stub and an invariant, the parse of each payload of up to 512 bytes takes 7 s, and its loop
  ends. Before, a search in 16 bytes took 13 s.

What it leaves out:

- The proof that a second walk of the pairs stays inside a packet that the parse took, for each
  length. The walk trusts the parse, and an invariant of one loop cannot state what the other loop
  saw. For 16 bytes, it takes 134 s today.
  On 2026-12-24 a trial proved such a walk with ghost state, and `examples/second_walk.zig` shows it.
- A split of more than 10 bytes. On 2026-12-24 `examples/split_reads.zig` proved each split of a stream, by
  induction over the calls of the scanner.
- Packets of more than 2,048 bytes. A free array of 10,000 bytes passed 4 GiB in the trial. The
  cause was Sapo's own fill of the array, which wrote each element in a pass of its own. Decision 67
  fills it in one step.
- An invariant of a loop that holds a vector operation, such as the loop of `findScalarPos`. CBMC
  refuses it, since the operation is a loop over its lanes in the C. A trial unwound those loops first,
  with `goto-instrument`. The search was then PROVED for 64 bytes in 134 s, and had no result for 256
  bytes in 600 s. So it helps the contract little, and the check from a fixed start helps more.

## 66. A second change to CBMC in Sapo's bundles (2026-12-23)

**Ruled** on 2026-12-23. The owner took each proposed answer: the bundles hold this change too, under a
new name, and they are built now.

A loop with an invariant can call a function that holds a loop of its own. When that inner loop has
no invariant, CBMC 6.11.0 fails each write to a local of the inner loop as `[modifies]`. The code is
correct, so the failure is false. The fault adds failures alone, so it gives no false PROVED. A parser reads each message in such an
inner loop, so the proof of its outer loop meets this at once.

```zig
fn sum(items: []const u8) u64 {
    var total: u64 = 0;
    for (items) |item| total += item; // [modifies] fails here
    return total;
}

fn run(items: []const u8, count: usize) u64 {
    var last: u64 = 0;
    var i: usize = 0;
    while (i < count) : (i += 1) last = sum(items); // this loop has an invariant
    return last;
}
```

CBMC's pull request https://github.com/diffblue/cbmc/pull/9164 treats this case. It was merged on
2026-09-15, after 6.11.0 of 2026-08-21, and no release holds it. It adds 18 lines to
`dfcc_cfg_info.cpp` and removes 4.

A trial built `goto-instrument` of CBMC 6.11.0 with this change, on x86-64 Linux, and ran four
proofs of two such functions:

| proof | the right result | 6.11.0 | with the change |
|---|---|---|---|
| correct code | PROVED | `[modifies]`, 6 times | PROVED |
| the inner loop writes a global that the options do not name | `[modifies]`, once | `[modifies]`, 5 times | `[modifies]`, once |
| an `.unwind` too small for the inner loop | `[unwind]` | `[modifies]` and `[unwind]` | `[unwind]` |
| an invariant that a pass breaks | `[loop_invariant]` | `[modifies]` and `[loop_invariant]` | `[loop_invariant]` |

The questions:

1. What Sapo does about it. Proposed, and ruled: each bundle holds this change too, as decision 64 did for the
   first one. `tools/cbmc_9164.patch` holds it, and the script stops when it no longer applies. The
   alternatives:
   - Wait for a release of CBMC with the change. It costs nothing. Until then, a user gives each inner
     loop an invariant of its own, which passes today, or a stub of the function.
   - The driver drops the check of a write to a local of a called function, since such a write is
     always allowed. This helps a user whose own `cbmc` is on PATH too. But Sapo then overrules a
     failed check of CBMC, and a mistake there hides a fault.
2. The check of a bundle. Proposed, and ruled: `tools/bundle_check` gets the proof of correct code above. It
   fails under 6.11.0 in each run, so the bundle cannot lack the change by accident.
3. The name. Proposed, and ruled: `cbmc-6.11.0-sapo2-kissat-4.0.4-z3-5.5.0`, for the archive and the release.
4. When. Proposed, and ruled: now, since proofs of parsers need it. Each user of a bundle downloads 13 MB to
   16 MB again, and proves again what the cache holds.

What it leaves out:

- A `cbmc` on PATH, which comes before the bundle. The guide names the case and the invariant that
  avoids it.

What the build does:

- `check_inner_loop` of `tools/cbmc_bundle.sh` gives CBMC a C file with a loop and an invariant. The
  loop calls a function that holds a loop with none. The code is correct, so CBMC must prove it. The
  bundle before fails it, and one with the patch passes. The script then writes the archive.
- `goto-instrument` reads the C of CBMC's library with a `gcc` from PATH. The check gives it one that
  runs the compiler of the builds.
- `tools/bundle_check` proves `count_whole`, whose loop has an invariant and calls a function that holds
  a loop with none. The CBMC of the bundle before fails that proof.

## 67. A fill of integers in one step (2026-12-23)

**Ruled** on 2026-12-23. The owner took each proposed answer: integers of 8, 16, 32 and 64 bits are
filled in one step, the report stays as it is, and the bound of 4,096 stays for the loop alone. Built on
2026-12-23, as "What the build does" at the end of this entry says.

Decision 65 left one case out: a proof over a long free array passed 4 GiB. Postgres takes a
startup packet of up to 10,000 bytes, and the longest that a proof of the trial held was 2,048.

The cause is Sapo's own fill (decision 53). `sapo.any_slice` writes each element of its storage in a
pass of its own. CBMC keeps a version of the array for each write, so its memory grows with the
square of the length. The code under proof has no part in this. These proofs read one byte of the
slice, on x86-64 Linux:

| free bytes | seconds | MiB |
|---|---|---|
| 512 | 1.9 | 82 |
| 2,048 | 9.3 | 562 |
| 4,096 | 29.5 | 1,873 |

A trial changed the fill in Sapo's C by hand, to one `__CPROVER_havoc_slice` over the storage. The
same properties hold and fail:

| proof over 4,096 free bytes | each byte | in one step |
|---|---|---|
| one read | 46.1 s, 1,903 MiB | 0.9 s, 82 MiB |
| a loop to the first zero byte, by an invariant | 34.2 s, 2,028 MiB | 4.5 s, 194 MiB |

In plain C, one step over 10,000 bytes takes 1.5 s and 154 MiB, and over 65,536 bytes 9.7 s and 1,083 MiB.

The questions:

1. The fill. Proposed: the driver gives a fill of integers of 8, 16, 32 or 64 bits one step in place of
   its loop, since each value of their bits is legal. Each other element type keeps the loop of
   decision 53: a `bool`, an enum or a struct has values that are not legal, so each element needs
   its own assumption. The alternatives:
   - Leave the fill, and state in the guide that a long input costs the square of its length.
   - Give each element type one step, and then assume the legal values of each element in a loop.
     The loop only reads, so it can cost less than today. The trial did not measure it.
2. The report. Proposed: it stays as it is. The trace of a failure holds the whole array at that step,
   so the driver splits it into elements for the inputs and for the replay.
3. The bound of 4,096 elements of decision 53. Proposed: it stays for the loop alone. A fill in one step
   has no passes, so it takes a storage of any length.

What it leaves out:

- The solver's work on a long array. A proof whose code reads many places of the array still pays
  for each read.
- A fill of a part of an array, such as that of `any_sentinel_slice`. CBMC replaces the part inside the
  whole, and its memory still grows with the square of the length. A proof that reads one byte of 4,096
  takes 6.4 s and 207 MiB with it.

### What the build does

- `fill` of `sapo_composite.zig` calls an extern function named for the type, such as
  `sapo_nondet_fill_i16`. `rewrite_nondet.zig` writes its body. The body checks that the storage is
  writeable, drops the followed undefined byte from it (decision 58), and copies an array with no
  value over it with `__CPROVER_array_replace`.
- The trial used `__CPROVER_havoc_slice`. The trace then holds the values in a variable of CBMC's own,
  whose name can change with a release. The array of the body has a name that Sapo gives.
  `__CPROVER_array_copy` is no choice: it writes past the end of a shorter array.
- `cbmc_trace.zig` splits the array into one value for each element, so the report and the replay read
  both kinds of fills the same way. A replay of an earlier version still runs.
- A fill of memory that the proof may not write fails at `[precondition_instance]`, at the line of the
  call in the proof. With the loop, each write failed at `[pointer]`.
- `examples/long_input.zig` proves a reader of records over any packet of up to 10,000 bytes, with a
  loop that ends, in 9.3 s and 292 MiB. Its cover shows that the last byte can have any value. Another
  proof gives a digit to each nibble of an array of `u4`, whose fill keeps the loop.
- The proof over 4,096 free bytes that reads one of them takes 2.4 s and 89 MiB, where it took 29.5 s and
  1,873 MiB. The parser of `examples/std_contracts_messages.zig`, which reads pairs of strings that end
  with a zero, is PROVED for each payload of up to 10,000 bytes, in 29 s and 548 MiB.
- A slip in the fill is caught: 10 mutations of the driver by its unit tests, and 6 of the fill itself
  by the proofs of `examples/long_input.zig` and `examples/undefined.zig`.


## 68. Modules that export their own memset (2026-12-23)

**Ruled** on 2026-12-23: "Rename it in the C", so the function takes a name of its own.

A program can export a `memset` of its own. Zig 0.16 gives Linux programs one that writes a byte a
step, so a module of vector stores in its place is common. Each proof of a file that imports such a
module is NOT DECIDED:

```text
sapo: cbmc: function symbol 'memset' redefined with a different type:
Original: void * (void *, signed int, size_t)
     New: uint8_t * (uint8_t *, signed int, uintptr_t)
```

Zig's C backend gives the exported function its C name, by `#define codec_memset__2250 memset` and a
declaration of `memset` with Zig's types. CBMC holds a declaration of `memset` with C's types, and
stops. It does not matter whether the proof reaches a `@memset`.

A trial changed those two lines by hand, to a name that Sapo gives. The proof of a function that sets
a slice to 0 was then PROVED, in 0.6 s and 36 MiB.

The questions:

1. What Sapo does about it. Proposed, and ruled: the driver gives the module's function a name of its own
   in the C, so each `@memset` takes CBMC's model of `memset`. That model writes the byte to each place
   and nothing else, and it costs no loop. A proof can still call the module's function by its Zig name,
   and prove that it does the same. The alternatives:
   - Each `@memset` calls the module's function, as the program does. A slip in that function then fails
     each proof that reaches it. But each `@memset` becomes a loop that `.unwind` must bound, also the
     one that writes `undefined`.
   - Leave it, and let the guide say so. The user then moves the export to the root file of the program,
     which no proof imports.
2. Which names. Proposed, and ruled: `memset`, `memcpy` and `memmove`, the three that the C backend
   writes itself. The alternative is each name that CBMC declares, such as `strlen`. A module that exports one of those
   is rare, and the message of CBMC names it.

What the build does:

- `own_exports.zig` reads the C before the rest of the driver does. It takes the `#define` out and puts
  the function's own name into its declaration. The function then has the name that the C backend gives
  each function with no export, so contracts, stubs and the report find it as before.
- An `extern fn memcpy` in Zig gave the same stop, by the same line of C. Its declaration goes, since zig.h
  has one, and its calls take CBMC's model.
- A second name of an exported `memset` still calls the module's function.
- No other name needs this. zig.h declares these three alone, and a trial with an exported `strlen` was
  PROVED as it is.
- `examples/own_memset.zig` proves that a `memset` of vector stores sets each byte of a slice of up to
  40 bytes and changes no other byte. One that leaves out the last bytes fails there.

## 69. A second stop of CBMC under Z3 (2026-12-23)

**Ruled** on 2026-12-23. The owner took the proposed answer to question 1: the change goes into the next
bundle that has another reason. The report of question 2 is the owner's to send.

Under Z3, a proof can be NOT DECIDED with this text from CBMC:

```text
sapo: cbmc: --- begin invariant violation report ---
TODO typecast8 struct_tag -> struct_tag
```

It is not the stop of decision 64. `proof_lookup_takes_whole_keys` of `examples/composite.zig` reaches it
when it runs under Z3. This C program does too:

```c
struct one { unsigned char a[4]; };
struct two { unsigned char a[4]; };
static const struct one first = {{ 1, 2, 3, 4 }};
static const struct one second = {{ 5, 2, 7, 8 }};
_Bool nondet_bool(void);
int main(void) {
  const struct one *pointer = nondet_bool() ? &first : &second;
  struct two value = *(const struct two *)pointer;
  __CPROVER_assert(value.a[0] == 1, "the first byte");
}
```

A pointer can point to one of two constants of one struct type, and the code reads it as another struct
type whose members come first in it. Zig's C backend writes such a read for a search among constant
strings, such as `std.mem.startsWith` with a table of names. CBMC writes the read as a cast from
struct to struct. Its SAT path takes the cast member by member. Its path to Z3 has no case for it, and
stops. So the proof has no verdict under Z3, and never a wrong one. Another solver gives a verdict.

CBMC's development version of 2026-12-22 stops too. Two web searches of CBMC's issues found no report
of it. The nearest is https://github.com/diffblue/cbmc/pull/9191, which corrects a cast from bits to a struct.

A trial added the case to CBMC 6.11.0, about 30 lines that take each member by its name, as the SAT path
does. Z3 and MiniSat then gave the same verdicts for four small programs, and the proof above failed as
its `.should_fail` expects, with its input.

The questions:

1. What Sapo does about it. Proposed: the change goes into the next bundle that has another reason, with
   the program above as its check. Until then the guide says that another solver has no such stop. The
   alternatives:
   - A new bundle now. Each user downloads 13 MB to 16 MB again, soon after the last two bundles, for a
     stop that no user reported.
   - Leave it, and wait for a release of CBMC that has the case.
2. Whether to report it to CBMC. Proposed: yes, by the owner, with the program above and the change. A
   session does not post to CBMC's issues. The alternative is no report. Sapo then carries the
   change for as long as it needs CBMC.

## 70. Bit casts of vectors of bools (2026-12-23)

**Ruled** on 2026-12-23. The owner took each proposed answer: the driver writes the cast right, and the
release v0.2.0 waits for it.

Sapo can say PROVED for wrong code when the code casts a vector of bools to an integer. A fast scan does
this often: it compares 16 bytes at once and takes the bits of the result with `@bitCast`.

```zig
const equal: u16 = @bitCast(block == wanted);
if (equal != 0) return at + @ctz(equal);
```

In Zig, bit `i` of `equal` is lane `i`. Zig 0.16's C backend writes `memcpy(&t34, &t33, 2)`. Its vector of
bools holds a byte for each lane, so the cast takes the bytes of the first two lanes, and no other lane.
On 2026-12-23, these verdicts were wrong:

- `mask <= 1` for the mask of 8 free lanes was PROVED. It is false for most values.
- A right scan of up to 40 bytes with the two lines above FAILED.
- The cast back, from an integer to 8 lanes, gave seven lanes with any value.
- A cast of `@Vector(4, u4)` to a `u16` was wrong too. An item of whole bytes, such as `u8`, is right.

The same eight casts were built with LLVM, with Zig's own x86-64 backend and with the C backend. The
first two gave the same values. The program from the C stopped at a bool with the value 8. So the fault is
in Zig's C backend, and Sapo reads its C. One web search found no report of it.

A trial rewrote each such `memcpy` lane by lane. All eight proofs of the trial then had the right verdict,
and the scan above was PROVED in 3.7 s.

The questions:

1. What Sapo does about it. Proposed, and ruled: the driver writes the cast in the C as Zig defines it.
   Bit 0 of the integer is the first bit of lane 0. This is for a cast between an integer or a packed struct of up to
   128 bits and a vector whose items are bools or integers that fill no whole bytes. A cast of such a
   vector that the driver cannot write is NOT DECIDED, and names its line. The alternatives:
   - Each such cast is NOT DECIDED. No verdict is wrong then, but no fast scan has a proof.
   - Leave it, and let the guide say so. A wrong PROVED stays possible.
2. When. Proposed, and ruled: before the release v0.2.0, since the fault gives wrong verdicts. The alternative is a
   release now, with the fault named in its notes, and the fix in the next one.

What the build does:

- `bit_casts.zig` reads the Zig type of each vector and each array from the comment after its struct. A cast
  with a vector whose item does not fill its C type becomes one assignment. Each item of the result is the
  bits of the operand at its place. So `u24` counts too: it fills three bytes, and its C type has four.
- It writes more than the proposal said: an array of bytes and another vector, of any count of bits. An
  integer or a packed struct has 128 bits at most.
- Another type, such as a float, takes a check in place of the cast, `[bit_cast]`. CBMC's failure of it is
  read as "not decided", so the proof is NOT DECIDED unless another check fails.
- The proofs of `examples/bit_cast.zig` compare the casts with shifts of the integer, for bools, `u4`, `i4`,
  `u12`, `u24` and 128 lanes.

What stays wrong:

- A read of a vector of bools through a pointer to an integer. Zig gives the vector a bit for each lane in
  memory, and the C a byte. The guide says to cast the vector.
- A packed struct over a signed integer that does not fill its C type, such as `packed struct(i5)`. The C
  writes the sign into the bits above it after a `@bitCast`, and not when the code gives its fields. So `==` is
  false for two equal values. No vector is needed for it, so it is a fault of its own.

## 71. Vector operations in a loop with an invariant (2026-12-23)

**Ruled** on 2026-12-23. The owner took each proposed answer: "Build it".

A loop with an invariant that holds a `@Vector` operation is NOT DECIDED. The C backend writes the
operation as a loop over its lanes, and CBMC takes no loop without a contract inside one with a contract.
The report then holds `goto-instrument failed:` and no cause.

A trial wrote each lane out as a statement of its own, in the function of the invariant alone. CBMC then
took the loop. An operation in a function that the loop calls, such as `std.simd.firstTrue`, needed no
change. The scan of the trial finds the first zero byte, 16 bytes a step, with an invariant about any
one place. The same scan was also unrolled, with no invariant, as Sapo does today:

| Bytes | With an invariant | Unrolled |
| --- | --- | --- |
| 256 | 18 s, 387 MiB | 1.9 s, 97 MiB |
| 1,024 | 34 s, 546 MiB | 15 s, 603 MiB |
| 2,048 | 83 s, 867 MiB | 100 s, 1,863 MiB |
| 4,096 | 161 s, 1,497 MiB | stops at 4,096 MiB |
| 10,000 | no result in 600 s | not run |

- An invariant is worth its cost from about 2,048 bytes. Below that, the guide should say to unroll.
- Two slips failed at their lines: a step of 17 bytes at `[loop_invariant]`, and a read past the end at
  `[index_out_of_bounds]`.
- A scan with `@bitCast` and `@ctz`, and one with `std.simd.firstTrue`, took 39 s to 49 s for 256 bytes under
  CaDiCaL, and had no result in a minute under MiniSat.
- The runs with an invariant had `--max-field-sensitivity-array-size 0`. CBMC otherwise follows each item
  of a short array apart, and the lanes make many. At 256 bytes, the proof took 26 s without it. An
  unrolled scan got slower with it, from 1.9 s to 5.2 s.

The questions:

1. What Sapo does. Proposed, and ruled: the driver writes the lanes out in a function whose loop has an invariant, and
   in no other function. Decision 53 dropped this for every function, because a loop that is unrolled
   repeats the lanes in each pass. A loop with an invariant is read once. The alternatives:
   - No change, a text that names the line of the vector operation, and a guide that says to unroll the scan
     and give its contract to the parser. A scan then has a proof for up to about 2,048 bytes.
   - Unroll the loops over the lanes with `goto-instrument` first. In the trial of decision 65, that took
     134 s for 64 bytes.
2. The option of CBMC. Proposed, and ruled: Sapo passes it to a proof whose lanes it wrote out, and to no other proof.
   The alternative is an option of a proof, which each such proof must then set.
3. The example. Proposed, and ruled: a scan with `@bitCast` and `@ctz` in a parser of name and value strings, the shape
   of a fast parser of a wire protocol, once decision 70 is built. The alternative is a scan alone.

What the build does:

- `lanes.zig` finds the function of each loop invariant, and writes the body of each loop over lanes there
  once for each lane. It does so after the rewrite, and before the driver makes the contracts. A loop over
  lanes that it cannot read stops the run with a refusal.
- One text of the C serves each proof of a file. So another proof that unrolls the same function reads the
  lanes written out too. It does not take the option of CBMC.
- `examples/vector_invariant.zig` checks the contract of a search with `@bitCast` and `@ctz` from any start.
  It also proves a reader of pairs of strings with the stub of that contract.
- A trial of 13 kinds of vector operations in one loop was PROVED, and it failed with one wrong claim. An
  overflow in one lane failed at the line of the operation.

The trial of the proposal also read each block byte by byte, which cost time. Without that, the scan from the
first byte took:

| Bytes | With an invariant | Unrolled |
| --- | --- | --- |
| 256 | 8.4 s, 331 MiB | 1.9 s, 97 MiB |
| 1,024 | 14 s, 404 MiB | 15 s, 603 MiB |
| 2,048 | 25 s, 617 MiB | 100 s, 1,863 MiB |
| 4,096 | 45 s, 1,027 MiB | stops at 4,096 MiB |
| 10,000 | 157 s, 2,192 MiB | not run |

So an invariant is worth its cost from about 1,024 bytes. For a search from any start, it is worth it at each
length: 1,024 bytes took 54 s under Z3, and the unrolled proof had no result for 128 bytes in 85 s.

A second form gave the whole vector in one assignment. The proof took as long, and the slip of the example
took 5.3 s in place of 7.4 s. That is too little for the second form in the driver.

What stays as it was: CBMC writes a trace for each `sapo.assert` that an input reaches. In a loop with a
contract, a trace is long. A loop with 13 vector operations and 9 asserts passed the driver's limit of 1 GiB,
and the run stopped with `StreamTooLong`. One assert of all nine facts was PROVED.

## 72. The counter of a `for` loop in an invariant (2026-12-23)

**Ruled** on 2026-12-23. The owner took each proposed answer: `sapo.passes`, each `for` loop, and the
invariants of the search beside its contract.

A loop invariant names the values that change in the loop. `.values` names a parameter, or a `var` or a
`const` before the loop. The counter of a `for` loop is none of them. So an invariant cannot say how far
the loop got, and correct code fails:

```zig
fn zeros(bytes: []const u8) usize {
    var count: usize = 0;
    for (bytes) |byte| {
        if (byte == 0) count += 1;
    }
    return count;
}
```

- With `.values = &.{ "index", "count" }`, Sapo stops: `index is no parameter of zeros, and no var or const
  that it declares before the loop`. That is so also when the loop has a capture named `index`.
- With `count <= bytes.len` alone, the proof fails at `[loop_invariant]`, because `count` could be
  `bytes.len` before a pass.
- The author must write the loop again as a `while`. A function of another file, such as one of `std`,
  cannot be written again.

This came from the search for a byte. The owner asked for a check of `std.mem.findScalarPos` from any start for
more than 40 bytes. The function has a loop over vectors, which decision 71 opened, and then a `for` over
the last bytes.

A trial gave `holds` the counter: the count of the passes that the loop finished. It reads 0 before the first
pass and the length after the last one.

| Proof | Result |
| --- | --- |
| `zeros` of up to 4,096 bytes, with `passes <= bytes.len and count <= passes` | PROVED in 1.8 s, 116 MiB |
| `zeros` of up to 512 bytes, unrolled with `.unwind = 513` | no result in 90 s |
| A `for` over two slices and `4..`, one over `0..limit` with a `break`, and one that writes each item | PROVED in 0.9 s to 1.4 s |
| `std.mem.findScalarPos`, any start, up to 128 bytes, an invariant for each loop | PROVED in 471 s, 967 MiB |
| The same with an invariant for the first loop alone | PROVED in 590 s, 1,086 MiB |
| The same for up to 512 bytes, with an invariant for the first loop alone | no result in 600 s |

The runs of the search shared the machine with other proofs. Today the check of that function covers any
start for up to 40 bytes, in 86 s. For 128 bytes it had no result in four minutes.

The questions:

1. How a proof names the counter. Proposed: `sapo.passes` in `.values`, as in
   `.values = &.{ sapo.passes, "count", "bytes" }`. `holds` takes it as a `usize`. The alternatives:
   - The name of the index capture, such as `index`. A loop with no such capture has no name for it. With
     `for (bytes, 4..)`, the capture starts at 4. After the last pass, it has a value that no pass had.
   - The text `"for"`. It is no name of a Zig variable, but a reader cannot tell what it counts.
2. The loops that have one. Proposed: each `for` loop, with any count of slices and ranges. A `while` loop has
   none, and Sapo refuses `sapo.passes` there with a text that says so. The alternative is a counter that Sapo
   adds to each `while` loop, which changes the code under proof.
3. The search for a byte. Proposed: `sapo.std_contracts.find_byte` holds the invariants of both loops beside the
   contract, and the proof that checks the contract names them. The check then covers any start of up to 128
   bytes in place of 40. It takes about 8 minutes, and Sapo's cache keeps the result. A run stops at 600 s, so a
   slower machine needs a longer `.timeout_seconds` of `add_proofs`. Sapo's own examples keep the check of 40
   bytes. The alternatives:
   - No change to `find_byte`. A parser that needs a longer check writes its own search, as
     `examples/vector_invariant.zig` does. That one took 54 s for 1,024 bytes from any start. The search of `std`
     is then not proved for these lengths.
   - A second contract, for calls that start at 0 alone. A parser then calls `findScalar(u8, bytes[at..], 0)`.
     Its check needs no free start, and took 194 s for 1,024 bytes. The stub fails a call with another start.

What was built:

- `sapo.passes` is a name for `.values`. `holds` takes it as a `usize`, and another type is a compile error.
  So is `sapo.passes` in `.modifies`.
- `loops_counter.zig` finds the counter in the C by its three statements, and by the lack of a debug name.
  A `while` loop with no safety checks can have the same statements, but its `var` has a debug name.
- `sapo.std_contracts.find_byte.loop_invariants` holds the two invariants, for `.loop_invariants` of the proof
  that calls `find_byte.check`.
- `examples/for_invariant.zig` proves each write of a function that writes two quotes for each one. A text of
  up to 1,024 bytes took 9 s, and one of up to 4,096 bytes 25 s.
- `examples/std_contracts.zig` checks the search from any start of 40 bytes with the two invariants.

The invariants of the search do not give what question 3 said. The run of 471 s at 128 bytes does not repeat:
each later run had no result in 600 s. They do make the check of shorter slices faster, under CaDiCaL. These
runs check any start:

| Slice | With the invariants, CaDiCaL | With the invariants, Z3 | Without them, CaDiCaL |
| --- | --- | --- | --- |
| 40 bytes | 66 s, 1,488 MiB | 81 s, 1,100 MiB | 86 s |
| 64 bytes | 72 s, 1,519 MiB | 233 s, 987 MiB | 223 s, 2,981 MiB |
| 96 bytes | 249 s, 1,568 MiB | not run | not run |
| 128 bytes | no result in 600 s | no result in 600 s | no result in 240 s |

The runs of 40 bytes hold a `sapo.cover`. At 128 bytes, Z3 also had no result with an invariant for the first
loop alone, with a `.decreases` for the last loop, or with the fact that at most 8 bytes are left for it.

A `sapo.cover` that an input satisfies makes CBMC call the solver once more, so leave it out of a long check.

## 73. A field of a `var` in `.modifies` (2026-12-24)

**Ruled** on 2026-12-24. The owner took both proposed answers: a path in `.modifies`, and fields of structs alone.

A zero-copy parser keeps the message and its position in one struct, as an iterator:

```zig
const Records = struct {
    payload: []const u8,
    at: usize = 0,
};
```

A loop that calls `records.next()` may write each field of `records`, since `next` takes a pointer to it. So
CBMC gives the whole struct any value before the pass that it checks. The slice then points to any memory. An
invariant can state that `records.payload.ptr == payload.ptr`. CBMC does not take that as the memory that the
slice points to, so each read of the slice gives any byte. Correct code then fails.

The example of a second walk showed this. With the payload in `Records`, the proof FAILED. With the payload as a
parameter of `next`, it was PROVED. So a user must change the code under proof today.

A trial let `.modifies` name a field, as `.modifies = &.{"records.at"}`. The loop then may write that field and
no other field of `records`. CBMC keeps the rest, and checks each write of the loop:

| Proof, with the payload in `Records` | Result |
| --- | --- |
| Up to 16 bytes, today | FAILED, although the code is right |
| Up to 16 bytes, with the field | PROVED in 5 s, 284 MiB |
| Up to 64 bytes, with the field | PROVED in 13 s, 566 MiB |
| Up to 256 bytes, with the field | PROVED in 251 s beside other runs, 2,059 MiB |
| Up to 16 bytes, and `next` also writes `payload` | FAILED at `[modifies]` in 5 s |

The invariant is shorter too, since it need not state that the payload stays the same.

The questions:

1. How a proof says it. Proposed: a path of fields in `.modifies`, such as `"records.at"` or
   `"parser.records.at"`. A path names fields that the loop may write. The loop may write no other field of
   that `var`. A `var` with no path in `.modifies` works as it does today. The alternatives:
   - A new option, `.keeps = &.{"records.payload"}`, that names the fields that stay. It is as safe, since CBMC
     checks each write. But `.modifies` already says what a loop writes, and two options would say one thing.
   - The driver finds the fields that the loop and its callees write. The author writes nothing. The driver
     must then follow each pointer through each call in the C. Where it cannot, correct code still fails, and
     the author does not see why.
   - No change. The guide tells the user to keep the slice apart from the state.
2. Which paths. Proposed: fields of structs, by the names of the Zig code. An item of an array, a field of an
   optional and a field behind a pointer are refused with a clear message. The alternative is each place that Zig
   can write, which needs the driver to read each of these shapes in the C.

What was built:

- `.modifies` takes a path such as `records.at`. `invariants_assigns.zig` follows it through the C types, and names
  the field in the assigns clause in place of the whole local.
- CBMC checks each write. A trial wrote another field in five ways: in the body of the loop, to the whole `var`,
  through a pointer, on the last pass, and in a function that the loop calls. Each one failed as `[modifies]`.
- A path through a pointer, an optional, a slice, an array or a union stops Sapo with a message that names the
  part. So does a path of a parameter or a `const`, and a field that the C does not hold.
- A loop inside the loop needs the same paths. Without them, the proof fails as `[modifies]`.
- The reader of C types lost a field whose name is a word of C, such as `register`, since Zig writes it as
  `zig_e_register`. It now keeps it.
- `examples/second_walk.zig` keeps its payload in the iterator.

## 74. A false PROVED from a pointer that moves on one of two paths (2026-12-24)

**Ruled** on 2026-12-24. The owner took each proposed answer: both changes, the driver's change on `main` first, a
new bundle after it, and v0.2.1 as soon as the driver's change is on `main`.

Sapo can report PROVED for a property that is false. A trial of proofs for a writer of messages found it, as a
failure of correct code.

```zig
fn skip(rest: *[]u8) error{NoSpace}!void {
    if (rest.len < 4) return error.NoSpace;
    rest.* = rest.*[4..];
}

pub fn proof_wrong_byte_4_is_not_written() void {
    var buffer: [8]u8 = @splat(0);
    var rest: []u8 = buffer[0..sapo.any(u3)];
    skip(&rest) catch return;
    if (rest.len == 0) return;
    rest[0] = 1;
    sapo.assert(buffer[4] == 0, "byte 4 is not written"); // PROVED, and it is false
}
```

The same proof with `buffer[4] == 1` fails, and it is true. v0.1.0 and v0.2.0 give both wrong verdicts too. Code of this
shape is usual in a parser and in a writer: a function moves a slice, or returns an error and leaves it.

The cause has two parts:

- Zig's C backend moves each pointer through an integer: `t8 = (uint8_t *)(((uintptr_t)t8) + (4ul*sizeof(uint8_t)));`.
- CBMC keeps the objects that a pointer can point to, each with an offset. Where two paths meet, one path can give
  `buffer` at offset 0, and the other `buffer` at an offset that CBMC does not know. For a pointer that comes from
  an integer, `value_sett::get_value_set_rec` adds the second entry with the `insert` of a map. An `insert` changes
  no entry that is there. So offset 0 stays, and a write through the pointer changes no byte of `buffer[4..]`. A
  read through it gives any value, so correct code can fail.

The unpatched CBMC 6.11.0 has the fault, and its development version of 2026-12-22 holds the same line. Two web
searches found no report of it.

Two trials corrected it:

- **The driver.** Sapo writes the move as arithmetic of a pointer to bytes:
  `t8 = (uint8_t *)(((uint8_t *)t8) + (4ul*sizeof(uint8_t)));`. About 10,700 moves in the C of the examples have this
  one form. CBMC then knows the offset too.
- **CBMC.** `make_union(dest, tmp);` replaces the `insert`. It is one line.

| proof | the right result | today | the driver | CBMC |
|---|---|---|---|---|
| the proof above | FAILED | PROVED | FAILED | FAILED |
| the same with `buffer[4] == 1` | PROVED | FAILED | PROVED | PROVED |
| a move with `@intFromPtr` and `@ptrFromInt` in the program itself | FAILED | PROVED | PROVED | FAILED |
| a value of up to 64 bytes, written and read back | PROVED | FAILED | PROVED, 3 s, 179 MiB | PROVED, 20 s, 1,445 MiB |

With the driver's change, each example gives the verdict that it gave before, on x86-64 Linux. So it does with
both changes.

The questions:

1. What Sapo does. Proposed: both. The change to CBMC covers each program. The driver's change covers the moves of
   Zig's own C for a `cbmc` on PATH too, and makes proofs faster. The alternatives:
   - The change to CBMC alone. A user whose own `cbmc` is on PATH then keeps the false PROVED.
   - The driver alone. A program that moves a pointer through an integer itself keeps the false PROVED.
   - `--no-propagation` for each proof. It gives the right verdicts, and needs no new C. But CBMC then counts no loop
     itself: a loop of four passes ran without end until the proof had an `.unwind`.
2. The order. Proposed: the driver's change first, since it needs no bundle and corrects the usual case at once. The
   new bundle follows as `cbmc-6.11.0-sapo3-kissat-4.0.4-z3-5.5.0`. It also takes the change of decision 69, which
   waits for a bundle with another reason.
3. The checks. Proposed: the two proofs above become an example with one proof that passes and one with `.should_fail`.
   `tools/bundle_check` gets the proof with `@ptrFromInt`, which fails under each older bundle.
4. The releases. Proposed: a release v0.2.1 as soon as the driver's change is on `main`. Its notes say that v0.1.0
   and v0.2.0 can give a false PROVED, and show the code above. Each user should then run each proof again. The
   alternative waits for the bundle, so that one release holds both.
5. The report to CBMC. Proposed: the owner sends it, with a C program of 18 lines and the one-line change. A session
   does not post to CBMC's issues.

What was built in the driver:

- `pointer_move.zig` rewrites each statement of the form above, with `+` and with `-`.
- `examples/pointer_moves.zig` holds the write that CBMC lost, the slip that passed, and a pointer that moves back.
- The guide names the case that the driver cannot rewrite, a pointer that the code itself makes from an integer.

What was built for the bundle:

- `tools/cbmc_moved_pointer.patch` holds the change above, and `tools/cbmc_struct_cast.patch` that of decision 69.
- `check_moved_pointer` and `check_struct_cast` of `tools/cbmc_bundle.sh` give CBMC a claim that is true and one
  that is false. CBMC must prove the first and refute the second. The bundle before fails both checks.
- `build.zig.zon` pins the two Linux bundles. A person builds the bundle for arm64 macOS on a Mac (decision 23).
  Until `build.zig.zon` pins that one, a Mac takes the bundle before.
- `tools/bundle_check` writes through a pointer that `next_frame` made from an integer. It proves the true claim
  and refutes the false one. The bundle before gives both the wrong verdict.

## 75. CBMC ends with the driver that started it (2026-12-26)

**Ruled** on 2026-12-26. The owner took each proposed answer.

The driver stops CBMC at a limit of time or memory (decisions 11 and 19). When the driver itself is stopped, no
program watches CBMC any more. On 2026-12-26, two CBMC runs whose driver had been stopped ran for 2,370 s, and used
two of the machine's 4 CPUs. They had no limit of time or memory left. The driver's lock on its memory slots ends with it
too, so the next run counts that memory as free.

A trial on x86-64 Linux ran `zig build verify` with one long proof, sent a signal, and looked 3 s later:

| The signal | What still ran |
| --- | --- |
| SIGTERM to the process group, as `timeout` sends it and as Ctrl-C sends SIGINT | nothing |
| SIGTERM to `sapo` alone | CBMC |
| SIGKILL to `sapo` alone | CBMC |
| SIGTERM to the build runner alone | `sapo` and CBMC |
| SIGTERM to `zig` alone | the build runner, `sapo` and CBMC |

An editor, a CI job or an agent often stops `zig` alone. The driver then goes on with each proof that is left, for
up to 600 s each.

Linux can send a process a signal when its parent ends (`prctl` with `PR_SET_PDEATHSIG`). Zig's
`std.process.spawn` has no option for it. In a second trial, a small program asked for SIGTERM and then became CBMC
with an exec. Its parent then got SIGKILL:

| The run | After 1.5 s, without the request | With the request |
| --- | --- | --- |
| CBMC with MiniSat | CBMC ran | nothing ran |
| CBMC with Kissat | CBMC and Kissat ran | nothing ran |

CBMC passes SIGTERM on to the solver that it started, so Kissat ended too. The kernel sends the signal when the
thread that started the process ends, not the process alone. The driver starts and waits for CBMC in one function,
`cbmc_process.run`, so that thread lives as long as CBMC. macOS has no such request.

The questions:

1. How CBMC ends when the driver ends. Proposed: the request to the kernel on Linux, and a signal handler on macOS.
   - On Linux, the driver starts itself with a first argument of its own, such as `sapo under <pid> cbmc ...`. That
     process makes the request, checks that its parent is still `<pid>`, and becomes CBMC. It keeps its process id,
     so the limits work as before.
   - On macOS, the driver catches SIGTERM, SIGINT and SIGHUP, and stops its runs as it does at a limit. A driver
     that gets SIGKILL there still leaves CBMC. The guide says so.

   The alternatives:
   - The signal handler on both systems. It is one way for both, but SIGKILL leaves CBMC on Linux too.
   - A second program that watches the driver, on both systems. It stops the runs after SIGKILL on macOS too. But it
     is one process more for each run, it must know each run that starts and ends, and it can itself be stopped.
   - `ulimit -t` for CBMC. It limits a CBMC that is left, but does not stop it.
2. What the driver does when `zig build` ends. Proposed: it stops too, and saves no verdict of a run that it stopped.
   The build passes the driver a flag. With the flag, the driver reads at each slice of 100 ms whether its parent,
   and the parent of that one, are still the same. So it sees that `zig` or the build runner ended, on both systems.
   A driver that a person starts by hand has no flag and does not look. The alternative leaves the driver as it is: it
   ends by itself, but only after each proof that is left.
3. The checks. Proposed: unit tests start a process that sleeps, through the driver's own start, and stop its
   parent with SIGKILL on Linux and with SIGTERM on macOS. One test more ends the parent's parent. Each test must fail
   without the change.

What was built, on 2026-12-26:

- `under.zig` holds the start, `running.zig` the programs that a signal stops, and `parents.zig` the watch of the
  build. Each program that the driver starts goes through them, so the compiles of `sapo refusals` end too.
- The tests of `under_test.zig` start the driver of the build with a CBMC that sleeps, and stop the driver, the build
  runner or `zig`. 14 of 14 planted bugs failed a test.
- `tools/bundle_check.sh` ends the `zig` of a real build with SIGKILL, and its CBMC must end. No unit test reads the
  flag that the build passes, so this check guards it: it failed without the flag.
- The first trial ran again on x86-64 Linux, with SIGKILL to `zig` as a sixth case. Nothing ran 3 s after each signal.
- Nobody ran the change on macOS yet. The driver and its tests compile for arm64 macOS. On Linux, the tests of the
  signals also passed with the handler of macOS in place of the request to the kernel, and failed with neither.

One case was left. When `zig` ends, Zig's build runner goes on, and starts the steps that waited. A driver that
starts then sees the parents that it has, and no change. In a trial with `-j1` and two steps of `add_proofs`, the first
driver stopped, and the second one ran. The build cannot tell the driver the process id of `zig`: each argument
and each variable of a step is part of the name of its output directory, so each build would leave a directory.

**Amended** on 2026-12-26: the build runner ends too. The owner took the proposed answer.

- Each run of proofs depends on a step of `build/parent_watch.zig`. The step starts one thread in the build runner,
  which reads its parent each 100 ms, and ends the build runner when `zig` ended. The drivers then end as above.
- The step runs only in a build that proves. It ends the other steps of that build too, whose `zig` is gone.
- The alternative was a file that holds the process id of `zig`, which each driver reads. The drivers would end, but
  the build runner would go on with the steps that do not prove. Under `--watch` it would never end.
- `tools/bundle_check.sh` ends the `zig` of a build with `--watch`, and the build runner must end. It failed without the
  step.
- On Windows, which has no parent to read, the step does nothing.
