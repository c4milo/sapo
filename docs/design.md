# Sapo design

## 1. What a run does

1. For each import of `.private_imports`, the build copies the folder of the module's root file,
   and runs `sapo open` on the copy (§2, decision 51).
2. The build runs `sapo shapes`, which reads the source of the module of each automatic set and
   writes the shapes of its generic functions as a Zig file (§2, decision 34).
3. The build runs `sapo refusals`. It compiles each instance of each generic function on its own,
   and writes each one that Zig refuses to a Zig file (§2, decision 35).
4. The build compiles the proof file to C with Zig's C backend, for `x86_64-freestanding-none` in
   Debug, or for `aarch64-freestanding-none` when `.architecture` names it (decision 7). The root of that build is `src/root.zig`, and the proof file is its module
   `proofs`.
   The build also compiles the proof file to LLVM IR, with the same root for the same target, in
   Debug. The IR holds safety checks that the C leaves out (§5, decision 63). This compile reads the
   Zig library that `sapo zig-lib` writes: links to Zig's own, and a `std/builtin.zig` in which the
   LLVM backend has the C backend's name. So code that branches on `builtin.zig_backend` takes one
   branch in both compiles.
5. When `zig build` takes arguments after `--`, the build runs `sapo names` once, on the C of each
   proof file. It stops the build when a part matches no proof (§2, decisions 37 and 54).
6. The driver reads the manifest of the proofs from the C (§2). With `--name=<part>`, it keeps
   only the proofs whose names hold a part. When it keeps none, it writes so and runs no CBMC.
7. The driver indexes the `.zig` files under the directory of each module's root, and of Zig's
   `std`, to find the Zig function of each C function (§4). `add_proofs` gives it the root of each
   module of the proof file's graph, less the tables that Sapo's module imports (decision 50).
   It reads a link to a `.zig` file as that file, and enters no linked folder.
8. The driver rewrites the C: a property at each check call and at each check that only the LLVM IR
   holds, a comparison of addresses at each order of two pointers (§5), arithmetic of pointers at each
   move of a pointer (§5), C in place of each `asm` (§6), and a `#line` before each line of a function it found (§4). It writes the result to
   `proofs.sapo.c`.
9. For each proof, the driver runs `zig cc -E` on that file, then CBMC on the result from the
   proof's entry point, `sapo_<name>`, and reads CBMC's JSON (§7). A proof with loop invariants
   first goes through CBMC's `goto-cc` and `goto-instrument` (§10). With `--cache=<dir>`, the
   driver first reads the result of the last step in that directory, and runs the step only when
   the directory holds none (§7, decision 36).
10. The driver writes one verdict for each proof, and the failed properties at their Zig lines.

## 2. The proof build

- A proof is a public function `proof_<name>` of the proof file, of type `fn () void`. A public
  constant `proof_<name>_options` of type `sapo.Options` beside it sets its options (decision 2).
- When the proof file declares `pub const proofs`, a struct, the proofs are its functions in
  place of the file's. They can call the file's private functions (decision 18).
- `add_proofs` and `add_replays` build each module of `.imports`, and each module that it imports,
  from a copy with no target and no mode (`build/imports.zig`, decision 48). Zig 0.16.0 gives a
  module that names them its own `-target` and `-O`, and its `builtin` then gives them inside the
  proofs' compile. A copy takes the target and the mode of the module that imports it. Sapo's own
  module stays itself, since its tables are outputs of steps that read the module graph.
- A copy of a module of `.private_imports` takes the root file of an opened copy of its folder
  (`build/open.zig`, decision 51). The build first copies the folder with a `WriteFile` step, whose
  output path changes with the contents, then runs `sapo open` on that copy. A run step hashes a
  folder argument by its path alone, so the step would not run again when a file changes. `sapo
  open` appends an accessor, `sapo_private_declaration`, to each `.zig` file of the folder, and an
  index, `sapo_private_files` and `sapo_private`, to the root file. Code at the end of a file can
  read the file's private declarations, and `@hasDecl` sees them only from inside their file. So
  each accessor walks a path through the containers of its own file. `sapo.private` calls the
  index, which gives the struct whose `sapo_private_value` is the declaration. The driver and the shapes step
  get the module's own root, so each line of a report names the module's own file.
- `src/root.zig` sets `sapo.panic` as the panic handler of the build. Each safety check then calls
  one function of that handler, which the driver finds by name.
- `src/root.zig` exports a manifest, `sapo_manifest`: one line for each proof, as `<name>
  unwind=<n|null> should_fail=<true|false> reach_checks=<true|false> paths=<true|false>
  solver=<name|null> memory_mib=<n|null> object_bits=<n|null> stubs=<n>
  stub_paths=<index>:<path>,... invariants=<loop>/<values>/<modifies>;... contract=<n|n:<path>|null>
  namespace=<proofs|>`. `stub_paths` gives the index and the path of each stub of a private
  function (§9, decision 49). `contract` gives the count of the places of the contract that the
  proof checks (§9), also for an automatic proof (decision 39), and the path of a contract that has
  one (decision 65). `reach_checks` is the option of
  decision 38, and `paths` the option of decision 55.
  `sapo.manifest` writes it at compile time. `namespace` is empty for a proof of the file itself.
- Each function of `src/sapo_proofs.zig` that reads the proofs of the file sets Zig's quota of
  comptime branches. The quota grows with the public declarations of the file and of its
  `proofs`, and with the stubs of its proofs. Zig's default quota of 1000 stopped a file of 56
  proofs. `build/many_proofs.zig` holds the quota to a file of 550 proofs, one of 1000 stubs, and one of
  600 public declarations.
- `src/root.zig` exports each proof as a C function `sapo_<name>`, so the C keeps it and CBMC can
  start there.
- `sapo.any(T)` calls the externs `sapo_nondet_<type>`. The driver adds a body for each to the C:
  it returns an uninitialized local, which CBMC takes as any value.
- CBMC gives a `bool` local that the code never sets any byte, and not only 0 and 1. The C backend
  copies that byte where a `bool` becomes a bit of a packed struct, so 2 gave the bit 0 for a
  `bool` that was true. So `sapo_nondet_bool` takes the low bit of any byte.
- A float takes its bits from `sapo_nondet_f16`, `sapo_nondet_f32`, `sapo_nondet_f64` or
  `sapo_nondet_f128`, each of which returns an unsigned integer. An `f128` calls its function twice,
  for the high 64 bits and then the low ones. So the trace names the type of a float input, and the
  replay reads its bits as it reads those of an integer (decision 43).
- An integer type other than `u8`, `u16`, `u32` and `u64` takes its bits from a function named for
  its signedness and its width, as `sapo_nondet_i32` or `sapo_nondet_u7`. The function returns the
  unsigned storage of the width: 8, 16, 32 or 64 bits. An integer of more than 64 bits calls its
  function once for each 64 bits, the high bits first. `usize` takes the name `u64`, and `c_int`
  the name `i32`, on x86-64 and aarch64. The library declares each function with `@extern`, and the
  driver gives a body to each declaration that the prelude does not define (decision 44).
- `sapo.any(T)` of a struct, an enum or a union that declares `pub fn sapo_any() T` calls it. It
  assumes `sapo_invariant` of each value of such a type that declares it (decision 32).
- `sapo.any` of a struct, an array, a vector, an optional, an error union, an enum, a union or a
  type that declares `sapo_any`, and each slice function of Sapo, mark the value's shape in the
  trace (decision 46). A mark is a call of an extern that takes nothing and gives nothing:
  `sapo_input_<kind>_<type>` before the value, `sapo_input_field_<name>` before each field of a
  struct, `sapo_input_name_<name>` for the name of an enum's tag or of an error, and
  `sapo_input_end` after the value. The type's name and each name are in hexadecimal. The driver
  gives each mark an empty body. The makers and the marks are in `src/sapo_composite.zig`.
- `sapo.any_new_slice` calls the extern `sapo_new_memory`. The driver gives it the body
  `__CPROVER_allocate(len, 0)`. CBMC's `malloc` records an object that the check of leaks can
  report, and `__CPROVER_allocate` records none.
- The driver also adds a body for each builtin of an address that CBMC lacks (§3). Each address
  is 0, as zig.h writes for a C compiler without the builtins (decision 27).
- The driver also adds a body for each conversion of compiler-rt that zig.h calls (§3). Each body
  is the C cast of its argument to the type of its result (decision 42, `rewrite_floats.zig`).
  CBMC computes the cast as IEEE 754 does. A body is under the guards of zig.h for its types,
  `zig_has_f<bits>` and `zig_has_int128`.
- The driver also adds a body for `tan`, `tanf` and `tanl`, which CBMC lacks (§7). It gives NaN
  for NaN and the infinities, 0 for 0, and a finite value for each other input (decision 42).
- The driver also adds a body for `fmodf`, `fmod`, `fmodq` and `__fmodh`, which `@rem` of a float
  calls (§3, §7). Each one takes the remainder of the two significands as integers, so it is exact,
  as IEEE 754 states. `__fmodh` takes the remainder of its values as `f32` values (decision 45,
  `rewrite_remainder.zig`).
