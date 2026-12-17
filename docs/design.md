# sapo design

## 1. What a run does

1. The build compiles the proof file to C with Zig's C backend, for `x86_64-freestanding-none` in
   Debug (decision 7). The root of that build is `src/root.zig`, and the proof file is its module
   `proofs`.
2. The driver reads the manifest of the proofs from the C (§2).
3. The driver indexes the `.zig` files of each module root, and of Zig's `std`, to find the Zig
   function of each C function (§4).
4. The driver rewrites the C: a property at each check call (§5), C in place of each `asm` (§6),
   and a `#line` before each line of a function it found (§4). It writes the result to
   `proofs.sapo.c`.
5. For each proof, the driver runs CBMC on that file from the proof's entry point, `sapo_<name>`,
   and reads CBMC's JSON (§7).
6. The driver writes one verdict for each proof, and the failed properties at their Zig lines.

## 2. The proof build

- A proof is a public function `proof_<name>` of the proof file, of type `fn () void`. A public
  constant `proof_<name>_options` of type `sapo.Options` beside it sets its options (decision 2).
- When the proof file declares `pub const proofs`, a struct, the proofs are its functions in
  place of the file's. They can call the file's private functions (decision 18).
- `src/root.zig` sets `sapo.panic` as the panic handler of the build. Each safety check then calls
  one function of that handler, which the driver finds by name.
- `src/root.zig` exports a manifest, `sapo_manifest`: one line for each proof, as `<name>
  unwind=<n|null> should_fail=<true|false> solver=<name|null> stubs=<n> namespace=<proofs|>`.
  `sapo.manifest` writes it at compile time. `namespace` is empty for a proof of the file itself.
- `src/root.zig` exports each proof as a C function `sapo_<name>`, so the C keeps it and CBMC can
  start there.
- `sapo.any(T)` calls the externs `sapo_nondet_<type>`. The driver adds a body for each to the C:
  it returns an uninitialized local, which CBMC takes as any value.
- `sapo.assert` and `sapo.cover` call an extern whose name holds the message in hexadecimal
  (decision 8). The driver writes the property in place of the call, with the message as its
  description. The clauses of a contract do the same with their own prefixes (§9).
- `src/root.zig` exports a pointer to each function of each stub of each proof, as
  `sapo_stub_original_<proof>_<index>` and `sapo_stub_replacement_<proof>_<index>` (§9).

## 3. The C that Zig 0.16.0 writes

The driver reads these facts from the text of the C. They hold for Zig 0.16.0, and a test pins
each one. A Zig update must check each fact again.

- A function's C name is its fully qualified name, cut to 100 bytes, then `__` and a number. In
  the name, a letter, a digit and `_` stay; `.` and a space become `_`; each other byte becomes
  `_` and two hexadecimal digits. A name that starts with a digit takes a `_` in front.
- A fully qualified name starts with the path of the file relative to its module's root, with no
  extension and with `.` for `/`, and has no module name: `harness.midpoint`, `debug.assert`.
- A function's definition starts at column 0, ends with `) {`, and ends with a line `}` alone.
- A comment `/* file:<line>:<column> */` comes before the statements of a Zig line. The line
  counts from the line of the function's `fn` keyword, which is line 1. The column counts from 1
  and is the start of a token.
- A comment `/* inline:<name> */` starts the body of an inline call. No comment ends it.
- A block that ends normally ends with a label `zig_block_<n>:;`, and a `break` to it is
  `goto zig_block_<n>;`. The numbers count up in the order the blocks start, in each function.
  Each block, each inline call, and each arithmetic operation with a safety check takes a number.
- A safety check calls a function of the panic handler: `sapo_panic_<function>__<n>(...)`.
- `std.debug.assert(x)` is the call `debug_assert__<n>(t);`.
- An exported function has a `#define <C name> <export name>`.
- An exported pointer to a function is `void const *const <C name> = ((void const *)&<function's C
  name>);`, after a `#define <C name> <export name>`.
- One declaration that two exports name has one `#define`, for the first. The second is
  `zig_extern ... <name> zig_export("<first>", "<name>");`, so the proof root gives each stub a
  declaration of its own.