- `sapo.any` refuses an 80-bit float at compile time, and an automatic set makes no argument of
  one (§7, decision 42).
- `sapo.allocator` calls the externs `sapo_malloc`, `sapo_free` and `sapo_object_size`. The
  driver adds a body for each: CBMC's `malloc`, its `free`, and `__CPROVER_OBJECT_SIZE`. CBMC's
  `malloc` can return null, and the body assumes that it does not. Each allocation fails when
  `sapo.any(bool)` is true. `resize` and `remap` refuse, and `free` asserts that its length is the
  size of the object (decision 26).
- `sapo.assert` and `sapo.cover` call an extern whose name holds the message in hexadecimal
  (decision 8). The driver writes the property in place of the call, with the message as its
  description. The clauses of a contract do the same with their own prefixes (§9).
- `src/root.zig` exports a pointer to each function of each stub of each proof, as
  `sapo_stub_original_<proof>_<index>` and `sapo_stub_replacement_<proof>_<index>` (§9). A stub
  of a private function exports its replacement alone (decision 49).
- A public constant `sapo.automatic(module, options)` of the proof file, or of its `proofs`, is a
  set of automatic proofs (decision 31). Each function of the set that takes a proof gives a
  manifest line `automatic_<name> ... automatic=<set>/<path>`, and an export
  `sapo_automatic_<name>`. The path of a method holds its types, as `Counter.add`, and its name
  has `_` for each dot, as `Counter_add` (decision 33).
- `src/sapo_automatic_walk.zig` walks the declarations of the set's module. It enters each type
  whose name is the module's name, a dot, and the name of the declaration, to a depth of 4,
  `types_depth_max`. It proves the functions of an enum, and of a type that declares
  `sapo_invariant` or `sapo_any`, and no function of either name. Each other type with a function
  gives one entry with a reason, before the entries of the types inside it (decision 62).
- `src/root.zig` exports `sapo_skipped`: one line for each function or type that a set skips, as
  `automatic_<function>`, a tab, and the reason. The C defines no array of no bytes, so a file
  with no skip has no definition of it, and the driver reads no skip. A file with no proof has no
  `sapo_manifest` the same way. The driver then reads `sapo_architecture`, which each proof root
  exports, and writes that the file declares no proof.
- A generic function of a set's module gives an instance for each choice of its types (decision
  34). `src/sapo_automatic_instance.zig` reads the kinds of its parameters from the import
  `sapo_shapes`, and takes the first list of kinds that fits `@typeInfo` of the function. Zig
  0.16.0's `@typeInfo` has no flag for a `comptime` parameter, so it reads each flag from
  `@typeName` of the function, as `fn (comptime type, anytype) bool`. The path of an instance
  holds its types, as `last(u8)`. Its name has `_` for each run of other characters than letters,
  digits and `_`, as `last_u8`. The manifest gives `automatic=` last, since such a path can hold
  a space.
- `sapo shapes --output=<file> --zig-lib=<directory> --proofs=<file>... --import=<name>=<file>...`
  reads each proof file with `std.zig.Ast`. For each call `<x>.automatic(<module>, ...)`, it
  follows `<module>` through declarations and field accesses to an `@import` of a `.zig` file, of
  `std`, or of a module that `--import` names (`src/driver/shapes_resolve.zig`). It writes the
  kind of each parameter of each public generic function of that file, and of its public types to
  a depth of 4 (`src/driver/shapes_read.zig`). It names each type as Zig 0.16.0's `@typeName`
  does: the stem of a module's root file, or else the path of the file from the root's directory,
  with `.` for each `/` and no `.zig`, then a dot and each name of a nested type.
- The step also reads each public declaration of the module and of those types (decision 41).
  When its value names a function through a name, a field access or an `@import`, the step
  writes the kinds of that function's parameters under the name of the declaration and the
  holder of its container. It follows each value to `follow_depth_max` steps. It looks up a name
  in the declaration's container, and then at the top level of its file.
- Sapo's build gives its module one run of `sapo shapes`, whose output is the import
  `sapo_shapes`. `add_proofs` and `add_replays` give that run each proof file and the root file of
  each import. The run has side effects, so it runs on each build, since it reads files that the
  build does not know of. The library's tests import `src/sapo_tables_empty.zig` in its place.
- `sapo refusals` finds the instances that Zig refuses (decision 35). The build gives it a group
  of arguments for each run of `add_proofs`. A group holds `--group=<architecture>`, a
  `--module=<index>=<file>` for each module of the proof file's graph, a
  `--dep=<index>:<name>:<index>` for each import, and `--sapo=<index>`. Module 0 is the proof
  file. The graph leaves out the import `sapo_refusals` of Sapo's module, which the step writes.
  Each compile gives Sapo a file with no refusal in its place (`src/driver/refusals_graph.zig`).
- For each group whose proof file calls `<x>.automatic(...)`, the step compiles a root that
  exports `sapo_instances`, the list that `sapo.instances` writes. Each line holds the set, the
  `@typeName` of its module, and the path of an instance. The list walks the sets without
  `Instance`, so a refused instance does not stop it. The step then compiles a root for each
  instance, which calls `sapo.export_instance`, with `-fno-emit-bin`. Each compile runs as the
  proof build compiles: in Debug, to C, for the baseline CPU of the architecture. An instance of
  one architecture, module and path compiles once.
- The step runs at most `--jobs` compiles at once. Each compile holds one memory slot, under a
  memory limit of 1024 MiB and a time limit of 600 s (`src/driver/refusals_compile.zig`). It
  writes Zig's first error of each compile that fails as `pub const @"<path>" = "<error>";`.
  Each line goes in a struct for the module, inside a struct for the architecture. The walk of
  a set reads that table, and gives the reason `Zig refuses it: <error>` before it makes the
  instance. A compile that the step stops at a limit refuses nothing.
- `sapo names (--c=<file.c> [--file=<proofs.zig>] [--proof=<name>]...)... --name=<part>...` reads
  the manifest of each C file (decision 37). Each `--proof=` narrows the proofs of the `--c=`
  before it, as the `.proofs` of its run do. A part matches a proof whose name holds it, or whose
  qualified name does: the stem of the `--file=` of its C, a `.` and its name (decision 54). The
  step writes each part that matches no proof, and exits with status 2.
- `build/names.zig` makes one run of `sapo names` for each build whose `zig build` takes
  arguments after `--`, which Zig gives as `b.args`. Each run of `add_proofs` of that build gives
  the step its C, its proof file and its `.proofs`, gives the driver each part as `--name=<part>`,
  and waits for the step. Zig gives the build of a dependency no `b.args`, so its proofs take no
  names. The driver takes the stem from its first `--module=`, the proof file.
- `add_replays` gives Zig's test filter each part, and writes a part with a `.` as
  `<stem>.test.replay <name>`, as Zig names a test at the top level of a file (decision 54).
- An automatic proof calls the empty C function `sapo_argument_<n>` before it makes argument
  `n`, and `sapo_argument_0` before it calls the function. The driver names each input after
  the last marker before it, and an input after `sapo_argument_0` keeps its line. The proof of an
  instance counts each `comptime` parameter, so the `items` of `last(comptime T: type, items:
  []const T)` is argument 2.
- The driver writes the reach check of the call after the statement that calls
  `sapo_argument_0`, by the C name that its `#define` names (§3, decision 38). The check names
  the next function that the statements call and that the locator maps, other than a step of a
  contract: the function that the proof calls.
- The proof of a function whose contract the set lists in `.contracts` assumes the contract's
  `requires` before it calls `sapo_argument_0` (decision 39). So a `requires` that no input meets
  makes the proof vacuous. It then calls `before_call` of `sapo.Contract`, the function, and
  `after_call`, which hold the steps of `check` (§9). The proof root exports the pointers of the
  contract, as for a proof with `.contract`. `src/sapo_automatic_contract.zig` refuses at compile
  time a contract of a function that the set does not prove, excludes or skips, and a second
  contract of one function.
- After the call, an automatic proof checks the rule of each value that the call can change. The
  check calls an extern whose name is `sapo_invariant_` and the message in hexadecimal, as
  `sapo.assert` does (decision 32).
- An automatic proof gives an argument of type `[:s]T` or `[*:s]T` a local of `.slice_len_max + 1`
  elements (decision 40). `sapo.any_sentinel_slice` fills up to `.slice_len_max` of them and
  writes the sentinel after them. `sapo.any_new_sentinel_slice` takes its memory from
  `sapo_new_memory`, as `sapo.any_new_slice` does. Each argument has a local of its own, so no two
  arguments of an automatic proof point into one object.
- An argument that holds slices takes its value from `src/sapo_automatic_value.zig` (decision 62). A
  slice of plain elements takes new memory. A slice whose elements hold slices points to a typed
  array in the frame of the proof, since CBMC reads a pointer from new memory byte by byte. Those
  arrays are a local of their own, apart from the arguments.

## 3. The C that Zig 0.16.0 writes

The driver reads these facts from the text of the C. They hold for Zig 0.16.0, and a test pins
each one. A Zig update must check each fact again.

- A function's C name is its fully qualified name, cut to 100 bytes, then `__` and a number. In
  the name, a letter, a digit and `_` stay; `.` and a space become `_`; each other byte becomes
  `_` and two hexadecimal digits. A name that starts with a digit takes a `_` in front. The LLVM IR
  of the same proofs holds each name whole.
- The number after the name of a function or a type can change between two compiles of the same
  inputs: one type ended in `_805306368` in one compile and in `_268435457` in another. With
  `-j1`, three compiles of `examples/basic.zig` gave one C file. So a result in the cache serves
  only while Zig keeps the C that it compiled (§7).
- A fully qualified name starts with the path of the file relative to its module's root, with no
  extension and with `.` for `/`, and has no module name: `harness.midpoint`, `debug.assert`.
- A function's definition starts at column 0, ends with `) {`, and ends with a line `}` alone.
- A definition line gives `static`, then `zig_cold` for a cold function, then the result type, the
  name and the parameters. A function that gives `noreturn` is cold, and its result type is
  `zig_noreturn void`.
- A comment `/* file:<line>:<column> */` comes before the statements of a Zig line. The line
  counts from the line of the function's `fn` keyword, which is line 1. The column counts from 1
  and is the start of a token.
- A comment `/* inline:<name> */` starts the body of an inline call. No comment ends it.
- A block that ends normally ends with a label `zig_block_<n>:;`, and a `break` to it is
  `goto zig_block_<n>;`. The numbers count up in the order the blocks start, in each function.
  Each block, each inline call, and each arithmetic operation with a safety check takes a number.
- A safety check calls a function of the panic handler: `sapo_panic_<function>__<n>(...)`.
- `std.debug.assert(x)` is the call `debug_assert__<n>(t);`.
- An exported function has a `#define <C name> <export name>`. A call of it names its C name, as
  `sapo_automatic_Marker_280_29_call__820();` calls `sapo_argument_0`. `examples/vacuous.zig`
  pins the call.
- An exported pointer to a function is `void const *const <C name> = ((void const *)&<function's C
  name>);`, after a `#define <C name> <export name>`.
- One declaration that two exports name has one `#define`, for the first. The second is
  `zig_extern ... <name> zig_export("<first>", "<name>");`, so the proof root gives each stub a
  declaration of its own.
- The exported manifest is `struct arr_<...> const <C name> = {"<text>"};` when it holds fewer
  than 4096 bytes. From 4096 bytes, the C backend writes it as a list of characters, each one
  `'\x<hex>'` with one or two digits: `struct arr_<...> const <C name> = {{'\x70','\xa',...}};`.
  A proof file of about 30 proofs passes 4096 bytes. A byte of the text is itself, a simple
  escape of C11 §6.4.4.4, or an octal escape of three digits. The simple escapes are `\a`, `\b`,
  `\t`, `\n`, `\v`, `\f`, `\r`, `\"`, `\'`, `\?` and `\\`.
- An exported array of no bytes has no definition: the C declares it alone, as
  `zig_extern struct arr_<...> const <name>;`.
- A string literal is a line `static <type> __anon_<n> = {"<text>"};`.
- An extern keeps its Zig name. An extern whose name starts with `__` takes the prefix `zig_e_`
  and an asm label that CBMC does not follow, so Sapo's externs do not start with `__`.
- zig.h calls a function of compiler-rt for each conversion between an integer and a float, and
  for each cast between two float types. The names are `__fix<f><i>`, `__fixuns<f><i>`,
  `__float<i><f>`, `__floatun<i><f>`, `__extend<f><f>2` and `__trunc<f><f>2`. `<f>` is `hf`,
  `sf`, `df`, `xf` or `tf`, for 16, 32, 64, 80 or 128 bits. `<i>` is `si`, `di` or `ti`, for 32, 64
  or 128 bits. An integer of 8 or 16 bits converts through the function of 32 bits. A cast between
  an `f16` and an `f32` or an `f64` takes or gives the `f16` as `zig_compiler_rt_f16`.
  CBMC has no body for any of them. Without Sapo's bodies, the proofs of `examples/floats.zig` fail
  at `[no-body]`, so the example pins the calls.
- `@sin`, `@tan`, `@sqrt` and the other math builtins of an `f32` or an `f64` call the function of
  libc, as `tan` and `tanf`. Those of an `f16`, an `f80` or an `f128` call a function of
  compiler-rt, as `__sinh`, `__tanx` or `sqrtq`. `@rem` of a float calls `fmodf`, `fmod`,
  `__fmodh`, `fmodq` or `__fmodx`. The last three are asm labels, as
  `zig_fmod_f16(zig_f16 x, zig_f16 y) __asm("__fmodh")`. `examples/remainder.zig` pins the four
  names that Sapo gives a body. `@mod` of a float is `lhs - floor(lhs / rhs) * rhs`, with each step
  rounded.
- `@returnAddress()` is `__builtin_extract_return_addr(__builtin_return_address(0))`, and
  `@frameAddress()` is `__builtin_frame_address(0)`, because `zig cc` has the builtins. CBMC has
  no body for the three builtins. `examples/memory.zig` pins this fact.
- A move of a pointer by a count of items is one statement: `t<n> = (T *)(((uintptr_t)<pointer>) +
  (<count>*sizeof(T)));`, or the same with `-`. A slice of a slice writes one, also for a start of 0.
- Zig orders two pointers only of the type `[*c]`. The C backend writes an order of two pointers
  as one statement, `t<n> = <left> <operator> <right>;`, with a space on each side of `<`, `<=`,
  `>` or `>=`. A comparison of two `[*c]` pointers writes one, and the check of a `@memcpy` writes
  two. Each operand is a local or a parameter of a pointer type, or a cast to a pointer type, as
  in `(void*)t11`.
- A vector is a struct with one field, `array`, so one vector assigns to another in C. A comment after
  the struct gives its Zig type: `struct vec_16_bool_4927 { bool array[16]; }; /* @Vector(16, bool) */`.
- A `@bitCast` that is no cast of a pointer is `memcpy(&t34, &t33, 2);`. The first name is a local, and
  the second one is a local, a parameter or a constant. An item of a vector has a byte or more in C, so
  the copy is wrong for bools and for integers that do not fill their C type. `bit_casts.zig` writes
  each item from its bits (decision 70). The C type of a packed struct is a `typedef` of an integer,
  `bitpack__<name>`.
- A tuple is a struct whose fields are `f0`, `f1` and on, in order. A function that gives a tuple
  writes each field through a local pointer: `t1 = (uint32_t *)&t0.f0;`, then `(*t1) = t2;`.
  `examples/loop_termination.zig` pins both facts: the `.decreases` of a tuple names `f0` and
  `f1`, and the check of its C accepts the write through `t1` (§10).
- An `asm` is one line: `__asm`, ` volatile` when it is volatile, then `(<template>: <outputs>:
  <inputs>: <clobbers>);`, where the statement can end after any section.
- An integer type whose width is not a power of two, such as `u7`, cannot cross an extern call.
- A function that `@extern` declares, with no parameters, has the line `zig_extern <type>
  <name>(void);`, as `zig_extern uint8_t sapo_nondet_u7(void);`. A call of it is `t<n> =
  <name>();`. The test of `rewrite_nondet.zig` pins the line that the driver reads, and the proofs
  of `examples/inputs.zig` fail at `[no-body]` without its bodies.
- An extern function that takes a pointer and a length has the line `zig_extern void
  sapo_nondet_fill_i16(int16_t *a0, uintptr_t a1);`. A pointer to bytes has `zig_nonstring` after its
  name: `uint8_t *a0 zig_nonstring`. A test of `rewrite_nondet.zig` pins both lines, and the proofs
  of `examples/long_input.zig` fail at `[no-body]` without its bodies.
- A function that `@extern` declares, with no parameters and no result, has the line `zig_extern
  void <name>(void);`, as `zig_extern void sapo_input_end(void);`. A test of `rewrite_nondet.zig`
  pins it, and the proofs of `examples/composite.zig` fail at `[no-body]` without its bodies.
- A loop's body starts with a label `zig_loop_<n>:`, and the labels of a function come in the order
  of its loops in the source. Each loop has exactly one `goto zig_loop_<n>;`, at the end of its
  body, also when the loop has a `continue`.
- An operation on a `@Vector` is a C `for` loop over its lanes: `for (t<n> = (uintptr_t)0ul; t<n> <
  (uintptr_t)<count>ul; t<n> += (uintptr_t)1ul) {`, then its body, then `}` at the indent of the
  `for`. A loop of Zig is a label and a `goto`, so each `for` loop is a vector operation's. CBMC
  bounds it by `.unwind`, and a proof of `examples/vector.zig` fails at `[unwind]` at the line of
  the operation with an `.unwind` of 16 (decision 53). In a function that holds a loop with an
  invariant, `lanes.zig` writes the body once for each lane in place of the `for` loop (decision 71).