- The exported manifest is `struct arr_<...> const <C name> = {"<text>"};`.
- A string literal is a line `static <type> __anon_<n> = {"<text>"};`.
- An extern keeps its Zig name. An extern whose name starts with `__` takes the prefix `zig_e_`
  and an asm label that CBMC does not follow, so sapo's externs do not start with `__`.
- A vector is a struct with one field, `array`, so one vector assigns to another in C.
- An `asm` is one line: `__asm`, ` volatile` when it is volatile, then `(<template>: <outputs>:
  <inputs>: <clobbers>);`, where the statement can end after any section.
- An integer type whose width is not a power of two, such as `u7`, cannot cross an extern call.

## 4. From a C line to a Zig line

- `locate.zig` maps a C function name to a Zig function. It splits the name into a file prefix and
  a declaration path, tries the longest file prefix first, and walks the declarations of that file
  with `std.zig.Ast`. It knows the files of each module root and of `std`.
- `lines.zig` holds the position of each statement. A `/* file:L:C */` comment sets the line, from
  the function's `fn` line, and the column.
- An inline call pushes a frame for the inline function. The frame takes the next block number
  that the function's C has not named. It ends at its own label or at a smaller one.
- A statement whose line or column cannot be in the inline function also ends its frame. Its line
  is outside the function's lines, or no token of the function starts at its column.
- The frames of `sapo.*` functions keep the position of their call. A failed `sapo.assert` then
  points at the proof's line and not at `src/sapo.zig`.
- The driver writes `#line <n> "<path>"` before each line of a function it mapped, and gives the C
  its own lines again after the function's `}`.

The map can be wrong in one case. A block that the C never names by a `goto` can take the number
that the driver gives an inline frame. The frame then ends late, and a check after the inline call
shows the inline function's line. Each check keeps its own property; only its position is wrong.

## 5. Properties

- Each check call becomes a property in place: `__CPROVER_assert(0, "<check>|<column>|<message>");`
  then `__CPROVER_assume(0);` (decision 4). The assume stops the path, as the panic stops the
  program.
- A `debug_assert` call and a `sapo.assert` call assert their condition, then assume it.
- A contract's `requires` in its stub, and its `ensures` in its `check`, assert their condition the
  same way, with the check names `requires` and `ensures` (§9).
- A `sapo.cover` call asserts that its condition never holds. CBMC then reports FAILURE when the
  condition can hold, which the report shows as SATISFIED.
- The description of a property is `<check>|<column>|<message>`. The report reads the check name
  and the column from it, and the line from CBMC, which reads it from the `#line`.

## 6. Inline assembly

CBMC runs no assembly: it gives each output of an `asm` any value, and says nothing (decision 9).

- An empty template whose outputs are each tied to an input is a barrier. The driver writes a copy
  from each input to its output in its place.
- An empty template with no outputs changes no value, and stays.
- Each other `asm` becomes a failed property, `[assembly] inline assembly that sapo cannot model`.
  A proof that reaches it fails, and names its line.

## 7. CBMC

- The driver runs `cbmc <file> -I <zig lib> --function sapo_<name> --arch x86_64 --os linux
  --json-ui --trace --drop-unused-functions --object-bits 16 --sat-solver <solver>`. The solver
  is the proof's `.solver`, else `--solver`, else MiniSat (decision 13).
- The driver runs up to `--jobs` CBMC processes at once, the number of CPUs by default, and
  writes the report in the order of the proof file (decision 12).
- A proof with `.unwind = n` adds `--unwind n --unwinding-assertions`. An unwinding assertion that
  fails reports `[unwind]` at the loop's line.
- A proof with no `.unwind` lets CBMC unroll each loop until its condition is false. A loop whose
  bound depends on an input then never ends. The driver stops CBMC after `--timeout` seconds,
  600 by default, and the verdict is NOT DECIDED (decision 11).
- Each run of CBMC may hold the proof's `.memory_mib`, else `--memory`, else 4096 MiB. The runs
  that go on hold at most `--memory-total` at once, half of the machine's memory by default
  (decision 19).
- Before a run starts, `memory_slots.zig` locks one slot file for each GiB of its limit, in a
  directory of Zig's global cache that every driver of the user shares (decision 20). So the
  total holds for the runs of all drivers together.
- `cbmc_process.zig` waits for CBMC's output in slices of 100 ms. After each slice, `memory.zig`
  reads the run's memory, and the driver adds the output it holds from the run. A run past its
  limit stops, and the verdict is NOT DECIDED. Each result line gives the run's peak in MiB.