- The C declares each local of a function, `t<n>`, at the top of the body. CBMC names it
  `<function>::1::t<n>`.
- The C names the parameters `a0`, `a1` and on, in order. It drops each `comptime` parameter, and
  each parameter of a type with no bits.
- A `var` is a local. The statement that gives it its first value comes before a comment
  `/* dbg_var_ptr:<name> */`. The C can set a struct, a union, an optional or an array field by
  field, through pointers into the local: `t1 = (uintptr_t *)&t0.at;`, then `(*t1) = 0ul;`. The driver
  follows the last such statement back to the local.
- A `const` keeps its value in a local `t<v>`. The statement `t<p> = (<type>)&t<v>;` comes before
  a comment `/* dbg_var_val:<name> */`. The C can use `t<v>` for another value after the last read
  of the `const`.
- A call through a pointer has a local or a parameter as its callee: `t17(a0)`. A cast also
  writes `)(`, so the driver reads the name before the `(`.

- An assignment of `undefined` to memory is `memset(&t0, 0xaa, sizeof(<type>));`. An undefined
  packed struct is a `memset` of 0x00, so no read of it fails (§5, decision 58).
- An undefined constant is written with 0xaa bytes. An integer, a bool, an enum and a pointer are in
  hexadecimal, as `UINT32_C(0xaaaaaaaa)` and `-INT32_C(0x55555556)`, and a defined integer is in
  decimal. An array of bytes is a string of `\252`, and so is a defined array of 0xaa bytes.
- A pointer can have less alignment than the type of its target, as `*align(1) u32` has. The target
  then has a typedef of its own, `typedef zig_under_align(1) uint32_t aligned__1_u32_8;`. A load or a
  store of an integer through the pointer is a `memcpy`. A store of a constant can copy a global,
  `&__anon_344`, or a compound literal. For a `?u32`, it is `memcpy((char *)a0, &(struct
  opt_u32_177){...}, sizeof(...));`. An `if` that captures the payload by pointer, `if (p.*) |*x|`,
  reads the field of the optional directly, `a0->is_null`.
- A local with an alignment of its own has it before the name, ` uint32_t zig_align(64) t0;`, and a
  global has it before the type, `static zig_align(64) uint32_t limit__430 = UINT32_C(0xaaaaaaaa);`.
- A `@memcpy` of a slice is one line, `if (t1.len != 0) memcpy(t1.ptr, t2, t1.len *
  sizeof(uint8_t));`.
- A `@memset` of a slice of bytes has no such `if`: `memset(t1.ptr, UINT8_C(0), t1.len);`. CBMC
  requires memory that it can write for 0 bytes too, and an empty slice can have none. So
  `rewrite_memset.zig` writes the `if`. Before that, a `@memset` of `sapo.allocator.alloc(u8, 0)`
  failed the proof of right code.
- A function that a module exports as `memset` has two lines before the functions, `#define
  codec_fill__2252 memset` and a declaration of `memset` with Zig's types. zig.h declares `memset` with
  C's types, and CBMC refuses two types for one function. `own_exports.zig` takes the `#define` out and
  puts the function's own name into the declaration, and does the same for `memcpy` and `memmove`
  (decision 68). A declaration of one of the three as a second name, or as an `extern`, goes.
- An element of a constant array at an index that the code computes is read from a literal, `t7 =
  (struct arr_3_u16_7){{...}}.array[t0];`. A read through a pointer reads the constant's global.
- A `return` of a value is `return t<n>;` at the indent of its block, one space in the
  outermost block of a function.
- A comparison of two optionals is one statement, `t2 = t0.is_null || t1.is_null ? t0.is_null ==
  t1.is_null : t0.payload == t1.payload;`. The payload of a null is undefined, and C does not
  evaluate that arm for a null. `examples/ring_buffer.zig` holds such a comparison.

## 4. From a C line to a Zig line

- `locate.zig` maps a C function name to a Zig function. It splits the name into a file prefix and
  a declaration path, tries the longest file prefix first, and walks the declarations of that file
  with `std.zig.Ast`. It knows the files of each module of the proof file's graph and of `std`.
  `locate_cut.zig` finds the function of a name that the C cuts, by the whole names of the LLVM IR.
  When the names of two functions start with the cut name, the report gives the line of the C.
  A C name holds no module. When two modules hold a file at one path from their roots, the
  locator takes the first file that holds the name (decision 50).
- `lines.zig` holds the position of each statement. A `/* file:L:C */` comment sets the line, from
  the function's `fn` line, and the column.
- An inline call pushes a frame for the inline function. The frame takes the next block number
  that the function's C has not named. It ends at its own label or at a smaller one.
- A statement whose line or column cannot be in the inline function also ends its frame. Its line
  is outside the function's lines, or no token of the function starts at its column.
- The frames of `sapo.*`, `sapo_composite.*` and `sapo_quantifier.*` functions keep the position of
  their call. A failed `sapo.assert` then points at the proof's line and not at `src/sapo.zig`, and
  an input of a struct at the line of its `sapo.any` and not at `src/sapo_composite.zig`.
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
- Zig 0.16.0's C backend cannot test a number against the names of an enum, nor an error against a
  set, so the C holds no such check (decision 63). `llvm_ir.zig` reads each one from the LLVM IR:
  - A call of `__zig_is_named_enum_value_<enum>`, a function whose `switch` holds each legal number.
  - A `switch i16` whose other label is `%Invalid`, with the number of each error of the set. The
    names of the numbers are the values of the enumeration `anyerror` in the debug metadata.
  - The place of both: the function, the line from its first line, and the column.
- `missing_checks.zig` puts each of these checks at a statement of the C. The function, the line and
  the column of the last `/* file:<line>:<column> */` give the place, and the name of the enum in
  the comment of its typedef gives the type. The typedef of a function or of an aligned enum can name
  an enum too, so the driver reads the name that the typedef declares. The numbers of `__anon_<n>`,
  `__struct_<n>` and the like differ between two compiles. So the driver removes them from the name
  of the function and from the name of the enum in the comment. The C name of an error gives its
  number.
  - A copy of a number to a local of the enum is an `@enumFromInt`. The check follows it.
  - A call of `zig_tagName_<enum>` is a `@tagName`. The check of its argument comes before it.
  - A `switch` of an enum, and each `goto` to a labeled `switch`, takes its check before it.
  - A copy of a `uint16_t`, or of an error union, is an `@errorCast`. The check follows it, and an
    error union can also hold 0, no error.
- A check of the IR that no statement takes becomes `__CPROVER_assert(0, ...)`, at its place, or at
  the start of its function where the C lacks the place. A function of the C that the IR lacks gets
  the check `missing_checks`. LLVM drops a function that no proof reaches, so no proof reaches that
  check.
- A move of a pointer (§3) is arithmetic of a pointer to bytes: `(T *)(((uint8_t *)<pointer>) +
  (<count>*sizeof(T)))` (decision 74). CBMC 6.11.0 can lose the object of a pointer that comes from an
  integer, where two paths meet. A write through it then changed no byte, and a proof of a false property
  passed. `pointer_move.zig` writes the move, and `examples/pointer_moves.zig` holds the verdicts.
- An order of two pointers (§3) compares their addresses: `t<n> = (uintptr_t)<left> <operator>
  (uintptr_t)<right>;` (decision 28). CBMC then adds no `pointer` and no `pointer_arithmetic`
  property for the comparison, as Zig has no safety check of one.
- The description of a property is `<check>|<column>|<message>`. The report reads the check name
  and the column from it, and the line from CBMC, which reads it from the `#line`.
- A property that fails inside `sapo.allocator` takes the line of the innermost call outside the
  allocator and Zig's standard library: the line of the caller that frees. Each input that the
  allocator takes from `sapo.any` takes the line of its caller the same way. CBMC's check of a leak
  has no line, and fails after the proof returns, so the report names it `[leak]` at the line of
  the proof (decision 26).
- The property `type_invariant` is the check of the rule of a type in an automatic proof. The
  function returned before the check, so the report gives it at the line of the function, with no
  call (decision 32).

- With `.undefined_reads`, a run follows one undefined byte, which CBMC chooses (decision 58). Two
  globals of the C hold it: a pointer into its object, and its offset there. The driver writes the
  C that moves it on the line of each statement, inside `SAPO_UNDEFINED(...)`, which is empty in a
  proof without the option.
  - A `memset` of 0xaa can start to follow one of its bytes. A store over the byte drops it. A read
    of a scalar asserts that the scalar does not hold the byte, then drops it, so one read fails
    once. A read in an arm of a conditional expression is checked under the condition of the arm.
  - A copy of the byte follows the copy or stays with the source, and CBMC chooses. A failed read
    needs one undefined byte, with one origin and one chain of copies. Some choice follows it, so no
    read is missed. The byte is undefined on each path, so no read fails falsely.
  - The C holds no loop and no branch. So a copy has no bound, and `.paths` checks no more paths.
  - A return and an argument of a struct or a union carry the byte through a global of the C,
    one for each type and position.

## 6. Inline assembly

CBMC runs no assembly: it gives each output of an `asm` any value, and says nothing (decision 9).

- An empty template whose outputs are each tied to an input is a barrier. The driver writes a copy
  from each input to its output in its place.
- An empty template with no outputs changes no value, and stays.
- Each other `asm` becomes a failed property, `[assembly] inline assembly that Sapo cannot model`.
  A proof that reaches it fails, and names its line.

## 7. CBMC

- The driver writes `<work>/zig-cc/gcc`, a shell script that runs `<zig> cc -target
  <architecture>-linux-gnu` with its arguments (decision 25). `<zig>` is `--zig`, which
  `add_proofs` gives as the zig that runs the build. The driver puts `<work>/zig-cc` first on the
  PATH of each step, so CBMC, goto-cc and goto-instrument run that `gcc` for their version probes
  and for the C of their own library.
- The driver runs `<work>/zig-cc/gcc -E -D__CPROVER__ -std=gnu11 <macros> -I<zig lib> <file>`,
  and writes the result to `<file>.sapo_<name>.i` (decision 24). `<macros>` are `-D` and the macro
  of each stub, then the macros that CBMC 6.11.0 defines for the architecture. For arm64,
  `-funsigned-char` comes before `-std=gnu11`. These are the arguments that CBMC 6.11.0 gives gcc
  for `--os linux`, in CBMC's order, but `-m64`. A CBMC update checks them again, and the tests of
  `preprocess.zig` pin them.
- CBMC 6.11.0 reads each digit after a backslash into an octal escape, 8 and 9 too, with no
  limit of three digits. So it reads `"\0034"` as the one byte 28, where C11 §6.4.4.4 gives the two
  bytes 3 and '4', and each later byte of the literal moves one place. Zig's C backend writes
  such literals, as in the table of `std.unicode.utf8ValidateSlice`. So the driver writes each
  digit after an octal escape in the `.i` file as an escape of its own, `"\003\064"`
  (`literals.zig`). [`examples/std_unicode.zig`](../examples/std_unicode.zig) holds a proof that
  fails without it.
- CBMC 6.11.0 gives a `long double` 128 bits on x86-64, and computes it as an IEEE 754 binary128.
  zig.h gives an `f80` the type `long double` there. So the bits of an x87 float are another value
  under CBMC, and the x87 bits of 1.0 are not 1.0. On aarch64 zig.h has no type for an `f80`. It
  calls compiler-rt for the arithmetic and the conversions of one, as `__addxf3` and
  `__floatunsixf`, and CBMC has no body for them. So `sapo.any` makes no 80-bit float
  (decision 42).
- CBMC 6.11.0's library models `sqrt`, `floor`, `ceil`, `trunc`, `round`, `fabs`, `fmin`, `fmax` and
  `fma` exactly. It models `sin` and `cos` by bounds alone. Each gives NaN for NaN and the
  infinities, and a value from -1 to 1 for each other input. `sin(0)` is 0 and `cos(0)` is 1. It
  models `exp`, `log`, `log2`, `log10` and `pow` by bounds alone, and `exp2` calls `pow`. A proof
  that `@exp(0)` is 1 fails. The library has no `tan`.
- CBMC 6.11.0's `fmod` gives 0.0 for 7 and 3, for 8.5 and 3, and for -8.5 and 3, also in C with no
  Zig. It computes `x - (x / y) * y` with each step rounded. So Sapo gives `fmod`, `fmodf`, `fmodq`
  and `__fmodh` an exact body of its own (§2, decision 45). The body assumes the bounds of its
  result: its magnitude is less than that of y, and at most that of x.
- The driver then runs `cbmc <file>.sapo_<name>.i --function sapo_<name> --arch <arch> --os linux
  --json-ui --trace --drop-unused-functions --memory-leak-check --object-bits <bits> --sat-solver
  <solver>`. CBMC reads
  a `.i` file with no preprocessor of its own. The
  solver is the proof's `.solver`, else `--solver`, else MiniSat (decision 13). For Kissat, the
  driver passes `--external-sat-solver <kissat>` in place of `--sat-solver`, and for Z3 `--z3
  --external-smt2-solver <z3>` (decision 60). The bits are the
  proof's `.object_bits`, else `--object-bits`, else 16, or 10 for a proof with loop invariants
  or a contract (decisions 10 and 57). A proof with loop invariants runs the steps of §10. `<arch>`
  is `x86_64` or `arm64`, from the architecture that the C names in `sapo_architecture`
  (decision 7).
- CBMC 6.11.0 reports a proof that holds more objects than its bits number as an error of its
  JSON: "too many addressed objects: maximum number of objects is set to 2^n=1024 (with n=10)". A
  proof with loop invariants or a contract whose bits nothing sets then runs again at 12 bits, and
  then at 16 (`main_prove.zig`, decision 57). The runs share the proof's time limit. Its line in
  the report ends with `, at <bits> object bits` when the run it gives is not the first.
- `add_proofs` names CBMC, Kissat and Z3 to the driver: `.cbmc`, `.kissat` and `.z3` of its options,
  else the programs on PATH. When PATH holds no `cbmc`, the build fetches the bundle that
  `build.zig.zon` pins for the host, and passes its `bin/cbmc`, `bin/kissat` and `bin/z3` (decision
  23). With a `cbmc` of the user, it takes from the bundle each solver that PATH does not hold. The
  driver finds `goto-cc` and `goto-instrument` beside `cbmc`.
- Before the first run, the driver starts each program that the selected proofs need, with
  `--version`: `cbmc`, the driver's `gcc`, `goto-cc` and `goto-instrument` for a proof with loop
  invariants or a contract, and `kissat` or `z3` for a proof that chose it. Each one runs in the
  environment of the steps. For a program that does not start,
  or whose `--version` exits with a status other than 0, the driver says how to install it, runs
  no proof, and exits 2.
- The driver runs up to `--jobs` CBMC processes at once, the number of CPUs by default, and
  writes the report in the order of the proof file (decision 12).
- A proof with `.unwind = n` adds `--unwind n --unwinding-assertions`. An unwinding assertion that
  fails reports `[unwind]` at the loop's line. It also adds `--unwindset` with the count of each
  loop of the remainder's bodies and one more, so `n` does not cut them (decision 45). The set also
  gives each loop of a C function of `fill`, in `sapo_composite.zig` and in
  `sapo_automatic_value.zig`, a bound of 4,097. CBMC
  numbers the loops of a function from 0, so `fills.zig` names them `<function>.<index>`. Each such
  loop then runs up to 4,096 passes, whatever `n` is (decision 53).
- A fill of integers of 8, 16, 32 or 64 bits has no loop (decision 67). `fill` calls an extern
  function named for the type, such as `sapo_nondet_fill_u8`, and `rewrite_nondet.zig` writes its
  body. The body checks that the storage is writeable. It then declares the array `sapo_filled` with no
  value, and copies it over the storage with `__CPROVER_array_replace`. The trace gives that array as
  one assignment. `cbmc_trace.zig` splits it into one value for each element, in order, so the report
  and the replay read it as they read the values of a loop.
- With `.copy_len_max = n`, each `if (t1.len != 0) memcpy(...)` and `memmove` of the C gets a piece
  before it, under the macro `SAPO_COPY` (`copies.zig`, decision 65). The macro is empty unless the
  proof defines `SAPO_COPY_LEN_MAX`, so one C serves each proof of the file.
  - The piece checks the length, the source, the target and that a `memcpy` does not overlap. Then it
    calls `sapo_copy_slice_<i>` or `sapo_move_slice_<i>`. `<i>` is the index of the type of the items.
  - Each function holds one statement for each of the `n` items, and no loop. The preprocessor writes
    them from a macro for each bit of `n`. So `--unwind` does not bound a copy, and DFCC finds no loop
    without a contract in it. DFCC of CBMC 6.11.0 takes the locals of such a loop for memory that the
    contract of an outer loop does not name.
  - In a proof with `.paths`, the function returns after the last item. In each other proof, a
    statement holds an `if` around its item, since that gives CBMC the smaller formula.
  - The report puts a check inside these functions at the line of the copy (`report_place.zig`), and
    writes the first item that fails (`report_check.zig`).
- `sapo.forall` and `sapo.exists` hold no loop in the C (decision 59). Their function `each` is an
  `inline for`, so Zig writes one call of the predicate for each index up to `len_max`. They need no
  bound, in `holds` too, where `--function-inline` gives a loop the name of `holds` (§10).
- A proof with `.paths` adds `--paths lifo`, so CBMC checks each path apart, in place of one
  formula of every path (decision 55). Its JSON has the keys of the other mode, and a failure has
  its trace. A reach check of an assert that an input reaches fails in this mode too. The
  argument goes into the key of the cache (below).
- A run past its memory limit adds `, or set .paths = true to check each path apart` to its
  error, unless the proof sets `.paths`.