- `--drop-unused-functions` removes the functions that the proof cannot call, so their properties
  are not in the report.
- The driver reads CBMC's JSON with stdx's json decoder, into a tree of values with no recursion
  (decision 17). A report that the decoder refuses, or that CBMC cut short, gives no verdict.
- The driver reads each property's status and its trace. The inputs are the return values of the
  `sapo_nondet_` functions in the trace, at the Zig line of their call. The report joins the
  inputs of one type from one line, as `sapo.any([32]u8)` gives, into one line.
- CBMC writes some integers as the C expression that gave them, as
  `sizeof(struct arr_10_u8_1286) /*10ul*/`. So the report writes an unsigned input as the decimal
  of its bits, which are exact.
- A proof's verdict is PROVED when each property holds, and FAILED when one fails. A proof with
  `should_fail` expects FAILED. A cover takes no part in the verdict.

## 8. Replay

A failed proof's report ends with a Zig `test` that calls `sapo.replay` (decision 14). The test
gives the proof the values that CBMC chose, and the proof runs natively under `zig test`.

- The driver reads each return value of a `sapo_nondet_` function in the failure's trace, in
  order. Each one fits in a `u64`: the prelude gives `bool`, `u8`, `u16`, `u32` and `u64`.
- `sapo.any` asks the replay in place of CBMC when the build's root has no `sapo_proof_root`, which
  sapo's proof root declares. `any` of a type wider than 64 bits takes two or more values, as it
  takes two or more calls from CBMC.
- In a replay, `assume` and `assert` panic when their condition is false, and `cover` does
  nothing. A replay that takes more values than it holds panics, and so does a proof that ends.
- The driver writes one replay for each proof that fails, against `should_fail` alone, and only
  for a Zig safety check, an assert or a contract's `ensures`. CBMC's own checks, such as a
  pointer check or an unwinding assertion, are not in the native code. Inline assembly runs there
  as the CPU runs it.
- `add_replays` builds the proof file's tests for the host in Debug and runs them.

## 9. Stubs and contracts

A stub makes one proof call a function in place of another, and a contract gives a function a stub
that a proof has checked (decision 15).

- `sapo.stub(original, replacement)` and a contract's `stub` give a `sapo.Stub`. A proof lists its
  stubs in `.stubs`, and the manifest counts them.
- The driver reads the C names of the two functions of each stub from the pointers that the proof
  root exports. A stub that the C does not hold stops the run with exit status 2.
- The rewrite adds three lines after the first line of each stubbed function: `#ifdef
  SAPO_STUB_<C name>`, a call to that macro with each parameter, and `#endif`. A `#line` gives the
  call the function's line, so a call trail through a stub names the function.
- The driver passes CBMC `-D SAPO_STUB_<C name>=<replacement's C name>` for each stub of the proof.
  The other proofs run the function's own body.
- A contract's `check` assumes `requires`, calls the function, and asserts `ensures` as the check
  `ensures`. Its stub asserts `requires` as the check `requires`, gives any value to each value
  that a mutable pointer or slice argument reaches, gives any result, and assumes `ensures`.
- The report puts a failed `requires` or `ensures` at the first call on the trail outside the file
  of the clause. A proof with stubs prints no replay, since a native test cannot apply them.
- `sapo.Contract` and the proof file refuse at compile time: a spec with no clause, a public
  declaration other than `requires` and `ensures`, two stubs of one function in one proof, the
  stub of a contract that no proof of the file checks, and a function that is generic, inline or
  has more than 8 parameters.

## 10. What sapo does not check

- Code under `@setRuntimeSafety(false)`: Zig writes no check there, so there is no property.
- The paths that a module takes on a target other than x86-64.
- Inline assembly other than a barrier: a proof that reaches it fails (§6).
- More loop passes than `.unwind` allows: the unwinding assertion fails instead.
- Threads, and a proof with an argument.
- What a stubbed function writes other than the values that its mutable pointer and slice
  arguments reach. A stub cannot write a global or a value behind a pointer inside an argument,
  so a contract stub of a function that writes there is not sound (§9).
- A recursive function under a contract: its check runs the function's own recursive calls, which
  need a bound for each loop and each recursion.