- A proof with no `.unwind` lets CBMC unroll each loop until its condition is false. A loop whose
  bound depends on an input then never ends. The driver stops CBMC after `--timeout` seconds,
  600 by default, and the verdict is NOT DECIDED (decision 11).
- Each run of CBMC may hold the proof's `.memory_mib`, else `--memory`, else 4096 MiB. The runs
  that go on hold at most `--memory-total` at once, half of the machine's memory by default
  (decision 19).
- Before a run starts, `memory_slots.zig` locks one slot file for each GiB of its limit, in a
  directory of Zig's global cache that every driver of the user shares (decision 20). So the
  total holds for the runs of all drivers together. An open that gives FileNotFound makes the
  directory again and tries again, at most 3 times.
- `cbmc_process.zig` waits for CBMC's output in slices of 100 ms. After each slice, `memory.zig`
  reads the run's memory, and the driver adds the output it holds from the run. The run's memory
  counts each program that CBMC starts, such as Kissat or Z3. A run past its limit stops with each
  of those programs, and the verdict is NOT DECIDED. Each result line gives the run's peak in MiB.
- A run ends with the driver (decision 75). On Linux the driver starts each program through itself, as
  `sapo under <pid> <program> [argument]...` (`under.zig`). That process asks the kernel for a SIGTERM at
  the end of its parent, and then becomes the program, with the same process id. On macOS the driver
  catches SIGTERM, SIGINT and SIGHUP, and sends SIGTERM to each program of `running.zig`.
- The build gives the driver `--stop-with-build`. A thread then reads each 100 ms whether the build runner
  and `zig`, the parent of the driver and the parent of that one, are still the same (`parents.zig`). When
  one changed, the driver stops its programs and exits with status 2. It keeps no result of theirs.
- Each run of proofs also depends on a step that ends the build runner when its `zig` ended
  (`build/parent_watch.zig`). So no driver starts after that.
- `--drop-unused-functions` removes the functions that the proof cannot call, so their properties
  are not in the report.
- The driver reads CBMC's JSON with stdx's json decoder, into a tree of values with no recursion
  (decision 17). A report that the decoder refuses, or that CBMC cut short, gives no verdict, and
  the report says so.
- CBMC copies the bytes of a check's message into its JSON as they are. JSON takes no control byte
  in a string, and no byte that is not UTF-8. So the driver reads such a byte as the text that Zig
  writes for it, `\x1e` or `\xff`.
- The driver reads each property's status and its trace. The inputs are the return values of the
  `sapo_nondet_` functions in the trace, at the Zig line of their call. An input of
  `sapo.allocator` is at the line of the allocator's caller (§5). The report joins the
  inputs of one type from one line, as two calls of `sapo.any(u8)` give, into one line.
- The report reads the marks of a composite input (§2) and the values between them, and writes
  the input as one Zig value at the line of its first mark: `.{ .x = -5, .y = 7 }`, `.put`,
  `null`, `error.Full`, `.{ .circle = 3 }` or `"GET"` (decision 46). A slice writes its elements up
  to its length, the last value inside its marks. A value inside a composite input shows no bits.
  A trace that ends inside a composite input writes the values that came.
- CBMC writes some integers as the C expression that gave them, as
  `sizeof(struct arr_10_u8_1286) /*10ul*/`. So the report writes an integer input from its bits,
  which are exact. It takes the bits of the type's width, the low bits of the storage, and writes
  their value in the type, with a sign for a signed type. The hexadecimal holds those bits alone.
  The parts of an integer of more than 64 bits join into one input (decision 44).
- The report writes a float input as the value of its bits, the two parts of an `f128` joined.
  Zig's shortest decimal that gives back the float is the text from a magnitude of 1e-6 up to
  1e21, and Zig's scientific form is the text outside (decision 43).
- A proof's verdict is PROVED when each property holds, and FAILED when one fails. A proof with
  `should_fail` expects FAILED. A cover takes no part in the verdict.
- A reach check is `__CPROVER_assert(0, "reach|<column>|<message>")` before a `sapo.assert`, or
  `__CPROVER_assert(0, "reach_call|0|<C name>")` at the call of an automatic proof (decision 38).
  It fails when an input reaches it, so a reach check that fails is no failure. When each other
  property holds and no input reaches a reach check, the verdict is VACUOUS. The driver reads no
  trace of a reach check, and no reach check of a function that a stub of the proof replaces.
- CBMC 6.11.0 writes a step `failure` in the trace of a property for each assertion that fails on
  the path, before the property's own. So the trace of each failure after a `sapo.assert` holds
  the failure of its reach check. The driver leaves out each step `failure` whose `reason` names a
  reach check.
- A property that fails decides the verdict, also when CBMC gives another property no status.
  When no property fails and CBMC gives one no status, the verdict is NOT DECIDED (decision 29).
- The report leaves out a property with no status at the path and the line of a property that
  fails, at any column. After a read that fails, such as a read of freed memory, CBMC gives the
  other checks of the read, and each check of the value read, no status. The verdict does not
  change.
- With `--coverage=<file>`, the driver runs CBMC a second time after each proof, on the `.i`
  file, or for a proof with contracts or loop invariants on `<base>.contracts.goto` (decision 30).
  The command is the proof's, without `--trace`, `--memory-leak-check`,
  `--unwinding-assertions` and `--paths lifo`, and with `--cover location --no-assertions`.
  With `--paths lifo`, CBMC 6.11.0 gave 8 of 336 locations of a proof in under 1 s, where every
  path at once gives more (decision 55). CBMC 6.11.0 refuses
  `--unwinding-assertions` in this mode: it exits 1 and its JSON does not parse.
- In that mode, CBMC 6.11.0 turns each assertion into an assumption, and gives a goal to each
  basic block. Its JSON holds `goals`, and each goal holds `status`, `satisfied` or `failed`, and
  `basicBlockLines`. That maps each file to the functions of the block in it, and each function
  to its lines, as `47,48` or `16-18`. The lines come from the `#line` before each statement (§4).
- `--no-assertions` drops each assertion, so a cover, `__CPROVER_assert(!(c), ...)`, does not
  become an assumption that cuts each path where `c` holds. A check of Sapo still holds, since the
  driver writes `__CPROVER_assume` after each assertion (§5).
- A line is reached when some block that holds it is satisfied. Most blocks that are not satisfied
  are the branch of a check that holds, and each such branch shares its line with a block that
  runs. The report gives each `.zig` file outside `std` and outside the directory of `sapo.zig`.
- With `--sarif=<file>`, the driver writes the results of the proofs that fail the run to a SARIF
  2.1.0 file, after the last proof (decision 61). The text report and the file take the checks, their
  messages and the calls from the same functions (`report_check.zig`, `report_calls.zig`). The file
  holds the rule of each check name, whatever its results are. `--project=<dir>` names the directory
  of the build. A result points to a file under it, outside each folder whose name starts with a
  dot and each `zig-pkg`, `zig-cache`, `zig-out` and `node_modules`.
- With `--cache=<dir>`, which `add_proofs` gives as `.zig-cache/sapo/results`, the driver keeps the
  result of the last step of each run, the run of coverage too (`cache.zig`, decision 36). The key
  is the SHA-256 of the format, the version that `zig version` prints, the bytes of `cbmc` and of
  `kissat`, the arguments of the step, and the file that the step reads. The key of a run of Z3 also
  reads the bytes of `z3`: they take 0.1 s to hash, so no other run reads them. That file is the
  `.i` file, or a goto program. The key reads the paths of `cbmc`, of `kissat`, of `z3` and of that
  file as words. It reads each path of the work directory in that file as another word, and each NUL
  byte as a third.
- A result is a line of its numbers, then the step's standard output and standard error in gzip at
  level 1 (`cache_record.zig`). The numbers are the lengths of the two outputs, the run's peak,
  whether it exited with status 0, and its nanoseconds. The outputs hold a NUL byte in place of
  each path of the work directory, and a read writes the current path back. The driver keeps a run
  whose JSON holds a result, or that ran out of objects (decision 57), and no run that a limit
  stopped.
- A proof whose result is in the cache reads the stored outputs as the outputs of a run. Its line
  in the report ends with `, from the cache`, and gives the seconds and the peak of the stored run.
- The build gives the tables of §2 a copy at a path that their bytes decide (`build/tables.zig`).
  Their run reads each proof file, so its output moves when any proof file changes. Zig then
  compiles each proof file again, and the names in its C can change (§3).

## 8. Replay

A failed proof's report ends with a Zig `test` that calls `sapo.replay` (decision 14). The test
gives the proof the values that CBMC chose, and the proof runs natively under `zig test`.

- The driver reads each return value of a `sapo_nondet_` function in the failure's trace, in
  order. Each one fits in a `u64`: the prelude gives `bool`, `u8`, `u16`, `u32` and `u64`, and the
  function of each other integer and of each float returns one of them.
- CBMC gives a `bool` all the bits of a byte, and any bit set makes it TRUE. So the replay gives a
  `bool` as 1 or 0, and the report writes it as `TRUE` or `FALSE`, with no bits.
- `sapo.any` asks the replay in place of CBMC when the build's root has no `sapo_proof_root`, which
  Sapo's proof root declares. `any` of a type wider than 64 bits takes two or more values, as it
  takes two or more calls from CBMC.
- In a replay, `assume` and `assert` panic when their condition is false, and `cover` does
  nothing. A replay that takes more values than it holds panics, and so does a proof that ends.
- The driver writes one replay for each proof that fails, against `should_fail` alone, and only
  for a Zig safety check, an assert, a contract's `ensures` or the check of the rule of a type. CBMC's own checks, such as a
  pointer check or an unwinding assertion, are not in the native code. Inline assembly runs there
  as the CPU runs it.
- The replay of an automatic proof calls `<set>.proof("<path>")`, the body of the proof. A
  marker of an argument, and a mark of a composite input, do nothing in a native build. So the
  replay reads the same values in the same order as before decision 46.
- In a replay, `sapo.any_new_slice` takes its memory from a buffer of 64 KiB,
  `replay_memory_bytes_max`, and panics when a proof needs more (decision 32).
- `add_replays` builds the proof file's tests for the host in Debug and runs them.
- In a replay, `sapo.allocator` takes each allocation that does not fail from
  `std.testing.allocator`. That allocator panics at a double free, and fails the test at a free
  whose length differs from the allocation's. A read of freed memory faults only where it has
  unmapped the page (decision 26).

## 9. Stubs and contracts

A stub makes one proof call a function in place of another, and a contract gives a function a stub
that a proof has checked (decision 15).

- `sapo.stub(original, replacement)` and a contract's `stub` give a `sapo.Stub`. A proof lists its
  stubs in `.stubs`, and the manifest counts them.
- The driver reads the C names of the two functions of each stub from the pointers that the proof
  root exports. A stub that the C does not hold stops the run with exit status 2.
- `sapo.stub_private(path, replacement)` names a private function of another file by its path
  (decision 49). The proof root exports no pointer to its original, and the manifest gives the
  path. The driver finds the definition whose C name, less its `__<index>`, is the path as §3
  writes a name. When the locator finds its Zig function, that function must have the path too.
  It compares the C types of the two definitions, less the words that §3 names. A path with no
  such definition, or with more than one, or a replacement of other C types, stops the run with
  exit status 2.
- The C holds a generic function once for each instance. When several have the path, the driver walks
  the C from the function of the proof, and keeps the instances that the walk reaches (`reached.zig`).
  It follows each name of a function or a global in the text of a definition. So a call through a
  table of functions counts too.
- The rewrite adds three lines after the first line of each stubbed function: `#ifdef
  SAPO_STUB_<C name>`, a call to that macro with each parameter, and `#endif`. A `#line` gives the
  call the function's line, so a call trail through a stub names the function.
- The driver passes CBMC `-D SAPO_STUB_<C name>=<replacement's C name>` for each stub of the proof.
  The other proofs run the function's own body.
- An `extern` function has no definition in the C, only a declaration, so the rewrite has no body
  for the jump (decision 52). The driver adds a definition at the end of the C, under `#ifdef
  SAPO_STUB_<C name>`. Its first line is the C's declaration of the function, whose parameters the
  C backend names `a0`, `a1` and so on, and its body is the jump. The other proofs keep the
  declaration alone, and CBMC fails each call of it as `[no-body]`. The report adds to that message
  how to stub the function, and a failed proof with such a call prints no replay.
- A contract's `check` assumes `requires`, takes the value of `old`, and writes the places of
  `modifies` to its global `places`, one `sapo.Place` of a pointer and a byte count for each. It
  then calls the function, and asserts `ensures` as the check `ensures`. Its stub asserts
  `requires` as the check `requires`, takes the value of `old`, gives any value to each place of
  `modifies`, gives any result, and assumes `ensures` (decision 22).
- A proof names the contract it checks as `.contract = <contract>.checked`. The proof root exports
  a pointer to the function, `sapo_contract_function_<proof>`, and one to the places,
  `sapo_contract_places_<proof>`, and the manifest gives the count of the places.
- The driver writes a C contract, `sapo_contract_<proof>`, with the function's definition line.
  Its assigns clause holds `__CPROVER_object_upto(<places>.array[i].ptr, <places>.array[i].bytes)`
  for each place: the C backend wraps the array in a struct. A contract with no places has
  `__CPROVER_requires(1)` as its only clause, and DFCC then lets the function write only its own
  locals.
- The proof runs the steps of §10, and step 4 adds `--enforce-contract
  <function>/sapo_contract_<proof>`. DFCC checks each write of the function, and of each function
  that it calls, against the places that the global held when the call started.
- In the proof of a contract, the call from `check` runs the function's body, and each other call
  takes the stand-in of inner calls (decision 56). The proof root exports a pointer to it,
  `sapo_contract_inner_<proof>`. The stand-in asserts `decreases` as the check `decreases`, when
  the spec declares it, and then does what the stub does. `check` keeps the value of `decreases`
  for its own call beside `places`.
- The rewrite gives each function under a proof's contract a dispatcher,
  `sapo_dispatch_<C name>`, under `#ifdef SAPO_CONTRACT_<C name>`. Before the first function of
  the C, it declares the dispatcher and defines a macro, `#define <C name>(...)
  sapo_dispatch_<C name>(__VA_ARGS__)`, which sends each call of the function to it. The macro
  stops for the first line of the function's definition, and starts again after it. The
  dispatcher follows the function, on C lines. It keeps a flag, `sapo_entered_<C name>`. When the
  flag is clear, it sets it, calls the function by its name in parentheses, past the macro, and
  clears it. When the flag is set, it calls the macro's value. The driver passes CBMC `-D
  SAPO_CONTRACT_<C name>=<stand-in's C name>` for the proof of the contract. DFCC then sees one
  call of the function, from the dispatcher, and no recursive call.
- The report puts a failed `requires`, `ensures` or `decreases` at the first call on the trail
  outside the file of the clause. The dispatcher is on C lines, so a clause of an inner call takes
  the line of the call in the function. The trail leaves out the call of the body from DFCC's
  wrapper, `<C name>_wrapped_for_contract_checking`, so the wrapper stands for the function, at
  the line of its body's call. A proof with stubs prints no replay, since a native test cannot apply them.
- In an automatic proof, the report puts a failed `ensures` at the line of the function under the
  contract, as it puts a rule of a type: the first function after `sapo_argument_0` that the
  proof calls itself, other than a step of the contract. A call of `sapo_dispatch_<C name>`
  counts as a call of its function. A trail leaves out `before_call`,
  `after_call`, `inner` and `abstraction` of `sapo_contract.zig`, since they are Sapo's code
  (decisions 39 and 56).
- `sapo.Contract(path, Spec)` names the function by its path (decision 65). The library makes a
  function of the types that `ensures` takes, a placeholder, and the proof root exports it as the
  function under the contract. The manifest gives the path after the count of the places,
  `contract=1:lines.Scanner.read`. `contract_path.zig` takes the only function of the path whose C
  types are those of the placeholder, among all the functions of the C. The rewrite puts the jump of
  a stub into the placeholder, `SAPO_STUB_<placeholder>=<function>`. The dispatcher and the C contract
  then stand for the function of the path.
- `llvm_ir_types.zig` compares the Zig types of the two. The LLVM IR of the proofs holds the alias
  `@sapo_contract_function_<proof>`, which leads to the placeholder. The metadata of each function
  names the node of its type, `type: !1170`, and LLVM holds one node for equal types. The driver
  stops with exit status 2 when the nodes differ, or when the IR lacks one of the functions.
- `sapo.Contract` and the proof file refuse at compile time: a spec with no clause, a public
  declaration other than `requires`, `ensures`, `modifies`, `old` and `decreases`, a clause with
  the wrong parameters or result, a `decreases` that gives no unsigned integer or tuple of them, a place that is not a mutable pointer or slice, more than 16 places, `old`
  without `ensures`, two stubs of one function in one proof, the stub of a contract that no proof
  of the file checks, a path with no `ensures`, and a function that is generic, inline or has more than 8 parameters. A stub
  takes a function of Zig's calling convention or C's, and a contract Zig's alone (decision 52). A
  contract that an automatic set checks counts as checked (decision 39).
- The report names DFCC's checks of a function contract: `[modifies]` for a write outside the
  places, and `[contract]` for a second call of the function in one proof, or a recursive call
  that does not pass through the macro, such as a call through a pointer.

- `sapo.std_contracts.find_byte` is a contract by the path `mem.findScalarPos` (decision 65). Its
  `ensures` reads a global of the library, `index`, for the fact that no earlier byte holds the value.
  Its `check` gives that global any value before it calls the function, so no check covers one index
  alone. In a stub, the global has the value that the proof gave it, or 0. Its `loop_invariants` are the
  invariants of the two loops of the search, by the same path (decision 72). The invariant of the loop over
  vectors takes the length of a block from `std.simd.suggestVectorLength`, as the search does.

## 10. Loop invariants

A loop invariant lets CBMC prove a loop for every count of passes (decision 21).

- `sapo.loop_invariant(function, holds, .{ .loop, .values, .modifies, .decreases })` gives a
  `sapo.LoopInvariant`, and a proof lists them in `.loop_invariants`. The proof root exports two
  pointers for each one, `sapo_invariant_function_<proof>_<i>` and
  `sapo_invariant_holds_<proof>_<i>`, and a third, `sapo_invariant_decreases_<proof>_<i>`, for a
  `.decreases`. The manifest gives its loop, values and `.modifies`, and the fields of its
  `.decreases`: 0 for an unsigned integer, the count of a tuple's fields, or nothing for none.
- `sapo.loop_invariant_private(path, holds, options)` names the function by its path (decision 65).
  The proof root exports no pointer to that function, and the manifest gives the path as the last
  part of the invariant. The driver finds the function as it finds the original of
  `sapo.stub_private`, before it reads the C of the loop.
- The driver reads the C names of the two functions from the pointers. `.loop` k names the label
  `zig_loop_<n>` that comes k-th in the function. CBMC numbers the loops of a function in the order
  of their gotos back, so an inner loop comes before the loop that holds it. It also numbers each
  C `for` over the lanes of a vector operation (§3), which `.loop` does not count.
- CBMC takes no loop without a contract inside a loop with one. So `lanes.zig` writes out the lanes of
  each vector operation in the function of each loop invariant, before the driver makes the contracts
  (decision 71). The proofs of that function's invariants run CBMC with
  `--max-field-sensitivity-array-size 0`, so that CBMC does not follow each item of a short array apart.
- A value is a parameter, by its position among the parameters that the C keeps, or a `var` or a
  `const` that the function declares before the loop (§3). The driver refuses a `const` whose local
  the loop writes. The C type of each value must be the C type of the parameter of `holds`.
- `sapo.passes` in `.values` is the counter of a `for` loop (decision 72). `loops_counter.zig` reads it
  from the C, where it has no debug name. The first statement of the loop copies the counter to a second
  local. The last two add 1 to that local and copy it back. The last assignment of the counter before the
  loop sets it to 0. A `while` loop with no safety checks can have the same statements, but a debug name
  follows the assignment of its `var`. For each other loop the driver refuses `sapo.passes`.
- The driver reads the C of `holds` and of `.decreases`, and of each function that they call.
  Each one may write only its own locals, and may not call through a pointer or use an atomic.
  Otherwise the run stops with exit status 2. A write through a local pointer counts as a write of
  a local when each assignment of the pointer gives it the address of a local, at least one does,
  and no statement takes the pointer's own address (decision 47). A function that gives a tuple
  writes its fields that way (§3).
- The contract's `assigns` holds each local that the loop writes, and
  `__CPROVER_object_whole(<value>.ptr)` for each slice of `.modifies`, or
  `__CPROVER_object_whole(<value>)` for each pointer. Its invariant is `<holds>(<values>) != 0`.
- A path of `.modifies`, such as `records.at`, puts the field `t0.at` in `assigns` in place of the
  local `t0` (decision 73). DFCC then gives the other fields no new value, and checks each write of
  the loop and of its callees. `invariants_assigns.zig` follows the path through the C types.
- The invariant also holds the legal values of each value whose C type has more bits than its Zig
  type: a `bool`, an enum, and an integer of an odd width up to 64 bits (decision 62). The library
  writes them in the manifest as ranges, such as `0:1` for a `bool`, and the driver adds `&& ((t1 >=
  0LL && t1 <= 1LL))`. CBMC frees each bit of a local that the loop writes. In a spike, a `bool`
  then held a byte that was neither 0 nor 1.
- A contract with a `.decreases` has `decreases`: `<decreases>(<values>)` for an unsigned integer,
  and `<decreases>(<values>).f0, <decreases>(<values>).f1` and on for a tuple. CBMC compares two
  lists of values field by field, from the first, and checks that each pass lowers the list. It
  checks only that the value falls. A value of `-(long long)t1` fell below 0 in a spike and passed,
  so `sapo.loop_invariant` refuses a signed value at compile time.
- The driver refuses a loop with an invariant that holds a loop with none: CBMC cannot unwind a
  loop inside a loop contract.

A proof with loop invariants, or one that checks a contract (§9), runs five steps, under the
proof's memory limit and its time limit:

1. The driver's `gcc` writes the C after the preprocessor, as §7 says. The driver adds the C contract of a
   function at the end (§9).
2. `goto-cc --target=<architecture>-linux-gnu --function sapo_<proof>` compiles it to a goto
   program. CBMC takes the architecture of a goto program from the program, and goto-cc takes the
   host's unless `--target` names another.
3. `goto-instrument --add-library --function-inline <holds>` inlines each call that `holds` makes, once
   for each function `holds` or `.decreases` of a loop invariant. CBMC's DFCC gives each function that the proof calls a
   parameter for its write set. The call of `holds` in a contract cannot pass one, so a call from
   `holds` to such a function got a nondeterministic write set. In one proof, CBMC then held 7 GiB
   in 2 minutes. `--add-library` gives the program the bodies of CBMC's library before that, so a
   `memcpy` of `holds` is inlined too. The C backend writes one for a slice that becomes a slice of
   constant items. With no body there, `proof_fill_gives_each_byte` of `examples/loop_invariant.zig`
   had no result in 60 s, and it takes 2.3 s with one.
4. `goto-instrument --dfcc sapo_<proof> --apply-loop-contracts --loop-contracts-file <json>` puts
   the contracts on their loops, and `--enforce-contract` checks a function contract (§9).
   `--disable-loop-contracts-side-effect-check` lets the invariant call `holds`, because the driver
   checked that `holds` writes only its own locals. `--dfcc` gives each static variable any value
   when the proof starts, so `--nondet-static-matching '^$'` keeps each one at its first value, as
   in a proof without contracts.
5. CBMC proves the goto program. `--unwindset` bounds the loop of CBMC's library that walks the
   write set of a loop, at the most places of one loop contract and one more, with an unwinding
   assertion. DFCC unwinds its own loops over the places of a function contract.

DFCC's library shows the call of each of its functions in a trace, and hides the return. CBMC's
`memset` does the same. The driver keeps each hidden call and return, and leaves out each
function whose name starts with `__CPROVER_`, so the call trail of a failure holds Zig's calls.

The report gives DFCC's checks Sapo's names: `[loop_invariant]` for the checks before the first
pass and after a pass, `[loop_decreases]` for CBMC's check that a pass lowers the `decreases`
value, of the property class `loop_decreases`, and `[modifies]` for a write outside the
contract's places. A failure of
these checks prints no replay.

## 11. What Sapo does not check

- Code under `@setRuntimeSafety(false)`: Zig writes no check there, so there is no property.
- The paths that a module takes on an architecture other than the one `.architecture` names, or in
  a mode other than Debug. The proofs build each module for that architecture, in Debug, whatever
  target and mode its build names (decision 48).
- Inline assembly other than a barrier: a proof that reaches it fails (§6).
- A path where `sapo.allocator` resizes or remaps memory in place: it refuses each one, so the
  caller allocates new memory and copies (decision 26).
- More loop passes than `.unwind` allows: the unwinding assertion fails instead.
- A value that the `sapo_any` of its type does not make, or that its `sapo_invariant` refuses
  (decision 32).
- A call of an automatic proof whose arguments share memory, or whose argument holds two slices of
  one memory. Each pointer and each slice has memory of its own (decisions 31 and 62).
- Threads, and a proof with an argument.
- A fact of `sapo.forall` or `sapo.exists` past its `len_max`: a longer length fails the proof
  (decision 59).
- A read of undefined memory in a proof without `.undefined_reads`. With it, a read of a pointer
  and of an undefined packed struct (decision 58).
- A NaN that `@intFromFloat` converts. Zig 0.16.0 writes no check of a NaN there, so the
  conversion gives a value and no property fails.
- An 80-bit float: `sapo.any` refuses one (§7).
- The value of a function that CBMC models by bounds alone (§7). A check that reads such a value
  can fail on correct code.
- `@rem` of an 80-bit float. CBMC has no body for `__fmodx`, so a proof that reaches it fails at
  `[no-body]` (§3).
- A math builtin of an `f16` or an `f128`. CBMC has no body for its function, so a proof that
  reaches one fails at `[no-body]` (§3).
- A clause of a contract that writes memory. The clauses run in Zig, outside the function under
  the contract, so DFCC does not check their writes (§9).
- A recursive call of a function under a contract through a pointer. It does not pass through the
  macro, and DFCC refuses it as `[contract]` (§9).
- The end of a recursion whose contract has no `decreases`. The proof holds for each run that
  ends (§9).
- Two calls of the function under a contract in one proof: DFCC checks one call, and refuses the
  second as `[contract]`.
- A recursive call in `holds` to a function that the proof also calls. The inline step stops at
  the recursion, so that call gets a nondeterministic write set (§10).
