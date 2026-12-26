# Sapo guide

This guide holds each feature of Sapo in detail, and the reference of its library and its options.
The [README](../README.md) holds a first proof, the install, and what a proof does not cover.

- [Patterns of proofs](#patterns-of-proofs)
- [Check names](#check-names)
- [Replay a failure](#replay-a-failure)
- [Inputs of a failure](#inputs-of-a-failure)
- [Composite inputs](#composite-inputs)
- [Proofs of private functions](#proofs-of-private-functions)
- [Private declarations of a module](#private-declarations-of-a-module)
- [Automatic proofs](#automatic-proofs)
- [Types that state their values](#types-that-state-their-values)
- [Methods of a type](#methods-of-a-type)
- [Generic functions](#generic-functions)
- [Functions named through declarations](#functions-named-through-declarations)
- [Pointers with a sentinel](#pointers-with-a-sentinel)
- [Floats](#floats)
- [Vectors](#vectors)
- [Long inputs](#long-inputs)
- [Text that a writer formats](#text-that-a-writer-formats)
- [Stubs and contracts](#stubs-and-contracts)
- [Contracts in a set](#contracts-in-a-set)
- [Loop invariants](#loop-invariants)
- [Facts about each item](#facts-about-each-item)
- [Vacuous proofs](#vacuous-proofs)
- [Line coverage](#line-coverage)
- [Alerts on GitHub](#alerts-on-github)
- [The cache of results](#the-cache-of-results)
- [Object bits](#object-bits)
- [Copies of a free length](#copies-of-a-free-length)
- [Reads of undefined memory](#reads-of-undefined-memory)
- [Proofs by name](#proofs-by-name)
- [Modules with a target](#modules-with-a-target)
- [Reference](#reference)
- [Limits](#limits)
- [Speed](#speed)

## Patterns of proofs

The examples of [Proofs of common tasks](../README.md#proofs-of-common-tasks) use these patterns.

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

### A stream that reads split

A socket gives a stream in parts, and a part can end inside a message. A scanner joins the parts. It must give the
same messages, however the reads split the stream
([`examples/split_reads.zig`](../examples/split_reads.zig)):

```zig
/// Joins the parts of each message: a length of two bytes, and then that many bytes.
pub const Scanner = struct {
    buffer: [message_len_max]u8 = undefined,
    have: usize = 0,

    /// Takes bytes from the front of `rest` up to the end of one message, and gives that message.
    /// Gives null when `rest` ends first. The message is good until the next call.
    pub fn next(scanner: *Scanner, rest: *[]const u8) error{TooLong}!?[]const u8 {
        if (!scanner.fill(rest, header_len)) return null;
        const len = std.mem.readInt(u16, scanner.buffer[0..header_len], .big);
        if (len > payload_len_max) return error.TooLong;
        if (!scanner.fill(rest, header_len + len)) return null;
        scanner.have = 0;
        return scanner.buffer[0 .. header_len + len];
    }
```

A proof that runs each split of a stream into reads grows with the stream: two reads of 10 bytes took 87 s. Prove one
call instead, from each state that the scanner can be in. First, state what a state must hold:

```zig
/// Whether the scanner holds the first bytes of `stream`, and they are no whole message. The
/// stream starts at the message that the scanner is in, since no byte before it matters.
fn agrees(scanner: *const Scanner, stream: []const u8) bool {
    if (scanner.have > stream.len or scanner.have >= message_len_max) return false;
    if (index < scanner.have and scanner.buffer[index] != stream[index]) return false;
    inline for (0..header_len) |byte| {
        if (byte < scanner.have and scanner.buffer[byte] != stream[byte]) return false;
    }
    return scanner.have < header_len or scanner.have < whole_len(stream);
}
```

Then prove that one call keeps it, and gives the right message:

```zig
/// One call gives the message at the front of the stream, or takes the whole read. Then the
/// scanner agrees with the rest of the stream. The read ends anywhere.
pub fn proof_next_gives_the_message_of_the_stream() void {
    var storage: [stream_len_max]u8 = undefined;
    const stream: []const u8 = sapo.any_slice(u8, &storage);
    index = sapo.any(usize);
    var scanner: Scanner = .{ .buffer = sapo.any([message_len_max]u8), .have = sapo.any(usize) };
    sapo.assume(agrees(&scanner, stream));
    const held = scanner.have;
    const end = sapo.any(usize);
    sapo.assume(held <= end and end <= stream.len);
    var rest = stream[held..end];
    const message = scanner.next(&rest) catch {
        return sapo.assert(whole_len(stream) > message_len_max, "only a long message is refused");
    } orelse {
        sapo.assert(rest.len == 0 and scanner.have == end, "the scanner took the whole read");
        return sapo.assert(agrees(&scanner, stream), "it holds the start of the message");
    };
    const whole = whole_len(stream);
    sapo.assert(message.len == whole, "the message has its own length");
    if (index < whole) sapo.assert(message[index] == stream[index], "each byte is the stream's");
    sapo.assert(rest.ptr == stream.ptr + whole and rest.len == end - whole, "the rest starts after the message");
    sapo.assert(agrees(&scanner, stream[whole..]), "the scanner is ready for the next message");
    sapo.cover(held == 1 and rest.len > 0, "a read ended in the header, and this one holds more");
}
```

- This is a proof by induction. An empty scanner agrees with each stream, which the example's first proof shows. One
  call from a state that agrees gives the message of the stream, and leaves a state that agrees. So each call of
  each read does.
- `agrees` takes a stream that starts at the message that the scanner is in. No byte before it matters. With the whole
  stream and any start, the proof took ten times as long.
- `index` is any index of a message, so one comparison covers each byte.
- `next` gives one message and has no loop, so the proof needs no invariant. A scanner that calls a handler for each
  message in a loop needs one, and took about 3 minutes for 32 bytes.
- A stream of up to 64 bytes takes 16 s, and one of 128 bytes with messages of up to 34 takes 64 s.

### A message that reads back

A program writes messages, and another one reads them. Each value must read back as it was. Two slips break that: a
text with a zero inside, in a format that ends each text with a zero, and a null that reads back as an empty value
([`examples/round_trip.zig`](../examples/round_trip.zig)).

The writer and the reader each keep the rest of the buffer, and each field sits at the front of it:

```zig
    /// Writes the text, and a zero after it. So a text that holds a zero cannot be written.
    fn text(writer: *Writer, value: []const u8) WriteError!void {
        if (zero_index(value) != null) return error.ZeroInText;
        try writer.text_slip(value);
    }
```

```zig
    fn text(reader: *Reader) ReadError![]const u8 {
        const len = zero_index(reader.rest) orelse return error.TooShort;
        const value = try reader.bytes(len + 1);
        return value[0..len];
    }
```

The proof writes any text to a buffer of any length, reads it back, and requires the same text. It also requires
that the two stop at the same byte:

```zig
/// Whether the reader stopped where the writer did, so that the next field reads back too.
fn level(reader: Reader, writer: Writer) bool {
    return reader.rest.ptr == writer.rest.ptr and reader.rest.len == writer.rest.len;
}
```

```zig
fn check_text(comptime write_text: fn (*Writer, []const u8) WriteError!void) void {
    var text: [field_len_max]u8 = undefined;
    var storage: [buffer_len_max]u8 = undefined;
    const value: []const u8 = sapo.any_slice(u8, &text);
    const buffer = sapo.any_slice(u8, &storage);
    var writer: Writer = .{ .rest = buffer };
    write_text(&writer, value) catch |err| {
        return sapo.assert(err == error.ZeroInText or buffer.len <= value.len, "only a zero or a full buffer is refused");
    };
    var reader: Reader = .{ .rest = buffer };
    const back = reader.text() catch return sapo.assert(false, "the reader takes what the writer wrote");
    sapo.assert(same(back, value), "the text reads back");
    sapo.assert(level(reader, writer), "the reader stops where the writer did");
}
```

- One proof for each kind of field is enough for a message of any length. A field reads back, and both stop at the
  same byte, whatever comes after it. So the next field starts at the same place in both.
- `same` compares one byte, at an index that has any value. A loop over the bytes would cost more.
- The order of the fields is in no proof of one field. A proof of the whole message holds it, and needs only short
  fields.
- Require also what the writer refuses. A writer that refuses each text passes a proof that returns there.

With texts of up to 64 bytes the proof takes 2 s, and with 256 bytes 13 s. The whole message, with two fields of up
to 8 bytes, takes 3 s. With 16 bytes it takes 5 s, and with 32 bytes 30 s.

### Other patterns

- A round trip: encode or format any value, then decode or parse it, and require the value back
  ([`parse_integer.zig`](../examples/parse_integer.zig), [`varint.zig`](../examples/varint.zig)).
- One form for each value: decode any bytes, encode the value again, and require the same bytes.
  This matters when two programs hash or sign the bytes ([`varint.zig`](../examples/varint.zig)).
- Ghost state: keep values that only the proof reads, such as which events the code accepted, and
  assert a property of the order of events
  ([`state_machine.zig`](../examples/state_machine.zig)).
- A precondition as an assertion: a function checks its precondition with `std.debug.assert`. A
  proof that passes any input fails there, and a proof with the matching `sapo.assume` passes
  ([`align.zig`](../examples/align.zig)).
- Code that allocates: give it `sapo.allocator`. Each allocation can fail, so the proof covers each
  path where the code handles `error.OutOfMemory`. CBMC finds a read of memory after its free, a
  double free, and memory that the proof does not free. A path where a second allocation fails is
  where a missing `errdefer` leaks ([`allocator.zig`](../examples/allocator.zig)). A
  `std.heap.FixedBufferAllocator` over an array of the proof gives memory from that array
  ([`memory.zig`](../examples/memory.zig)).
- Code of Zig's standard library: a proof calls a function of `std` as it calls the code of a
  project. [`std_unicode.zig`](../examples/std_unicode.zig) proves a property of
  `std.unicode.utf8ValidateSlice`, and finds a text that makes Zig 0.16.0's
  `std.unicode.calcUtf16LeLen` stop with an index out of bounds.

## Check names

The report names each check that fails:

- A Zig safety check has the name of its panic: `integer_overflow`, `index_out_of_bounds`,
  `unwrap_null`, `unwrap_error`, `unreachable`, `division_by_zero`, `shl_overflow`,
  `shr_overflow`, `shift_too_big`, `integer_out_of_bounds`, `float_to_int_out_of_bounds`,
  `slice_start_after_end`, `sentinel_mismatch`, `inactive_union_field`, `slice_cast_remainder`,
  `cast_to_null`, `incorrect_alignment`, `invalid_error_code`, `exact_division_remainder`,
  `corrupt_switch`, `invalid_enum_value`, `for_len_mismatch`, `copy_len_mismatch`,
  `memcpy_alias`, `noreturn_returned`, and `panic` for a call of `@panic`.
- `invalid_enum_value`, `corrupt_switch` and `invalid_error_code` are checks that Zig's C leaves out
  in part, and Sapo puts them back. `missing_checks` is a function whose checks Sapo cannot read.
  See [Values with no name](#values-with-no-name).
- `assert` is a failed `std.debug.assert` or `sapo.assert`, and `cover` is a `sapo.cover`.
- `undefined` is a read of a byte that `undefined` wrote, in a proof that sets `.undefined_reads`.
  See [Reads of undefined memory](#reads-of-undefined-memory).
- `unwind` is a loop that can run more passes than `.unwind` allows, or a copy of more items than
  `.copy_len_max` allows. See [Copies of a free length](#copies-of-a-free-length).
- `assembly` is inline assembly that Sapo cannot model.
- `bit_cast` is a `@bitCast` of a vector that Sapo cannot write. It is never a failure: the proof that
  reaches it is NOT DECIDED. See [Bit casts of vectors](#bit-casts-of-vectors).
- `no-body` is a call of a function with no body in the C, such as an `extern` function with no
  stub. See [Stubs of extern functions](#stubs-of-extern-functions).
- `leak` is memory of `sapo.allocator` that the proof did not free. The report puts it at the
  line of the proof. It puts each other check that fails inside `sapo.allocator`, such as a
  double free, at the innermost call outside Sapo and Zig's standard library. Each input `bool`
  of the allocator is at that line too, and it is `TRUE` where the allocation fails.
- `requires`, `ensures`, `modifies`, `decreases` and `contract` come from a contract.
- `loop_invariant` and `loop_decreases` come from a loop invariant, and `type_invariant` from the
  rule of a type that a call breaks in an automatic proof.
- `reach` is a `sapo.assert`, or the call of an automatic proof, that no input reaches. It makes
  the proof [vacuous](#vacuous-proofs).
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
`add_replays`, as the step of [Install](../README.md#install) does. `add_replays` takes the
options of `add_proofs`, and runs the tests of the proof file for the host in Debug. The failure
then happens again with Zig's own panic, where a debugger can stop at it.

Sapo writes the call for a proof in `pub const proofs` as `proofs.proof_<name>`. A proof with
stubs prints no replay, since a native test cannot replace a function. A failed check of CBMC's
own, such as a pointer check, prints no replay either, since the native code does not hold that
check.

## Inputs of a failure

The report gives each input of a failure in its own type, then its bits in hexadecimal (decisions
43 and 44). The example finds the one `c_int` that has no negation
([`examples/inputs.zig`](../examples/inputs.zig)):

```zig
/// The magnitude of a value, as C's `abs` gives it. The slip: the least `c_int` has no negation in
/// a `c_int`.
fn magnitude(value: c_int) c_int {
    return if (value < 0) -value else value;
}
```

```text
sapo: proof_magnitude: FAILED, as should_fail expects in 0.33 s, 4 checks, 37 MiB
examples/inputs.zig:11:16: note: [integer_overflow] integer overflow
    input i32 = -2147483648 (0x80000000) at examples/inputs.zig:26
    in magnitude at examples/inputs.zig:11
    in proof_magnitude at examples/inputs.zig:26
```

- A signed input shows its sign. An input of an odd width shows the bits of its width alone. The
  `u7` of `proof_louder` shows as `input u7 = 127 (0x7f)`, and the `i5` of `proof_previous` as
  `input i5 = -16 (0x10)`.
- The report names an integer type by its signedness and its width. So `usize` shows as `u64`, and
  `c_int` as `i32`, on x86-64 and aarch64.
- An integer of more than 64 bits shows as one input, with its whole decimal. The `i100` of
  `proof_refund` shows as `input i100 = -633825300114114700748351602688
  (0x8000000000000000000000000)`.
- The values of separate calls on one line, as `sum(sapo.any(u8), sapo.any(u8))` makes, show on
  one line with no bits: each byte in two hexadecimal digits, as `input u8 (2 values) = 80 81`, and
  each other value in its type. A composite input is one value, as
  [Composite inputs](#composite-inputs) says.
- A `bool` shows as `TRUE` or `FALSE`, with no bits. CBMC gives a `bool` all the bits of a byte,
  and any bit set makes it TRUE.
- A float shows its value, as [Floats](#floats) says.

## Composite inputs

An input of a struct, an array, a slice, an optional, an error union, an enum or a union is one
line of the report, as a Zig value (decision 46). The store of the example refuses a put of its
largest body ([`examples/composite.zig`](../examples/composite.zig)):

```zig
const Method = enum(u8) { get, put, delete };

/// A request to a store of keys of `key_len` bytes.
const Request = struct {
    method: Method,
    key: [key_len]u8,
    /// The size of the body, or null for a request that has no body.
    size: ?u16,
};

/// Whether the store runs `request`. A get runs. A put runs with a body of up to `size_max`
/// bytes. A delete runs on each key but "cfg". The slip: a put of `size_max` bytes does not run.
fn runs(request: Request) bool {
    return switch (request.method) {
        .get => true,
        .put => if (request.size) |size| size < size_max else false,
        .delete => !std.mem.eql(u8, &request.key, "cfg"),
    };
}
```

```text
sapo: proof_put_up_to_the_largest_body_runs: FAILED, as should_fail expects in 0.53 s, 329 checks, 43 MiB
examples/composite.zig:42:16: note: [assert] a put of up to size_max bytes runs
    input composite.Request = .{ .method = .put, .key = "cfg", .size = 512 } at examples/composite.zig:40
    in proof_put_up_to_the_largest_body_runs at examples/composite.zig:42
```

- The line names the type as `@typeName` gives it, which is the name that the Zig compiler gives
  in an error. The name of an anonymous struct holds a number that Zig picks, so give the type of
  an input a name. A tuple and an error set take the names of their fields, as
  `struct { u8, bool }` and `error{Full,ReadOnly}`.
- A struct gives each field by its name. A tuple, an array or a vector gives each element, as
  `.{ 1, 300 }`. A value inside a composite input shows no bits, and the replay test holds them.
- An enum gives its tag, as `.put`. A tag of a non-exhaustive enum that names no field shows as
  `@enumFromInt(7)`. A tagged union gives its tag and its payload, as `.{ .circle = 3 }`, and a tag
  with no payload alone, as `.none`.
- An optional gives its payload or `null`. An error union gives its payload or its error, as
  `error.Full`. A payload of no bits, as of `?void`, shows as `{}`.
- An array or a slice of `u8` gives its bytes as a string literal. A byte that is not printable
  ASCII shows as an escape, as Zig writes it: `"h\n"`, `"\x80"`.
- A slice of `sapo.any_slice`, or of the other slice functions of Sapo, gives its elements up to
  its length alone. The proof reads no element past the length. The slip of `lookup` shows a key
  of one byte:

  ```text
  examples/composite.zig:59:41: note: [assert] the store finds only a whole key
      input []u8 = "c" at examples/composite.zig:58
  ```

- A packed struct gives the value of its backing integer, with its bits, as a scalar input does.
- A type that declares `sapo_any` gives the inputs that its `sapo_any` took, as `sapo_any(3, 9)`.
- A `bool` inside a composite input shows as `true` or `false`, as Zig writes it.

Each proof of [`examples/composite_kinds.zig`](../examples/composite_kinds.zig) fails at one value
of each of its inputs alone. Its report shows an input of each kind above, and the check of the
examples holds each line.

## Proofs of private functions

A proof file can call only the public functions of the files that it imports. To prove a private
function, put the proofs in the file that declares it, in `pub const proofs`
([`examples/private.zig`](../examples/private.zig)):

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
build and `zig test` of the file do not need Sapo, since Zig does not compile `proofs` there. The
file becomes the root of a module, so it cannot import a file above its own directory. The root
file of a module can always hold `proofs`.

## Private declarations of a module

A proof file outside a module can call only the declarations that the module's root exports.
`sapo.private` reads any declaration of a module that `.private_imports` names: a private
function, a constant, a type or a method, in any file of the module
([`examples/private_import.zig`](../examples/private_import.zig)):

```zig
const words_max = sapo.private(text, "text.words_max");
const Word = sapo.private(text, "text.word.Word");
const is_space = sapo.private(text, "text.word.is_space");
const Cursor = sapo.private(text, "text.word.Cursor");
const skip_spaces = sapo.private(text, "text.word.Cursor.skip_spaces");
const word_len_max = sapo.private(text, "text.word.word_len_max");
```

The path takes the form of the path of `sapo.stub_private`: the file inside the module, with a
`.` for each `/` and no `.zig`, then the containers and the name. A method is a declaration of its
type, so a proof calls it as a function: `skip_spaces(&cursor)`. A proof can fill the fields of a
private type, since Zig gives each field to each file:

```zig
    var cursor: Cursor = .{ .bytes = bytes, .place = start };
    skip_spaces(&cursor);
```

Name the import in `.private_imports` of `add_proofs` and of `add_replays`. For an import named
`text` in `.imports`, that is `.private_imports = &.{"text"}`.

The build copies the folder of the module's root file. Each `.zig` file of the copy ends with an
accessor of its own declarations, and the root file also ends with an index of the files. The
proofs and the replay tests build the module from that copy, and so does each module that imports
it. The copy keeps each line of a file at its number, so a report names the module's own file.

- The index takes the longest file name that starts the path. A file thus hides a container of
  the same name in a file of a shorter name.
- A path that no file starts, a name that the file does not declare, and a part that is not a
  type are compile errors. Each one gives the whole path.
- The index imports each `.zig` file of the folder, and Zig parses each one. So each file must
  parse, even one that no proof reads.
- The root file of the module must sit in a folder of its own, not at the top of its build's
  folder. A file of the folder must not hold the text `sapo_private`, which the copy declares.
- The stack trace of a replay test names the file of the copy, at the line of the module's file.
- Automatic proofs of an opened module are those of the module: the walk passes over the names
  that the copy adds.

## Automatic proofs

One declaration proves each public function of a module, for each value of its arguments. Each
proof calls its function once, and fails where a check of the function can fail. Declare a set of
automatic proofs in a proof file ([`examples/automatic.zig`](../examples/automatic.zig)):

```zig
/// A proof of each public function of `automatic_bytes.zig`. The proof of `at` assumes the
/// `requires` of its contract, and checks its `ensures`.
pub const bytes = sapo.automatic(bytes_module, .{ .contracts = &.{at_contract.checked} });
```

The module holds this function, whose sum overflows
([`examples/automatic_bytes.zig`](../examples/automatic_bytes.zig)):

```zig
/// The average of two bytes, rounded down. The slip: `a + b` overflows when the sum passes 255.
pub fn average(a: u8, b: u8) u8 {
    return (a + b) / 2;
}
```

The report names each input after its argument:

```text
sapo: automatic_checksum: PROVED in 0.42 s, 33 checks, 72 MiB
sapo: automatic_average: FAILED in 0.36 s, 14 checks, 72 MiB
examples/automatic_bytes.zig:15:15: error: [integer_overflow] integer overflow
    input u8 = 128 (0x80) at argument 1 of average
    input u8 = 129 (0x81) at argument 2 of average
    in average at examples/automatic_bytes.zig:15
```

- The set makes a proof of each public function of the module, named `automatic_<function>`. An
  alias of an earlier name takes no proof. The set also proves the functions of each enum of the
  module, and of each other type of it that states a rule, as
  [Methods of a type](#methods-of-a-type) shows.
- A file that declares `pub const proofs` declares its sets in that struct. A set outside it is a
  compile error.
- An argument is a value that `sapo.any` gives, a pointer `*T` or `*const T` to one, or a slice
  `[]T` or `[]const T` of up to `.slice_len_max` of them. A `[:s]T` and a `[*:s]T` hold up to
  `.slice_len_max` of them before their sentinel, as
  [Pointers with a sentinel](#pointers-with-a-sentinel) shows. A value can also hold slices, as
  [Arguments that hold slices](#arguments-that-hold-slices) shows. An argument of type
  `std.mem.Allocator` takes `sapo.allocator`, and the proof frees a slice that the function
  returns from it.
- The set proves a generic function for each choice of its types, as
  [Generic functions](#generic-functions) shows. The proof of `larger` is `automatic_larger_u8`.
- The set skips a function that returns `noreturn` or a type, a function with more than 16
  parameters, and a function with a parameter of another type. The report names each one, with
  the reason.
- An error that the function returns is a result, and not a failure.
- A type can state its rule and make its own values, as
  [Types that state their values](#types-that-state-their-values) shows.
- A failed automatic proof fails the run, as each other proof does. Give a function whose caller
  must meet a precondition a contract in `.contracts`, as [Contracts in a set](#contracts-in-a-set)
  shows. The contract of `at` holds its index below the length.
- The replay test of a failure calls `bytes.proof("average")`.
- The proof of `sealed` in the example finds a leak. In this run, its first allocation succeeds
  and the second fails, as the inputs of `sapo.allocator` at the lines of their calls show:

  ```text
  sapo: automatic_sealed: FAILED in 1.39 s, 382 checks, 80 MiB
  examples/automatic_bytes.zig:41: error: [leak] the proof ends with memory that it allocated and did not free
      input []u8 = "\x00\x00\x00\x00" at argument 2 of sealed
      input bool = FALSE at examples/automatic_bytes.zig:42
      input bool = TRUE at examples/automatic_bytes.zig:43
  ```

The options of `sapo.automatic`:

| Option | Default | Meaning |
| --- | --- | --- |
| `.unwind` | 8 | The most passes of each loop. Null lets CBMC unroll each loop until it ends. |
| `.slice_len_max` | 4 | The most elements of each slice that a proof gives a function, and of each pointer with a sentinel before its sentinel. |
| `.exclude` | none | The paths of the functions that take no proof, with each alias of them, such as `average`, `Counter.add` or `last(i16)`. The path of a type excludes each function of the type. A path that the module does not declare is a compile error, and so is an instance that the set does not make. |
| `.contracts` | none | The contracts of functions of the set, each as `<contract>.checked`. The proof of such a function checks its contract, as [Contracts in a set](#contracts-in-a-set) shows. |
| `.types` | `u8` | The types of each `comptime` type parameter and each `anytype` parameter of a generic function. |
| `.types_of` | none | The path of a generic function and its types, in place of `.types`, such as `.{ "last", &.{u8} }`. |
| `.solver`, `.memory_mib`, `.object_bits`, `.undefined_reads`, `.copy_len_max` | as for a proof | The options of each proof of the set, as [Options of a proof](#options-of-a-proof) gives them. |
| `.reach_checks` | `true` | Whether a call or a `sapo.assert` that no input reaches makes a proof of the set fail as `VACUOUS`. |
| `.paths` | `false` | Whether CBMC checks each path of each proof of the set apart. See [Text that a writer formats](#text-that-a-writer-formats). |

A set of a module of the standard library is one line:
`pub const ascii = sapo.automatic(std.ascii, .{});`. For Zig 0.16.0's `std.ascii`, it gave 29
proofs and skipped no function. The 29 proofs took 18 s in all, on a machine of 4 x86-64 cores,
with CBMC 6.11.0 and MiniSat. 26 proofs passed, and 3 failed:

- `lowerString` and `upperString` fail at the `std.debug.assert` of their precondition,
  `output.len >= ascii_string.len`. Give each one a contract that requires it, or exclude it. With
  a contract of each one that also states `modifies` and the length of the result, both proofs
  passed, and so did 28 of the 29.
- `findIgnoreCasePosLinear` overflows at `haystack.len - needle.len` when `needle` is longer
  than `haystack`. The proof takes the name of the deprecated alias that std declares first,
  `indexOfIgnoreCasePosLinear`.
- `orderIgnoreCaseZ` and `boundedOrderIgnoreCaseZ` take `[*:0]const u8`, and both proofs passed.

### Arguments that hold slices

A header holds two strings, so a function of `[]const Header` takes a slice of structs of slices.
The set makes each part of the argument
([`examples/automatic_slices_headers.zig`](../examples/automatic_slices_headers.zig)):

```zig
/// How many headers have a name that starts with a colon. The slip: a name can be empty.
pub fn pseudo_count(headers: []const Header) usize {
    var count: usize = 0;
    for (headers) |header| {
        if (header.name[0] == ':') count += 1;
    }
    return count;
}
```

```text
sapo: automatic_pseudo_count: FAILED in 1.08 s, 93 checks, 72 MiB
examples/automatic_slices_headers.zig:21:24: error: [index_out_of_bounds] index out of bounds
    input []const automatic_slices_headers.Header = .{ .{ .name = ":", .value = "" }, .{ .name = "", .value = "" } } at argument 1 of pseudo_count
```

- The set makes a struct, an optional or a slice whose parts are values and slices. Each slice
  inside has its own length, up to `.slice_len_max`, and memory that no other slice shares.
- The set makes up to 4 levels of structs, optionals and slices. `[]const Header` has 3: the
  slice, the struct and the string. The report names a function with a deeper argument as skipped.
- The set makes no array and no union that holds a slice, and no value that holds a pointer to one
  item or to a function.
- A field gets any value of its type. So a list can get a length above its capacity, which its own
  code never makes, and a proof of a method can then fail. State the rule in a `sapo_invariant`, as
  the next section shows, or name the function in `.exclude`.
- A function that frees such a slice fails, as one that frees a slice argument does, since
  `sapo.allocator` did not give the memory. Prove a `deinit` with a hand proof that allocates.
- Each level multiplies the inputs of a proof. When a proof stops at a limit, give the set a
  smaller `.slice_len_max`. On a machine of 4 x86-64 cores, a proof of up to 2 headers took 2.8 s
  with `std.ascii.eqlIgnoreCase`, and 14 s with `std.mem.eql`, which reads whole words.

## Types that state their values

A struct, an enum or a union can tell Sapo how to make its values, as Kani's `Arbitrary` and
`Invariant` traits do. It declares one or two public functions:

- `pub fn sapo_invariant(value: T) bool` states the rule that each value of the type keeps. It
  can take a `*const T` in place of a `T`. `sapo.any(T)` gives any value in each field, and then
  keeps only the values that the rule takes.
- `pub fn sapo_any() T` makes the values of the type. `sapo.any(T)` calls it, and then keeps the
  values that the rule takes. A type that holds a pointer declares it. So does a type that holds a
  slice, when a hand proof calls `sapo.any(T)`. An automatic set makes its slices, as
  [Arguments that hold slices](#arguments-that-hold-slices) shows.

A range states its rule ([`examples/type_values_ranges.zig`](../examples/type_values_ranges.zig)):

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

- Each function is `pub`, since Zig gives Sapo no private declaration of another file. A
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
optional or an error union. A rule that the call breaks fails the check `[type_invariant]` at the
line of the function ([`examples/type_values.zig`](../examples/type_values.zig)):

```text
sapo: automatic_narrow: FAILED in 0.43 s, 80 checks, 42 MiB
examples/type_values_ranges.zig:27: error: [type_invariant] narrow breaks the invariant of argument 1
    input type_values_ranges.Range = .{ .low = 0, .high = 2147483648 } at argument 1 of narrow
    input u32 = 2147483649 (0x80000001) at argument 2 of narrow
```

The automatic proofs of `width` and `remaining` pass, since the rule keeps each subtraction from
an overflow.

## Methods of a type

The set of a module also proves the public functions of the types that the module declares. It
proves the functions of a type that declares `sapo_invariant` or `sapo_any` (decision 33). Each
method then gets a value that keeps the rule of its type. A counter keeps its count at most its limit
([`examples/type_methods_counters.zig`](../examples/type_methods_counters.zig)):

```zig
/// A counter that stays at most its limit.
pub const Counter = struct {
    count: u8,
    limit: u8,

    pub fn sapo_invariant(counter: Counter) bool {
        return counter.count <= counter.limit;
    }

    pub fn init(limit: u8) Counter {
        return .{ .count = 0, .limit = limit };
    }

    /// The slip: the count can pass the limit.
    pub fn add(counter: *Counter, amount: u8) void {
        counter.count +|= amount;
    }

    /// The counts left. The rule keeps the subtraction from an overflow.
    pub fn left(counter: Counter) u8 {
        return counter.limit - counter.count;
    }
};
```

One set over the module proves the methods of `Counter` and of `Window`
([`examples/type_methods.zig`](../examples/type_methods.zig)):

```zig
pub const counters_proofs = sapo.automatic(counters, .{});
```

```text
sapo: automatic_Counter_init: PROVED in 0.30 s, 32 checks, 37 MiB
sapo: automatic_Counter_add: FAILED in 0.41 s, 66 checks, 41 MiB
examples/type_methods_counters.zig:20: error: [type_invariant] Counter.add breaks the invariant of argument 1
    input type_methods_counters.Counter = .{ .count = 128, .limit = 251 } at argument 1 of Counter.add
    input u8 = 206 (0xce) at argument 2 of Counter.add
sapo: automatic_Counter_left: PROVED in 0.31 s, 45 checks, 37 MiB
```

- The proof of a method takes the path of the method from the module, with `_` for each dot:
  `automatic_Counter_add`. Its replay test calls `counters_proofs.proof("Counter.add")`.
- `.exclude` takes the path of a function, such as `Counter.add`. The path of a type, such as
  `Counter`, excludes each function of the type.
- The walk enters the types inside a type the same way, to a depth of 4. It also enters a struct or
  a union with no rule, but it proves no function of that type. A method of such a type would get
  any value in each field. The report names the type, and counts the functions:

  ```text
  sapo: automatic_Rectangle: skipped, since the type declares no sapo_invariant and no sapo_any, so its 2 functions take no proof
  ```

- An enum needs no rule, since each value that `sapo.any` gives it has a name. The set proves the
  methods of each enum that the module declares, as `Weekday` in the same file. Before decision 62
  it did not. So a method can now fail where its caller must meet a precondition. Give it a contract
  in `.contracts`, or name it in `.exclude`.
- A file whose sets prove nothing stops with exit status 2, after a line for each function and type
  that takes no proof ([`examples/no_proofs.zig`](../examples/no_proofs.zig)).
- The name of a type that the module declares is the name of the module, a dot, and the name of
  the declaration. So `pub const Self = @This();`, a second name of a type, and a type of another
  module take no second proof.
- `sapo_any` and `sapo_invariant` take no proof, since `sapo.any` calls them in each proof of the
  type.
- The walk does not enter an instance of a generic type, such as `pub const Bytes = List(u8);`.
  Its name ends with `List(u8)`, and not with `Bytes`. A set over the instance proves it:
  `pub const bytes = sapo.automatic(List(u8), .{});`. A set over a type proves each function of
  the type, with or without a rule.
- `left` subtracts `count` from `limit`, and its proof passes because of the rule. Without the
  rule, `left` fails at `[integer_overflow]`, and `add` passes.

## Generic functions

A set also proves each generic function of its module, as Kani proves an instance of a generic Rust
function. The set makes an instance of the function for each choice of its types, and proves each
instance (decision 34). The proof file names the types
([`examples/generic.zig`](../examples/generic.zig)):

```zig
/// A proof of each instance of each public function of `generic_items.zig`. `last` takes `u8`
/// alone. Zig refuses `is_even(i16)`, and the set skips it with Zig's error (decision 35).
pub const items = sapo.automatic(@import("generic_items.zig"), .{
    .types = &.{ u8, i16 },
    .types_of = &.{.{ "last", &.{u8} }},
});
```

The module holds this function, which overflows on an empty slice
([`examples/generic_items.zig`](../examples/generic_items.zig)):

```zig
/// The last item of `items`. The slip: an empty slice has no last item, and `items.len - 1`
/// overflows.
pub fn last(comptime T: type, items: []const T) T {
    return items[items.len - 1];
}
```

The report names each instance by its types:

```text
sapo: automatic_is_even_i16: skipped, since Zig refuses it: examples/generic_items.zig:20:12: error: remainder division with 'i16' and 'comptime_int': signed integers and floats must use @rem or @mod
sapo: automatic_midpoint: skipped, since Sapo reads no shape of argument 2
sapo: automatic_last_u8: FAILED in 0.46 s, 52 checks, 42 MiB
examples/generic_items.zig:8:28: error: [integer_overflow] integer overflow
    input []u8 = "" at argument 2 of last(u8)
    in last at examples/generic_items.zig:8
sapo: automatic_last_or_null_u8: PROVED in 0.36 s, 58 checks, 38 MiB
sapo: automatic_last_or_null_i16: PROVED in 0.40 s, 61 checks, 38 MiB
sapo: automatic_is_even_u8: PROVED in 0.31 s, 18 checks, 37 MiB
sapo: automatic_prefix_2_u8: PROVED in 0.35 s, 51 checks, 38 MiB
sapo: automatic_prefix_2_i16: PROVED in 0.35 s, 54 checks, 39 MiB
```

- Each `comptime` parameter of type `type` takes each type of `.types`, and so does each
  `anytype` parameter. An integer `comptime` parameter takes the value 2. The set makes an
  instance for each choice, up to 64 for one function.
- The path of an instance holds its types and its values in their order, as `last(u8)` and
  `prefix(2, i16)`. Its proof takes the path with `_` for each run of other characters than
  letters, digits and `_`: `automatic_prefix_2_i16`. Its replay test calls
  `items.proof("last(u8)")`.
- Zig refuses an instance when its function does not compile for its types, as `is_even(i16)`.
  Zig stops a build at the first instance that it refuses. So the build first compiles each
  instance on its own. The set skips each one that Zig refuses, with Zig's first error
  (decision 35).
- That step compiles each instance with the module graph of the proof file: the root file of each
  module, and its imports. An instance that needs another flag of a module, such as an include
  path of an `@cImport`, gets Zig's error, and the set skips it. When the proof file does not
  compile, the step skips no instance, and the build stops at Zig's error.
- The step runs in each build of a proof file that holds a set. On 4 x86-64 cores, it took 0.8 s
  for a set over `std.math` with `u8`, whose 51 instances it compiled.
- Exclude an instance by its path when it has a precondition, or when you want no proof of it. The
  set makes no instance that it excludes, and the step compiles none.
- `@typeInfo` gives no type to a parameter whose type names an earlier parameter. So the build
  reads the source of each set's module and finds the shape of each such parameter: `T`,
  `[]const T`, `[]T`, `*const T`, `*T` or `?T`, where `T` is a `comptime` type parameter.
- The set skips a function with a parameter of another shape, as `[]const []const T` or
  `@TypeOf(a)`. It also skips a function with a `comptime` parameter that is not an integer, or
  whose integer type cannot hold 2.
- The build finds the module of a set from the proof file: a file that the proof file imports, a
  module of `.imports`, a module of the standard library such as `std.mem`, or a type that one of
  them declares. For a type that the proof file declares, it finds no shapes, and the set skips
  each generic function of the type.
- A function that the module names through a declaration, as `pub const gcd =
  @import("math/gcd.zig").gcd;`, takes the shapes of the function that the declaration names, as
  [Functions named through declarations](#functions-named-through-declarations) says.

## Functions named through declarations

A module can name a function with a declaration in place of `fn`. The build follows the
declaration to the function, and reads the shape of each parameter there (decision 41). The module
of the example names three functions this way
([`examples/aliases_names.zig`](../examples/aliases_names.zig)):

```zig
/// The first item of `items`, or null when it holds none. The function is private, and this public
/// declaration names it.
pub const first_or_null = firstOrNull;

fn firstOrNull(comptime T: type, items: []const T) ?T {
    if (items.len == 0) return null;
    return items[0];
}

/// The count of the items of `items` that equal `value`, from the file of `parts`.
pub const count = parts.count;

/// The value halfway between `low` and `high`, from the same file, through its `@import`.
pub const midpoint = @import("aliases_parts.zig").midpoint;
```

A set with `.types = &.{u8}` proves each one, and `Range.has` of the same file
([`examples/aliases.zig`](../examples/aliases.zig)):

```text
sapo: automatic_first_or_null_u8: PROVED in 0.46 s, 51 checks, 37 MiB
sapo: automatic_count_u8: PROVED in 0.51 s, 62 checks, 39 MiB
sapo: automatic_midpoint_u8: FAILED in 0.37 s, 37 checks, 38 MiB
examples/aliases_parts.zig:15:17: error: [integer_overflow] integer overflow
    input u8 = 128 (0x80) at argument 2 of midpoint(u8)
    input u8 = 129 (0x81) at argument 3 of midpoint(u8)
    in midpoint at examples/aliases_parts.zig:15
sapo: automatic_Range_has_u8: PROVED in 0.37 s, 73 checks, 37 MiB
```

- The build follows a name, a field access and an `@import`, for up to 32 steps
  (`follow_depth_max`). It does not follow a call, as in `pub const parse = Parser(u8).parse;`. A
  generic function that such a declaration names gets no shapes, and the set skips it.
- It reads the declarations of the module, and of each public type of the module to the depth of
  the walk. `Range.has` is a declaration of the type `Range`.
- The build looks up a name of a type in the type, and then at the top level of its file. It reads
  no container between the two.
- The function can be private, as `firstOrNull` is. The proof takes the name of the public
  declaration, so it is `automatic_first_or_null_u8`.
- When two public declarations name one function, the set proves it once, under the first name in
  the module (decision 31). `std.mem` declares `pub const indexOfScalar = findScalar;` before
  `pub fn findScalar`, so its proof is `automatic_indexOfScalar_u8`.
- Sets over 10 modules of std gave 254 proofs in place of 223 with this step. The census is in
  decision 41.

## Pointers with a sentinel

A set also makes an argument of a slice with a sentinel, `[:s]T`, and of a many-item pointer with
one, `[*:s]T`, `const` or not (decision 40). Zig names a C string with these types. The module of
the example holds this function, which copies a C string
([`examples/sentinel_strings.zig`](../examples/sentinel_strings.zig)):

```zig
/// Copies `text` and its 0 to the start of `out`, and gives the count of bytes before the 0, or
/// 0 when `out` is too short. The slip: it checks the room for the bytes and not for the 0.
pub fn copy_terminated(out: []u8, text: [:0]const u8) usize {
    if (out.len < text.len) return 0;
    @memcpy(out[0..text.len], text);
    out[text.len] = 0;
    return text.len;
}
```

The proof of the set finds the slip
([`examples/sentinel.zig`](../examples/sentinel.zig)):

```text
sapo: automatic_copy_terminated: FAILED in 0.59 s, 133 checks, 45 MiB
examples/sentinel_strings.zig:18:8: error: [index_out_of_bounds] index out of bounds
    input []u8 = "\x04\x02\x10\x04" at argument 1 of copy_terminated
    input [:0]u8 = "\x04\x10\x08\x10" at argument 2 of copy_terminated
    in copy_terminated at examples/sentinel_strings.zig:18
```

- The argument holds up to `.slice_len_max` elements before its sentinel, and the sentinel after
  them. The proof gives it storage of one element more. A `[*:s]T` takes the pointer of such a
  slice.
- An element before the sentinel can hold any value, the sentinel's value included. A `[*:0]u8`
  with a 0 before its end is a shorter C string. A `[:0]u8` with a 0 before its end is a value that
  a Zig caller can make. When no caller makes it, give the function a contract that excludes it,
  as [Contracts in a set](#contracts-in-a-set) shows.
- A `[*]T` has no length, and a `[*c]T` can be null. The set skips a function with a parameter of
  either type.
- Each argument of an automatic proof has storage of its own, so no two arguments share memory. A
  call with one buffer in two arguments needs a hand proof. For example, `boundedOrderIgnoreCaseZ`
  of `std.ascii` returns early when its two arguments are the same pointer. Its automatic proof
  gives two pointers that differ, so it does not reach that branch.
- The set skips a generic function with a parameter such as `[:0]const T`, whose shape the build
  does not read, as [Generic functions](#generic-functions) says.

A hand proof takes the same values from the library:

```zig
/// An element before the sentinel may hold the sentinel's value. `length` stops at the first 0,
/// so the proof keeps only the texts with no 0 before their end.
pub fn proof_length_counts_each_byte() void {
    const text = sapo.any_new_sentinel_slice(u8, 0, 4);
    for (text) |byte| sapo.assume(byte != 0);
    sapo.assert(strings.length(text.ptr) == text.len, "the length counts each byte of the text");
}

/// CBMC cannot see that a loop over a text stops at its sentinel, so each proof bounds its loops.
pub const proof_length_counts_each_byte_options: sapo.Options = .{ .unwind = 6 };
```

- `sapo.any_sentinel_slice(T, sentinel, storage)` gives a slice of `storage` with up to
  `storage.len - 1` elements, and `sentinel` after them.
- `sapo.any_new_sentinel_slice(T, sentinel, len_max)` gives one on new memory of `len_max + 1`
  elements, as `sapo.any_new_slice` gives a slice. A type's `sapo_any` can take one.
- The count of passes of `length` depends on an input. Without `.unwind`, CBMC did not end this
  proof in 600 s. A set gives each of its proofs an `.unwind` of 8.

## Floats

Zig's C backend calls a function of compiler-rt for each conversion between an integer and a float,
and for each cast between two float types. CBMC has no body for them, so Sapo gives each one the C
cast as its body (decision 42). CBMC computes the cast as IEEE 754 does, so a proof gets the value
that Zig gives. The example finds a factor that is too large
([`examples/floats.zig`](../examples/floats.zig)):

```zig
/// The byte of a percent from 0 to 100. A NaN is not at least 0, so it gives 0: Zig 0.16.0's check
/// of `@intFromFloat` does not catch a NaN. The slip: 100 times 2.56 is 256, which no `u8` holds.
fn percent_byte(percent: f64) u8 {
    if (!(percent >= 0)) return 0;
    if (percent > 100) return 255;
    return @intFromFloat(percent * 2.56);
}
```

```text
sapo: proof_percent_byte: FAILED in 0.34 s, 4 checks, 37 MiB
examples/floats.zig:14:12: error: [float_to_int_out_of_bounds] integer part of floating point value out of bounds
    input f64 = 100 (0x4059000000000000) at examples/floats.zig:30
    in percent_byte at examples/floats.zig:14
    in proof_percent_byte at examples/floats.zig:30
```

- The report gives the value of a float input, and the bits of a single value (decision 43). A
  value is decimal from a magnitude of 1e-6 up to 1e21, and scientific outside, as `1e300`. It is
  the shortest text that gives back the float, so the largest `f16`, 65504, shows as `65500`, as
  in the example's `proof_largest_f16_plus_32`. The bits show the sign and the payload of a NaN.
- Zig 0.16.0's check of `@intFromFloat` does not catch a NaN. In Debug, `@intFromFloat` of a NaN
  to a `u8` gave 0 natively and 255 in the C, with no panic. So compare a float with its range
  before the conversion, as `!(percent >= 0)` does.
- CBMC models `@sqrt`, `@floor`, `@ceil`, `@trunc`, `@round`, `@abs`, `@min`, `@max` and
  `@mulAdd` exactly. Sapo gives `@rem` an exact body, as
  [The remainder of a float](#the-remainder-of-a-float) says.
- CBMC models `@sin`, `@cos`, `@exp`, `@exp2`, `@log`, `@log2` and `@log10` by bounds: each gives
  any value between two bounds. Sapo gives `@tan` bounds too: NaN for NaN and the infinities, 0
  for 0, and a finite value for each other input. So a check that needs the value of one of these
  can fail on correct code: a proof that `@exp(0)` is 1 fails. Run the replay test of such a
  failure. It runs the code natively, and shows whether the failure is real.
- `sapo.any` makes no value of an 80-bit float, as `f80` and `c_longdouble` on x86-64, and a set
  skips a function with such a parameter. CBMC 6.11.0 computes such a float as a binary128 on
  x86-64. On aarch64 it has no model of the arithmetic or the conversions of one, so a proof that
  reaches them fails at `[no-body]`.
- The math builtins of `f16` and `f128` call functions that CBMC has no body for, such as `__sinh`
  and `sqrtq`. A proof that reaches one fails at `[no-body]`.

### The remainder of a float

`@rem` of a float calls `fmodf`, `fmod`, `fmodq` or `__fmodh`. CBMC 6.11.0's own `fmod` gives 0 for
7 and 3, and CBMC has no body for `fmodq` and `__fmodh`. So Sapo gives each one a body that computes
the remainder exactly, as IEEE 754 states (decision 45). The example wraps an angle into degrees
([`examples/remainder.zig`](../examples/remainder.zig)):

```zig
/// The angle in degrees, from 0 to 360. `@rem` keeps the sign of the angle, so a negative angle
/// takes one turn more. The slip: a small negative remainder plus 360 rounds to 360.
fn wrap_degrees(angle: f32) f32 {
    const turn = @rem(angle, 360.0);
    return if (turn < 0) turn + 360.0 else turn;
}
```

A proof that the result is from 0 to 360 passes. A proof that it is less than 360 fails at a small
negative angle:

```text
sapo: proof_wrap_degrees_below_turn: FAILED, as should_fail expects in 0.69 s, 7 checks, 61 MiB
examples/remainder.zig:26:16: note: [assert] the wrapped angle is less than 360
    input f32 = -1.0844684e-19 (0xa000080c) at examples/remainder.zig:24
    in proof_wrap_degrees_below_turn at examples/remainder.zig:26
```

- The body takes the remainder of the two significands as integers. `__fmodh` takes the remainder
  of its values as `f32` values, which is exact too.
- The body assumes the bounds of its result: its magnitude is less than that of y, and at most that
  of x. Each fmod meets them. With them, CBMC proves a bound of a proof's own at once, as
  `proof_wrap_degrees_bounds` does.
- The remainder of an `f128` costs the most. The example's `proof_seven_rem_three` took 13.7 s and
  1,138 MiB on 4 x86-64 cores, most of it for its `f128`. A search over `f128` values below 10^6
  for a remainder of 0.5 gave no result in 900 s. So such a proof can end NOT DECIDED.
- A proof with `.unwind` still runs each loop of the body to its end. The driver gives each loop
  its count with `--unwindset`.
- `@mod` of a float computes `x - floor(x / y) * y`, as zig.h writes it, with each step rounded.
  LLVM's `@mod` takes a remainder, adds y, and takes a second remainder. So `@mod(-1e-20, 1.0)` gave
  0 with LLVM, and 1 with Zig's own x86-64 backend and with the C. A proof of `@mod` of a float
  checks zig.h's formula.
- `@rem` of an 80-bit float calls `__fmodx`, which CBMC has no body for. A proof that reaches it
  fails at `[no-body]`.

## Vectors

Sapo's fills of an input run in full, whatever `.unwind` says: `any_slice`,
`any_sentinel_slice`, `any_new_slice`, `any_new_sentinel_slice`, and `any` of an array or a vector
(decisions 53 and 67). So `.unwind` bounds the loops of the code under proof alone. Zig's C backend writes
each operation on a `@Vector` as a loop over its lanes, so a proof that reaches one sets `.unwind`
to the count of lanes plus one. A scan of 128 bytes in chunks of 16 needs 17
([`examples/vector.zig`](../examples/vector.zig)):

```zig
/// The bytes at the front of `octets` before the first CR or LF. It compares `chunk_len` bytes at
/// once while that many remain, then one at a time.
fn line_len(octets: []const u8) usize {
    const carriage_returns: Chunk = @splat('\r');
    const line_feeds: Chunk = @splat('\n');
    var at: usize = 0;
    while (at + chunk_len <= octets.len) : (at += chunk_len) {
        const chunk: Chunk = octets[at..][0..chunk_len].*;
        const ends = (chunk == carriage_returns) | (chunk == line_feeds);
        if (std.simd.firstTrue(ends)) |first| return at + first;
    }
    for (octets[at..]) |octet| {
        if (octet == '\r' or octet == '\n') break;
        at += 1;
    }
    return at;
}
```

```zig
/// `line_len` gives the length of the first line: no CR or LF before it, and one at it or the end
/// of the input.
pub fn proof_line_len_finds_the_first_end() void {
    var storage: [input_len_max]u8 = undefined;
    const octets = sapo.any_slice(u8, &storage);
    const len = line_len(octets);
    sapo.assert(len <= octets.len, "the line is inside the input");
    if (len < octets.len) sapo.assert(octets[len] == '\r' or octets[len] == '\n', "the line ends at an end");
    // Any place before the end of the line, so one assert covers each place.
    const place = sapo.any(usize);
    sapo.assume(place < len);
    sapo.assert(octets[place] != '\r' and octets[place] != '\n', "no end comes before the end of the line");
}

pub const proof_line_len_finds_the_first_end_options: sapo.Options = .{ .unwind = chunk_len + 1 };
```

- Before decision 53, this proof needed `.unwind = 129` for the fill of its input. CBMC then
  unrolled the loop of chunks 129 times, where 9 passes are possible. The proof took 44.9 s and
  1,455 MiB, and it now takes about 2.3 s and 120 MiB.
- With `.unwind = 16`, the proof fails at `[unwind]` at the line of the vector operation.
- An assert over each byte before an index needs a loop with a pass for each byte. An assert at
  any place, `sapo.any(usize)` with an `assume` that it is before the index, covers each place
  with no loop.
- A fill of integers of 8, 16, 32 or 64 bits takes a storage of any length. A fill of another type,
  such as a `bool`, an enum or a struct, runs a pass for each element, and fails at `[unwind]` past
  4,096 of them.

### Bit casts of vectors

A fast scan compares many bytes at once, and `@bitCast` gives it a bit for each lane
([`examples/bit_cast.zig`](../examples/bit_cast.zig)):

```zig
    while (at + block_len <= bytes.len) : (at += block_len) {
        const block: Block = bytes[at..][0..block_len].*;
        const equal: u16 = @bitCast(block == wanted);
        if (equal != 0) return at + @ctz(equal);
    }
```

Bit `i` of `equal` is lane `i`. Zig 0.16's C backend gets this cast wrong, and Sapo reads its C. So Sapo
writes the cast as Zig defines it. Before that, a proof could pass for wrong code: `equal <= 1` was
PROVED.

- Sapo writes a cast between a vector of bools, or of integers such as `u4` and `u24`, and one of
  these: an integer or a packed struct of up to 128 bits, an array of bytes, or another vector.
- It does not write a cast to or from another type, such as a float. A proof that reaches one is NOT
  DECIDED:

  ```text
  sapo: proof_a_cast_to_a_float_is_not_decided: NOT DECIDED in 0.45 s, 12 checks, 36 MiB
  examples/bit_cast.zig:95: error: [bit_cast] Sapo cannot write this @bitCast of a vector, which Zig's C gets wrong (not decided)
  ```

- Cast the vector, and not a pointer to it. Zig gives a `@Vector(16, bool)` 2 bytes of memory, and its C
  gives it 16. So a read of a vector of bools through a `*const u16` is wrong in a proof, and Sapo does
  not see it.

### Vectors in a loop with an invariant

A loop with an [invariant](#loop-invariants) can hold vector operations
([`examples/vector_invariant.zig`](../examples/vector_invariant.zig)). This search for a zero byte
compares 16 bytes a pass, as the search of a fast parser does:

```zig
/// The index of the first zero byte at or after `start`, or null. `start` is at most `bytes.len`.
fn find_zero(bytes: []const u8, start: usize) ?usize {
    const zeros: Block = @splat(0);
    var at = start;
    while (bytes.len - at >= block_len) : (at += block_len) {
        const block: Block = bytes[at..][0..block_len].*;
        const equal: u16 = @bitCast(block == zeros);
        if (equal != 0) return at + @ctz(equal);
    }
    while (at < bytes.len) : (at += 1) {
        if (bytes[at] == 0) return at;
    }
    return null;
}
```

The proof checks the [contract](#stubs-and-contracts) of `find_zero` for each start in a slice. The
invariant says that no zero byte is between the start and `at`. It checks one byte, at any place, so
it needs no loop:

```zig
/// Holds before each pass of both loops of `find_zero`.
fn scan_holds(at: usize, bytes: []const u8, start: usize) bool {
    return start <= at and at <= bytes.len and no_zero_between(bytes, start, at);
}

fn bytes_left(at: usize, bytes: []const u8, _: usize) usize {
    return bytes.len - at;
}

/// Checks the contract for each start of a slice of up to 512 bytes.
pub fn proof_search_contract() void {
    var storage: [512]u8 = undefined;
    place = sapo.any(usize);
    search.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize) });
}

pub const proof_search_contract_options: sapo.Options = .{ .solver = .z3, .contract = search.checked, .loop_invariants = &.{
    sapo.loop_invariant(find_zero, scan_holds, .{ .values = &.{ "at", "bytes", "start" }, .decreases = bytes_left }),
    sapo.loop_invariant(find_zero, scan_holds, .{ .loop = 1, .values = &.{ "at", "bytes", "start" }, .decreases = bytes_left }),
} };
```

A parser then takes the stub of the contract in place of the search, as `proof_a_pair_holds_no_zero` of
the example does.

- Choose by the search. From the first byte of the slice, `.unwind` is faster below about 1,024 bytes. From
  any start, use the invariant:

  | Search, 16 bytes a pass | `.unwind` | Loop invariants |
  | --- | --- | --- |
  | From the first byte, 256 bytes | 1.9 s, 97 MiB | 8.4 s, 331 MiB |
  | From the first byte, 1,024 bytes | 15 s, 603 MiB | 14 s, 404 MiB |
  | From the first byte, 2,048 bytes | 100 s, 1,863 MiB | 25 s, 617 MiB |
  | From the first byte, 10,000 bytes | not run | 157 s, 2,192 MiB |
  | From any start, 128 bytes | no result in 85 s | not run |
  | From any start, 1,024 bytes | not run | 54 s, 655 MiB |

- Try `.solver = .z3` for a search with `@bitCast` and `@ctz`. Z3 proved one of 256 bytes in 18 s, CaDiCaL in
  55 s, and MiniSat had no result in a minute.
- `.loop` counts the loops of the source alone, and not the vector operations.
- Each vector operation adds an assignment for each lane, and CBMC checks each assignment against what
  the loop may write. So keep the other work of the parser out of the function of the scan.

## Long inputs

`any_slice` gives each byte of its storage any value in one step (decision 67). So the length of the
input adds little to a proof whose loops have invariants. This reader takes a packet of up to 10,000
bytes, and each record of it has a tag, a length in two bytes, and its content
([`examples/long_input.zig`](../examples/long_input.zig)):

```zig
/// The bytes of content of the records with `tag`.
fn content_len_of(packet: []const u8, tag: u8) error{Truncated}!usize {
    var reader: Reader = .{ .packet = packet };
    var len: usize = 0;
    while (try reader.next()) |record| {
        if (record.tag == tag) len += record.content.len;
    }
    return len;
}
```

```zig
/// The read of any packet of up to 10,000 bytes stays inside it, and ends.
pub const proof_content_len_of_any_packet_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(content_len_of, read_holds, .{ .values = &.{ "reader", "len", "packet" }, .decreases = bytes_left }),
} };
pub fn proof_content_len_of_any_packet() void {
    var storage: [packet_len_max]u8 = undefined;
    const packet = sapo.any_slice(u8, &storage);
    const len = content_len_of(packet, sapo.any(u8)) catch return;
    sapo.assert(len <= packet.len, "the content is inside the packet");
}
```

- The proof takes 9.3 s and 292 MiB.
- A proof over 4,096 free bytes that reads one of them takes 2.4 s and 89 MiB. With a pass for each
  byte, it took 29.5 s and 1,873 MiB.
- The parser of [The search for a byte](#the-search-for-a-byte) proves for each payload of up to 10,000
  bytes in 29 s and 548 MiB.
- The one step serves integers of 8, 16, 32 and 64 bits, signed or not, since each value of their bits
  is legal. Each other type keeps a pass for each element.
- The memory of a loop's passes grows with the square of the length, because CBMC keeps a version of
  the storage for each write. So a long storage of structs still costs much. Give the proof the bytes
  of the input, and let the code make the structs.
- A fill of a part of an array takes more memory than a fill of the whole array, and it grows with the
  square of the length. `any_sentinel_slice` and `any_new_sentinel_slice` leave out the last element, so
  each one is such a fill. The proof above takes 6.4 s and 207 MiB with `any_sentinel_slice`.
- A loop of the code with no invariant still runs a pass for each byte.

## Text that a writer formats

`std.Io.Writer` writes the digits of a number into a buffer, at places that depend on the number.
Then `writeAll` copies them, in a loop of `write` and `drain`. So CBMC models two copies of a
length that depends on an input. As one formula of every path, these copies can run CBMC out of
memory, even for the digits of a `u8`. A proof of `bufPrint` or `Writer.print` then stops at the
memory limit, and the error names `.paths`.

`.paths = true` in the options of a proof, or of an automatic set, makes CBMC check each path
apart, with its option `--paths lifo` (decision 55). On one path the count of digits is a
constant, so each copy has a known length. A header line that `Writer.print` writes into a fixed
buffer ([`examples/formatting.zig`](../examples/formatting.zig)):

```zig
/// Writes the header line of a body of `len` bytes into `buffer`.
fn content_length(buffer: *[line_len_max]u8, len: u16) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    writer.print(name ++ "{d}" ++ line_end, .{len}) catch unreachable;
    return writer.buffered();
}
```

```zig
pub const proof_content_length_options: sapo.Options = .{
    .unwind = 7,
    .paths = true,
};
pub fn proof_content_length() void {
    var buffer: [line_len_max]u8 = undefined;
    const len = sapo.any(u16);
    const line = content_length(&buffer, len);
    sapo.assert(line.len > name.len + line_end.len, "the line holds a digit");
    sapo.assert(std.mem.eql(u8, line[0..name.len], name), "the line starts with its name");
    sapo.assert(std.mem.eql(u8, line[line.len - line_end.len ..], line_end), "the line ends with CRLF");
    // The digits give the length. A check of each digit adds no path, where a branch would.
    var value: u32 = 0;
    for (line[name.len .. line.len - line_end.len]) |digit| {
        sapo.assert(digit -% '0' < 10, "each byte between is a digit");
        value = value * 10 + (digit -% '0');
    }
    sapo.assert(value == len, "the digits give the length");
}
```

- The proof takes 26 s. With no `.paths`, it stops at the memory limit of 4,096 MiB in 20 s.
- The file's other proof has a buffer of four digits. It fails at `[unwrap_error]` for a length of
  10000 or more.
- Each branch on an input doubles the paths that CBMC checks. So the proof checks each byte with
  an assert, which adds no path, and not with an `if` or `std.fmt.parseInt`. The same proof with
  `parseInt` had no result after 600 s.
- The time grows with the digits. `bufPrint` of any `u64` takes 353 s. The proof above, of a
  `u32` length, had no result after 1,500 s.
- A proof with many paths takes much longer with `.paths`: a varint round trip went from 1 s to
  more than 120 s. Leave the option off unless a run stops at the memory limit.
- [Line coverage](#line-coverage) runs CBMC on every path at once for each proof, since its
  coverage of each path apart was not complete.

The times were measured on a machine of 4 x86-64 cores, with CBMC 6.11.0 and MiniSat.

## Stubs and contracts

A stub replaces a function in one proof. The other proofs of the file run the function as it is
([`examples/contract.zig`](../examples/contract.zig)):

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
- A contract can state a recursive function, as [Recursive functions](#recursive-functions)
  shows.
- The clauses run in Zig and must not write memory. Sapo does not check that.
- An automatic set can check a contract too, as [Contracts in a set](#contracts-in-a-set) shows.

### Contracts by path

`sapo.Contract` also takes the path of a function in place of the function. A path names a private
function of another file, or a generic function, as
[`sapo.stub_private`](#stubs-of-private-functions) does. Here a reader takes integers of any width,
and no proof outside its file can name the method
([`examples/contract_by_path_messages.zig`](../examples/contract_by_path_messages.zig)):

```zig
    /// The next integer, high byte first, or null when too few bytes are left.
    fn int(reader: *Reader, comptime Int: type) ?Int {
        const len = @sizeOf(Int);
        if (reader.bytes.len - reader.at < len) return null;
        defer reader.at += len;
        return std.mem.readInt(Int, reader.bytes[reader.at..][0..len], .big);
    }
```

The contract must declare `ensures`, which gives the types of the function: the result, the value of
`old` when the contract declares it, and the parameters
([`examples/contract_by_path.zig`](../examples/contract_by_path.zig)):

```zig
/// `Reader.int` of a `u16` takes two bytes, or none when fewer are left.
const int_contract = sapo.Contract("contract_by_path_messages.Reader.int", struct {
    pub fn requires(reader: *Reader) bool {
        return reader.at <= reader.bytes.len;
    }
    pub fn old(reader: *Reader) usize {
        return reader.at;
    }
    pub fn ensures(result: ?u16, before: usize, reader: *Reader) bool {
        if (result == null) return reader.at == before and reader.bytes.len - before < 2;
        return reader.at == before + 2 and reader.at <= reader.bytes.len;
    }
    pub fn modifies(reader: *Reader) struct { *usize } {
        return .{&reader.at};
    }
});
```

`check`, `checked` and `stub` work as for a function that Zig names:

```zig
pub const proof_payload_is_in_the_bytes_options: sapo.Options = .{
    .unwind = len_max / 2 + 1,
    .stubs = &.{int_contract.stub},
};
```

- A `comptime` parameter is no parameter of the contract. The types of `ensures` choose the instance,
  here the one for `u16`.
- The Zig types must be those of the function. Sapo stops the run with exit status 2 when they
  differ, and names the first type that does. A contract for a `u3` would check 8 of the 256 values
  that a `u8` takes, and its stub would stand for each one.
- Some proof of the file must call the function, or the C does not hold it. The proof that uses the
  stub does.
- When the file calls two instances with the same types, Sapo stops the run. The contract would
  check one of them, and the stub could replace the other.
- A failure in a proof that checks such a contract prints no replay, since a test cannot call the
  function.
- An automatic set takes no contract by a path.

### The search for a byte

Each search of `std.mem` for one byte, such as `findScalar`, `indexOfScalar` and `splitScalar`, calls
`std.mem.findScalarPos`. It compares 16 bytes at a time, and then the last bytes one by one. A proof of
a parser that calls it unwinds all of that at each call. `sapo.std_contracts.find_byte` is a contract of
that function for bytes. This method takes one C string after another
([`examples/std_contracts_messages.zig`](../examples/std_contracts_messages.zig)):

```zig
    /// The next string, without its zero byte.
    pub fn next(strings: *Strings) Error![]const u8 {
        const start = strings.at;
        const end = std.mem.findScalarPos(u8, strings.bytes, start, 0) orelse return error.NoEnd;
        strings.at = end + 1;
        return strings.bytes[start..end];
    }
```

A proof of the file checks the contract, as for a contract that you write
([`examples/std_contracts.zig`](../examples/std_contracts.zig)):

```zig
/// Checks the contract for each slice of up to 40 bytes, each start and each value. These slices
/// take each part of the search. The invariants of its loops make the check of longer slices faster.
pub fn proof_search_contract() void {
    var storage: [40]u8 = undefined;
    find_byte.check(.{ sapo.any_slice(u8, &storage), sapo.any(usize), sapo.any(u8) });
    sapo.cover(find_byte.index == 39, "the check takes the last byte too");
}

pub const proof_search_contract_options: sapo.Options = .{
    .unwind = 17,
    .solver = .cadical,
    .contract = find_byte.checked,
    .loop_invariants = find_byte.loop_invariants,
};
```

`find_byte.loop_invariants` holds the invariants of the two loops of the search (decision 72). With them,
CaDiCaL proves the check for any start of 64 bytes in 72 s, and in 223 s without them. It proves 96 bytes in
249 s. A check of 128 bytes had no result in the 600 s of a run. A check from the first byte alone covers longer slices: 256 bytes take
about 30 s, with no invariant. For a longer search from any start, write the search yourself, as in
[Vectors in a loop with an invariant](#vectors-in-a-loop-with-an-invariant).

The other proofs take the stub, which has no loop. The parser that calls `next` for each setting of a
payload is PROVED for each payload of up to 512 bytes in 7 s, with an invariant of its own loop:

```zig
/// Holds before each pass. `next` can write each field of `strings`, so it says that the bytes are
/// still the payload. Each setting took three bytes: a name of one byte, and two zero bytes.
fn settings_hold(strings: Strings, count: usize, payload: []const u8) bool {
    return strings.bytes.ptr == payload.ptr and strings.bytes.len == payload.len and
        strings.at <= payload.len and count <= strings.at / 3;
}

/// Each pass takes a byte at least, so the loop ends.
fn bytes_left(strings: Strings, _: usize, payload: []const u8) usize {
    return payload.len - strings.at;
}

const settings_invariant = sapo.loop_invariant(messages.count_settings, settings_hold, .{
    .values = &.{ "strings", "count", "payload" },
    .decreases = bytes_left,
});
```

```zig
pub const proof_settings_are_in_the_payload_options: sapo.Options = .{
    .stubs = &.{find_byte.stub},
    .loop_invariants = &.{settings_invariant},
};
```

The contract says that the result is null, or an index of the slice, from the start on, that holds
the value. It also says that no byte before the result holds the value. The stub gives that second fact
for one byte alone, at `find_byte.index`. A proof that needs the fact gives `index` any value first:

```zig
/// A string ends at the first zero byte. `find_byte.index` is any place of it, and holds no zero.
pub fn proof_string_ends_at_its_first_zero() void {
    var storage: [len_max]u8 = undefined;
    const start = sapo.any(usize);
    var strings: Strings = .{ .bytes = sapo.any_slice(u8, &storage), .at = start };
    find_byte.index = sapo.any(usize);
    const string = strings.next() catch return;
    sapo.assert(strings.bytes[start + string.len] == 0, "a zero byte ends the string");
    if (find_byte.index < start or find_byte.index - start >= string.len) return;
    sapo.assert(string[find_byte.index - start] != 0, "the string holds no zero byte");
}

pub const proof_string_ends_at_its_first_zero_options: sapo.Options = .{ .stubs = &.{find_byte.stub} };
```

- The check covers the slices that its proof gives, and Sapo does not compare them with the slices of
  the stub's calls. This is so for each contract. In the example, one check takes each slice of up to 40
  bytes with each start, in 86 s and 2,200 MiB. The other takes up to 256 bytes from the start of
  the slice, in 30 s and 1,500 MiB.
- A free start costs more than a long slice. Up to 64 bytes with any start took 215 s, and up to 1,024
  from the start of the slice took 194 s.
- `check` gives `find_byte.index` any value itself, so the check holds for each byte.
- The check needs an `.unwind` of 17 at least. Set `.solver = .cadical` too: MiniSat had no result for up
  to 40 bytes in five minutes.

### Recursive functions

A contract can state a recursive function. While `check` runs the function, each call of the
function takes the contract's stub, directly or through another function. The stub asserts
`requires`, and gives any result that meets `ensures`. So CBMC checks one level of the recursion
for each input, and the contract covers each depth
([`examples/recursion.zig`](../examples/recursion.zig)):

```zig
/// The end of the value that starts at `position` in `bytes`, or null when the bytes end inside it,
/// when a group is deeper than `depth_max`, or at a byte that is no value.
fn skip(bytes: []const u8, position: usize, depth: u8) ?usize {
    if (position >= bytes.len) return null;
    const tag = bytes[position];
    if (tag < group_open) return position + 1;
    if (tag != group_open) return null;
    return skip_group(bytes, position + 1, depth);
}

/// The end of the group whose values start at `start`, after its close.
fn skip_group(bytes: []const u8, start: usize, depth: u8) ?usize {
    if (depth == depth_max) return null;
    var at = start;
    while (at < bytes.len) {
        if (bytes[at] == group_close) return at + 1;
        at = skip(bytes, at, depth + 1) orelse return null;
    }
    return null;
}
```

`decreases` takes the arguments and gives an unsigned integer or a tuple of them. At each inner
call, the stub asserts that this value is lower than at the call of `check`. A tuple is lower when
its first field that differs is lower. An unsigned value cannot fall forever, so the recursion
ends:

```zig
/// The groups left above `depth`. Each inner call enters one more group, so the value falls.
fn groups_left(bytes: []const u8, position: usize, depth: u8) u8 {
    _ = bytes;
    _ = position;
    return depth_max -| depth;
}

const skip_contract = sapo.Contract(skip, struct {
    pub fn requires(bytes: []const u8, position: usize, depth: u8) bool {
        return position <= bytes.len and depth <= depth_max;
    }
    pub fn ensures(result: ?usize, bytes: []const u8, position: usize, depth: u8) bool {
        _ = depth;
        const end = result orelse return true;
        return position < end and end <= bytes.len;
    }
    pub const decreases = groups_left;
});
```

- A clause that fails at an inner call prints `[requires]` or `[decreases]` at the line of the
  call.
- A contract with no `decreases` proves the function for each run that ends. It shows nothing
  about a run that does not end.
- The proof of `skip` takes any 8 bytes, at any position and depth, in 6 s. The `skip` of a
  protobuf decoder took 42 s for 8 bytes under its contract. A proof of its whole recursion gave
  no result for 5 bytes after 9 minutes.
- A contract proof starts at 10 object bits, 1024 objects ([Object bits](#object-bits)), and
  CBMC's checks of `modifies` hold arrays of that size. At 10 bits, the contract proof of the
  protobuf `skip` took 42 s and 3,400 MiB. At 12 bits, it ran out of 4,000 MiB in 40 s.
- A call through a pointer does not take the stub, and fails as `[contract]`.
- A replay runs the whole recursion, with no stub. A failure at an inner call may not repeat
  there.

### Stubs of private functions

A proof file cannot name a private function of another file in Zig. `sapo.stub_private` names it
by its path: the path of its file inside its module, with a `.` for each `/` and no `.zig`, then
its containers and its name ([`examples/private_stub.zig`](../examples/private_stub.zig)):

```zig
/// Any count that `line_len` can give: at most the length of the text, and at most `width_max`.
fn line_len_bounded(text: []const u8, width_max: usize) usize {
    const len = sapo.any(usize);
    sapo.assume(len <= text.len and len <= width_max);
    return len;
}

const line_len_stub = sapo.stub_private("private_stub_lines.line_len", line_len_bounded);
```

A proof lists the stub in `.stubs`, as it lists one of `sapo.stub`. A loop in a private function
makes each proof of its callers unwind it. A stub with no loop gives each result that the function
can give, and CBMC unwinds nothing for it. To check what the stub assumes, prove the function in
its own file, in `pub const proofs`, or give it a [contract by its path](#contracts-by-path).

- The driver finds the C function of the path. The C holds a function only when a proof calls it,
  and holds no inline function.
- A path that names no C function stops the run with exit status 2. The message gives each
  function of the C whose name is the last part of the path, with its path.
- The C holds a generic function once for each instance. The path names the instance that the proof
  calls, and a proof that calls two instances stops the run.
- The replacement takes the C types of the original: the same parameters and the same result. A
  replacement of other C types stops the run, and the message gives the C types of both.
- `sapo.Contract` takes a path too, and a proof then checks what its stub gives. See
  [Contracts by path](#contracts-by-path).

### Stubs of extern functions

A proof builds no C library, so an `extern` function has no body in the proof's C. CBMC then gives
each call any result and models no write through its pointers, and the proof fails at
`[no-body]` at the call. A stub states what the C function does. `sapo.stub` takes an extern
function as it takes a Zig one, with a replacement of the same type, C's calling convention
included ([`examples/extern_stub.zig`](../examples/extern_stub.zig)):

```zig
/// Any result of `device_read`: -1, or a count of at most `len`. The buffer of each proof already
/// holds any bytes, so the stub writes none. It takes C's calling convention, as the original does.
fn device_read_any(buffer: [*]u8, len: usize) callconv(.c) isize {
    _ = buffer;
    const count = sapo.any(isize);
    sapo.assume(count == -1 or (count >= 0 and @as(usize, @intCast(count)) <= len));
    return count;
}
```

```zig
pub const proof_received_fits_options: sapo.Options = .{ .stubs = &.{sapo.stub(device_read, device_read_any)} };
```

The driver gives the extern function a body that calls the replacement, in that proof alone. A
proof with no stub still fails at `[no-body]`, and its message says to stub the function.

- The stub is all that the proof knows of the C function. A stub that assumes too much hides a
  failure, and no proof checks the stub against the C.
- A stub that writes no memory leaves the pointers' memory as the proof's caller made it. To model
  a write, write `sapo.any` values through the pointer in the stub.
- An extern function has no contract, since no proof can check one against its C.
- A proof that calls a function with no body writes no replay test, since a test needs the C
  library.

## Contracts in a set

An automatic proof calls its function with each value of its arguments. A function whose caller
must meet a precondition then fails where its callers keep it from failing. Give the set the
contract of the function in `.contracts`
([`examples/automatic_contracts.zig`](../examples/automatic_contracts.zig)):

```zig
/// `last` gives the last byte. Its `ensures` finds the slip of the module.
const last_contract = sapo.Contract(buffers.last, struct {
    pub fn requires(items: []const u8) bool {
        return items.len > 0;
    }
    pub fn ensures(result: u8, items: []const u8) bool {
        return result == items[items.len - 1];
    }
});
```

```zig
/// A proof of each function of `automatic_contracts_buffers.zig` under its contract.
pub const set = sapo.automatic(buffers, .{
    .contracts = &.{ copy_contract.checked, last_contract.checked, header_contract.checked },
});
```

The proof of a function with a contract assumes `requires`, and calls the function. Then it checks
`ensures` and `modifies`, as the contract's `check` does. Last, it checks the rule of each value
that the call can change, and frees a slice that the function returns, as each automatic proof
does. The `ensures` of `last` finds the slip of the module, at the line of the function:

```text
sapo: automatic_last: FAILED in 1.33 s, 40 checks, 102 MiB
examples/automatic_contracts_buffers.zig:17: error: [ensures] the result meets the ensures of the contract
    input []u8 = "pK\t\x0b" at argument 1 of last
```

- `.contracts` takes each contract as `<contract>.checked`, as the option `.contract` of a proof
  takes it. The contracts stay in the proof file, so the module needs no Sapo.
- A `requires` that no input of the set meets makes the proof fail as `VACUOUS`. The proof assumes
  `requires` before the reach check of its call. A `.slice_len_max` that is too small for a
  `requires` does this. A header is 8 bytes, and the set gives slices of 4 bytes at most:

  ```text
  sapo: automatic_header_sum: VACUOUS in 0.64 s, 41 checks, 47 MiB
  examples/automatic_contracts_buffers.zig:22: error: [reach] no input reaches the call of header_sum
  ```

- The set checks each contract of `.contracts`, so the other proofs of the file may use its stub.
  The example's `proof_copy_into_a_frame` uses the stub of `copy`.
- A method takes a contract as a function does: `sapo.Contract(Counter.add, ...)`.
- A contract of a function that the set does not prove is a compile error. So is the contract of a
  function that `.exclude` names or that takes no proof, and a second contract of one function.
- An instance of a generic function takes no contract, since `sapo.Contract` takes one function.
  The set proves each instance with a plain call.

## Loop invariants

A loop invariant lets CBMC prove a loop for every count of passes, with no `.unwind`. CBMC checks
that the invariant holds before the first pass, and that each pass keeps it. After the loop, CBMC
knows only the invariant, and that the loop condition is false.

A function `holds` gives the invariant. It takes the values that `.values` names, in that order,
and gives a `bool` ([`examples/loop_invariant.zig`](../examples/loop_invariant.zig)):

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
  the loop. For a `for` loop it also takes `sapo.passes`
  ([Loop invariants of a `for`](#loop-invariants-of-a-for)).
- A loop that calls a method of a `var` may write each field of it, since the method takes a
  pointer. So `holds` must also state the fields that stay the same, such as the slice that a parser
  reads: its `ptr` and its `len` ([The search for a byte](#the-search-for-a-byte)). When the loop
  reads the bytes of the slice, name the fields that it writes
  ([Fields in `.modifies`](#fields-in-modifies)).
- After the loop, each `bool`, enum and integer of an odd width that `.values` names holds a value
  of its type, and `holds` need not say so
  ([`examples/loop_invariant.zig`](../examples/loop_invariant.zig), `proof_light_has_a_name`). C
  keeps these types in more bits than Zig does. So name each one that the loop writes. One that
  `.values` does not name can hold bits that are no value, such as a `bool` that is neither true
  nor false.
- `.modifies` names each slice or pointer whose memory the loop writes. The loop may write only
  its own locals and that memory. Each other write fails as `[modifies]`. It can also name a field
  of a `var` ([Fields in `.modifies`](#fields-in-modifies)).
- `holds` may write only its own locals. Sapo checks its C, and stops with exit status 2 when it
  writes other memory.
- `.decreases` names a function that shows that the loop ends. The next section tells how.
- A loop inside a loop with an invariant needs an invariant of its own. A vector operation needs none
  ([Vectors in a loop with an invariant](#vectors-in-a-loop-with-an-invariant)).
- A function that the loop calls can hold a loop with no invariant, which `.unwind` bounds. The CBMC
  that Sapo's build fetches proves such a loop (decision 66). A `cbmc` 6.11.0 of your own on PATH fails
  each write to a local of the inner loop as `[modifies]`, although the code is correct. With it, give
  the inner loop an invariant too, or give the proof a stub of the function.

A failed invariant prints `[loop_invariant]` at the line of the loop. A proof with loop invariants or a
contract starts at 10 object bits, because CBMC's checks of `modifies` cost about twice as much
with each bit. Sapo runs it again at 12 and 16 bits when it needs more objects
([Object bits](#object-bits)).

### Loop invariants of a `for`

The counter of a `for` loop is no variable of the function. `sapo.passes` in `.values` gives it to
`holds`, as a `usize`: the passes that the loop finished. This function writes a text with two quotes for
each one ([`examples/for_invariant.zig`](../examples/for_invariant.zig)):

```zig
pub fn escape(output: []u8, text: []const u8) []const u8 {
    var len: usize = 0;
    for (text) |byte| {
        if (byte == '\'') {
            output[len] = '\'';
            len += 1;
        }
        output[len] = byte;
        len += 1;
    }
    return output[0..len];
}

/// Holds before each pass: each byte of the text gave one byte or two.
fn escape_holds(passes: usize, len: usize, text: []const u8) bool {
    return passes <= text.len and passes <= len and len <= 2 * passes;
}

const escape_invariant = sapo.loop_invariant(escape, escape_holds, .{
    .values = &.{ sapo.passes, "len", "text" },
    .modifies = &.{"output"},
});
```

- `sapo.passes` is 0 before the first pass, and the length after the last one. So `holds` must say that it
  is at most the length: CBMC does not know it.
- The byte that a pass takes is `text[passes]`. With `for (bytes, 4..) |byte, index|`, `index` is
  `passes + 4`.
- Each `for` loop has it: over one slice or more, over an array, over a range, and with items by pointer.
- A `while` loop has none, and Sapo stops with exit status 2. Name the variable that the loop counts with.
- `holds` takes `sapo.passes` as a `usize`, whatever type the function counts with.

A message of a binary protocol often holds lists: a count, then that many items. A parser writes each item
to an array of its caller, in a `for` loop for each list. The proof wants a fact about each item. An
invariant for one item is enough, when its index takes any value
([`examples/message_lists.zig`](../examples/message_lists.zig)):

```zig
/// Any index. An invariant for this one item holds for each item, since a proof takes every index.
var item: usize = 0;

/// Holds before each pass over the formats: each format that the loop read is 0 or 1.
fn formats_hold(passes: usize, at: usize, payload: []const u8, formats: []u16) bool {
    return at <= payload.len and (item >= passes or item >= formats.len or formats[item] <= 1);
}

/// Holds before each pass over the values: each value that the loop read is in the payload.
fn values_hold(passes: usize, at: usize, payload: []const u8, values: []Value) bool {
    return at <= payload.len and (item >= passes or item >= values.len or is_inside(values[item], payload));
}
```

Each list takes an invariant of its own, and `.loop` counts the loops of the function from 0:

```zig
const parse_invariants = [_]sapo.LoopInvariant{
    sapo.loop_invariant(parse, formats_hold, .{
        .values = &.{ sapo.passes, "at", "payload", "formats" },
        .modifies = &.{"formats"},
    }),
    sapo.loop_invariant(parse, values_hold, .{
        .loop = 1,
        .values = &.{ sapo.passes, "at", "payload", "values" },
        .modifies = &.{"values"},
    }),
};
```

The proof gives `item` any value before it calls `parse`. After the call, it reads the item of that index. Two
lists of up to 16 items, in a payload of up to 256 bytes, take about 25 s.

### Fields in `.modifies`

A path in `.modifies`, such as `records.at`, names a field of a `var`. The loop may then write that field, and no
field of the `var` that no path names. Each other field keeps its value through the loop. CBMC checks each write, so a
loop that writes another field fails as `[modifies]`.

Give a path for a `var` that holds a slice or a pointer, when the loop reads through it. With no path, CBMC gives the
whole `var` any value before the pass that it checks. The slice then points to any memory, and correct code fails.
An equal `ptr` in `holds` does not bring the memory back.

- Give a path for each field that the loop writes: `.modifies = &.{ "scanner.at", "scanner.count" }`.
- A path can name a field of a field, as `parser.records.at` does.
- `holds` need not say that the other fields stay the same.
- Each part of a path is a field of a struct. Sapo refuses an item of an array, a part of an optional, of a slice or
  of a union, and a field behind a pointer. For a parameter such as `scanner: *Scanner`, name `scanner`: the loop may
  then write the whole object.
- A loop inside the loop needs the same paths in its own invariant.

### A second walk of a message

A parser often walks a message twice: once to check each length, and again to give the parts to its caller. The
second walk trusts the first, and has no check of its own
([`examples/second_walk.zig`](../examples/second_walk.zig)):

```zig
/// The records of a payload that `is_valid` took. `next` checks no length again.
pub const Records = struct {
    payload: []const u8,
    at: usize = 0,

    pub fn next(records: *Records) ?[]const u8 {
        const len = records.payload[records.at];
        if (len == 0) return null;
        const start = records.at + 1;
        records.at = start + len;
        return records.payload[start..records.at];
    }
};
```

The invariant of the second loop needs what the first loop saw. No invariant can name that. Ghost state holds it:
for each position, whether the rest of the payload is valid from there.

```zig
/// Ghost state: whether the records from each position to the end of the payload are valid.
var rest_valid: [payload_len_max + 1]bool = undefined;

/// What `rest_valid` holds at a position. It reads `rest_valid` at a later position alone, so each
/// payload has exactly one `rest_valid` that agrees with it.
fn is_rest_valid(payload: []const u8, at: usize) bool {
    if (at >= payload.len) return false;
    const len = payload[at];
    if (len == 0) return at + 1 == payload.len;
    const start = at + 1;
    return len <= payload.len - start and rest_valid[start + len];
}

fn agrees(payload: []const u8, at: usize) bool {
    return rest_valid[at] == is_rest_valid(payload, at);
}
```

The invariant of the first loop says that the rest is valid where the whole payload is. That of the second loop
says that the rest is valid:

```zig
/// Holds before each pass of the check: the rest is valid where the whole payload is.
fn is_valid_holds(at: usize, payload: []const u8) bool {
    return at <= payload.len and rest_valid[at] == rest_valid[0];
}

/// Holds before each pass of the second walk: the rest is valid.
fn longest_holds(records: Records, most: usize, payload: []const u8) bool {
    return records.at < payload.len and rest_valid[records.at] and most < payload.len;
}
```

The proof gives `rest_valid` any values, and assumes that they agree at each position:

```zig
/// The second walk stays inside each payload of up to 64 bytes that the first walk took, and ends.
pub fn proof_longest_of_a_valid_payload() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = sapo.any_slice(u8, &storage);
    rest_valid = sapo.any([payload_len_max + 1]bool);
    sapo.assume(sapo.forall(rest_valid.len, payload.len + 1, payload, agrees));
    if (!is_valid(payload)) return;
    sapo.assert(longest(payload) < payload.len, "a record is shorter than the payload");
}
```

The proof trusts that assumption. When no `rest_valid` can agree with a payload, the proof passes for that
payload and shows nothing. So a second proof makes a `rest_valid` for each payload, from its end:

```zig
/// Makes the `rest_valid` of a payload from its end, so each position reads one that is done.
fn make_rest_valid(payload: []const u8, rest: []bool) void {
    var left: usize = payload.len + 1;
    while (left > 0) : (left -= 1) rest[left - 1] = is_rest_valid(payload, left - 1);
}
```

- Let the definition of a position read later positions alone. Then each payload has exactly one ghost state.
- Keep the second proof. With `!rest_valid[at]` in the definition, the first proof passes, and the second one fails.
- The two proofs take 21 s and 19 s, for each payload of up to 64 bytes. Plain unrolling had no result in 85 s
  for a walk like this one.

`Records` holds the payload beside its position. The loop calls `next`, which takes a pointer to `records`, so
the loop may write each field. `.modifies` names the one field that it does write
([Fields in `.modifies`](#fields-in-modifies)):

```zig
pub const proof_longest_of_a_valid_payload_options: sapo.Options = .{
    .memory_mib = 3072,
    .loop_invariants = &.{
        sapo.loop_invariant(is_valid, is_valid_holds, .{ .values = &.{ "at", "payload" } }),
        sapo.loop_invariant(longest, longest_holds, .{
            .values = &.{ "records", "most", "payload" },
            .modifies = &.{"records.at"},
            .decreases = longest_left,
        }),
    },
};
```

### A second walk of strings

A list of strings needs one step more. Each walk searches for the zero byte that ends a string
([`examples/string_pairs.zig`](../examples/string_pairs.zig)):

```zig
    fn string(settings: *Settings) []const u8 {
        const start = settings.at;
        const end = std.mem.findScalarPos(u8, settings.payload, start, 0).?;
        settings.at = end + 1;
        return settings.payload[start..end];
    }
```

The stub of [`sapo.std_contracts.find_byte`](#the-search-for-a-byte) does not fit here. It gives any result that
the contract allows, and states what the bytes before the result hold for one byte alone. So two searches from one
position can give two results, and the second walk is not the walk that the first one checked.

A second table of ghost state holds the result of each search: the first zero byte from each position on.

```zig
/// Ghost state: the first zero byte from each position on, or the length when there is none.
var zero_at: [payload_len_max + 1]u8 = undefined;

fn first_zero(payload: []const u8, at: usize) usize {
    if (at == payload.len or payload[at] == 0) return at;
    return zero_at[at + 1];
}
```

The table `rest_valid` says whether the rest is valid, as in the section before. Here it takes the end of a name and
of a value from `zero_at`:

```zig
fn is_rest_valid(payload: []const u8, at: usize) bool {
    const name_end: usize = zero_at[at];
    if (name_end >= payload.len) return false;
    if (name_end == at) return at + 1 == payload.len;
    const value_end: usize = zero_at[name_end + 1];
    return name_end < value_end and value_end < payload.len and rest_valid[value_end + 1];
}

/// What the ghost state holds at a position. It reads later positions alone, so each payload has
/// exactly one ghost state that agrees with it.
fn agrees(payload: []const u8, at: usize) bool {
    const zero: usize = zero_at[at];
    return at <= zero and zero <= payload.len and zero == first_zero(payload, at) and
        rest_valid[at] == is_rest_valid(payload, at);
}
```

A stub then gives the search that result, and both walks get it:

```zig
/// The search for a zero byte of the payload, from the ghost state. Two searches from one position
/// give one result.
fn find_zero(payload: []const u8, start: usize, value: u8) ?usize {
    sapo.assert(value == 0, "each search is for a zero byte");
    if (start >= payload.len or zero_at[start] == payload.len) return null;
    return zero_at[start];
}

const search = sapo.stub_private("mem.findScalarPos", find_zero);
```

The invariants of the two loops, and the proof that each payload has a ghost state, follow the section before. One
proof more shows that `find_zero` gives what the search of `std.mem` gives. It takes the stub of the contract, whose
one known byte is now the result of `find_zero`:

```zig
/// `find_zero` gives what the search of `std.mem` gives. The contract says that no byte before the
/// result holds a zero, for the byte at `find_byte.index`. So `index` is the result of `find_zero`.
pub fn proof_find_zero_is_the_search() void {
    var storage: [payload_len_max]u8 = undefined;
    const payload = any_payload(&storage);
    const start = sapo.any(usize);
    const expected = find_zero(payload, start, 0);
    find_byte.index = expected orelse 0;
    const found = std.mem.findScalarPos(u8, payload, start, 0);
    sapo.assert((found == null) == (expected == null), "both find a zero byte, or none does");
    if (found) |at| sapo.assert(at == expected.?, "both find the same zero byte");
}
```

- Keep each of the four proofs. The first one trusts the ghost state and `find_zero`. The others check the two, and
  the contract.
- Give each position of `agrees` its bounds, as `at <= zero` does. Without `name_end < value_end`, a table that the
  loop has not written yet can point back, and the invariant of `make_ghost_state` fails.
- The four proofs take 16 s, 14 s, 4 s and 34 s, for each payload of up to 24 bytes. For 64 bytes, the first two take
  94 s and 28 s with `.solver = .cadical`, and the third one takes 13 s.

### Loop invariants by path

`sapo.loop_invariant` takes the function itself. Two kinds of functions have no name in Zig that a
proof can write: a private function of another file, and an instance of a generic function.
`sapo.loop_invariant_private` takes the path of the function instead, as
[`sapo.stub_private`](#stubs-of-private-functions) does. A scanner often is generic, because it
takes the function that it calls for each piece
([`examples/loop_by_path_records.zig`](../examples/loop_by_path_records.zig)):

```zig
    /// Gives `on_piece` each piece of a record in `bytes`. A record that two reads split arrives in
    /// two pieces.
    pub fn consume(
        scanner: *Scanner,
        bytes: []const u8,
        context: anytype,
        comptime on_piece: fn (@TypeOf(context), []const u8) void,
    ) void {
        var at: usize = 0;
        while (at < bytes.len) {
```

The proof names it by its path ([`examples/loop_by_path.zig`](../examples/loop_by_path.zig)):

```zig
fn add_len_holds(at: usize, bytes: []const u8, context: *u64) bool {
    return at <= bytes.len and context.* <= at;
}
```

```zig
pub const proof_pieces_fit_in_the_read_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant_private("loop_by_path_records.Scanner.consume", add_len_holds, .{
        .values = &.{ "at", "bytes", "context" },
        .modifies = &.{ "scanner", "context" },
        .decreases = add_len_falls,
    }),
} };
```

- `holds` takes the types of the instance that the proof calls, here a `*u64` for `context`.
  `.values` cannot name a `comptime` parameter.
- Two proofs of a file can call two instances of one function. Each proof gives the path a `holds` of
  its own types. A proof that calls two instances itself stops the run with exit status 2.
- A path that names no C function stops the run too, as that of a stub does.

### Loop termination

A loop invariant shows what holds when the loop ends. It does not show that the loop ends. The
option `.decreases` names a function that gives a value. CBMC checks that each pass of the loop
lowers that value, so the loop ends (decision 47).

In [`examples/loop_termination.zig`](../examples/loop_termination.zig), one loop counts the cells
of a grid. When a row ends, `cell` goes back to 0, so `cells - cell` rises. The pair of the rows
left and the cells left in the row falls on each pass:

```zig
fn grid_falls(row: u32, cell: u32, rows: u32, total: u64) struct { u32, u32 } {
    _ = total;
    return .{ rows - row, cells - cell };
}

/// The same pair in the other order, which rises when a row ends.
fn grid_falls_by_cell(row: u32, cell: u32, rows: u32, total: u64) struct { u32, u32 } {
    _ = total;
    return .{ cells - cell, rows - row };
}

pub const proof_count_grid_ends_options: sapo.Options = .{ .loop_invariants = &.{
    sapo.loop_invariant(count_grid, grid_holds, .{ .values = &.{ "row", "cell", "rows", "total" }, .decreases = grid_falls }),
} };
```

- The function takes the values of `holds`, in the same order and of the same types.
- It gives an unsigned integer, or a tuple of 1 to 8 unsigned integers. CBMC compares two tuples
  by their first fields, and by the next fields when those are equal.
- Sapo refuses a signed value at compile time. CBMC checks only that the value falls, and a signed
  value can fall forever. An unsigned value cannot fall below 0, so the loop ends.
- The function may write only its own locals, as `holds` may.
- A pass that does not lower the value fails as `[loop_decreases]` at the line of the loop. With
  `grid_falls_by_cell`, the pass that ends a row fails.

Without `.decreases`, a proof with a loop invariant shows what the loop keeps on each pass. It
does not show that the loop ends.

## Facts about each item

`sapo.forall` gives whether a fact holds at each index below a length, and `sapo.exists` whether it
holds at one index or more ([`examples/quantifier.zig`](../examples/quantifier.zig)). The fact is a
predicate: a function that takes a context and an index, and gives a `bool`. The context is any
value, such as a slice, or a struct when the predicate reads more than one thing:

```zig
/// What a predicate reads: a function in Zig cannot read the locals around it, so the proof gives
/// them as one value.
const Search = struct { items: []const u8, value: u8 };

fn is_value(search: Search, index: usize) bool {
    return search.items[index] == search.value;
}
```

```zig
/// Whether the item is at least the item before it.
fn ascends(items: []const u8, index: usize) bool {
    return index == 0 or items[index - 1] <= items[index];
}
```

The arguments are the most items, the length, the context and the predicate:

```zig
/// Items that ascend, and one of them has the value: the search must find it.
pub fn proof_binary_search_finds_the_value() void {
    var storage: [len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const search: Search = .{ .items = items, .value = sapo.any(u8) };
    sapo.assume(sapo.forall(len_max, items.len, items, ascends));
    sapo.assume(sapo.exists(len_max, items.len, search, is_value));
    const found = binary_search(items, search.value) orelse items.len;
    sapo.assert(found < items.len and is_value(search, found), "the search finds the value");
}
```

- Each one is a `bool`, so it goes in a `sapo.assert`, in a `sapo.assume`, in the `holds` of a loop
  invariant and in a clause of a contract. A replay runs it as CBMC does.
- The most items is a constant of 1,024 at most, `sapo.quantifier_len_max`. The proof needs no
  `.unwind` for it. A loop in the predicate itself counts against `.unwind`, as each loop does.
- A length above the most items fails the proof at the line of the call, so a fact is never
  checked for some of the items alone:

  ```text
  examples/quantifier.zig:90:28: error: [assert] the length of a quantifier is at most its len_max
  ```

- With a length of 0, `forall` is true and `exists` is false.
- With `.paths`, each index makes more paths, and a proof of 12 items had no result in 100 s. A
  proof with `.paths` writes a loop of its own, which returns at the first item.

A loop invariant often states that the items before `index` are done:

```zig
/// Each item before `index` has the value.
fn fill_holds(index: usize, items: []u8, value: u8) bool {
    return index <= items.len and sapo.forall(len_max, index, Search{ .items = items, .value = value }, is_value);
}
```

### A free index for a long slice

Above about 100 items, use one free index first. The proof gives a global any value, and states the
fact at that index alone. CBMC checks each value of the global, so the fact holds at each index:

```zig
/// The free index: the proof gives it any value, and nothing changes it after that.
var chosen: usize = 0;

/// The item at the free index has the value, once the loop has passed it.
fn fill_holds_at_chosen(index: usize, items: []u8, value: u8) bool {
    return index <= items.len and (chosen >= index or items[chosen] == value);
}

/// CBMC checks each value of `chosen`, so the last assertion holds for each item.
pub fn proof_fill_a_long_slice() void {
    var storage: [long_len_max]u8 = undefined;
    const items = sapo.any_slice(u8, &storage);
    const value = sapo.any(u8);
    chosen = sapo.any(usize);
    sapo.assume(chosen < items.len);
    fill(items, value);
    sapo.assert(items[chosen] == value, "each item has the value");
}
```

CBMC proved it for a slice of 512 items in 3.5 s. With `forall` in the invariant and in the
assertion, a slice of 256 items took 63 s.

- The proof sets the global before the code under proof runs, and nothing writes it after that.
- It proves a fact that each pass keeps at one index alone. A pass that needs the fact at another
  index fails as `[loop_invariant]`. `items[index] = items[index - 1]` is one: it needs the fact at
  the index before. There, use `forall`.
- Use it for a fact that the proof checks. In a `sapo.assume` it gives the fact at one index only,
  so CBMC can then fail correct code.

## Vacuous proofs

A proof passes when no input makes one of its checks fail. It also passes when no input reaches
its checks, and then it proves nothing: it is vacuous. An assume that no input meets makes a
vacuous proof. So Sapo puts a reach check before each `sapo.assert`, and before the call of each
automatic proof. A proof that holds a reach check that no input reaches fails as `VACUOUS`.

In this proof the last assume is a slip ([`examples/vacuous.zig`](../examples/vacuous.zig)):

```zig
/// The slip: the last assume is a copy of a line of a proof above the range. No value is below
/// `low` and above `high`, so no input reaches the assert, and the proof fails as VACUOUS.
pub fn proof_below_the_range_is_vacuous() void {
    const value = sapo.any(u8);
    const low = sapo.any(u8);
    const high = sapo.any(u8);
    sapo.assume(low <= high);
    sapo.assume(value < low);
    sapo.assume(value > high);
    sapo.assert(clamp(value, low, high) == low, "a value below the range gives its low end");
}
```

The report names the assert that no input reaches:

```text
sapo: proof_below_the_range_is_vacuous: VACUOUS in 0.26 s, 1 check, 36 MiB
examples/vacuous.zig:21:16: error: [reach] no input reaches this assert: a value below the range gives its low end
```

For an automatic proof, the line is at the function that the proof calls. A `sapo_any` of a type
whose assume no value meets gives such a line
([`examples/vacuous_levels.zig`](../examples/vacuous_levels.zig)):

```text
sapo: automatic_raised: VACUOUS in 0.28 s, 25 checks, 36 MiB
examples/vacuous_levels.zig:19: error: [reach] no input reaches the call of raised
```

- A vacuous proof makes the run exit with status 1, as a proof that fails does.
- A proof that sets `.should_fail`, and that no check fails, writes each such line as a note. The
  line can tell why no check fails.
- A proof that a check fails, or that CBMC did not decide, writes no reach line.
- The count of checks leaves out the reach checks. The report writes no trace of a reach check.
- An assert of the constant false takes no reach check: `sapo.assert(false, "...")` states that
  no input reaches it, as Zig's `unreachable` does. The asserts of Sapo's own code take none
  either.
- A stub jumps over the body of the function that it replaces. So no reach check in that body
  counts, in the proof that holds the stub.
- A `sapo.assert` in a function that several calls share is one check. Its reach check shows
  that some call reaches it.
- A run of [line coverage](#line-coverage) takes no reach check.

`.reach_checks = false` in the options of a proof, or of an automatic set, turns the checks off.
It is for an assert that no input of the proof reaches on purpose, such as an assert in a helper
that several proofs share:

```zig
/// Checks the clamp of one value, for each place of the value. A proof that keeps the value in
/// one place reaches one branch alone.
fn check_clamp(value: u8, low: u8, high: u8) void {
    const result = clamp(value, low, high);
    if (value < low) {
        sapo.assert(result == low, "a value below the range gives its low end");
    } else if (value > high) {
        sapo.assert(result == high, "a value above the range gives its high end");
    } else {
        sapo.assert(result == value, "a value in the range stays");
    }
}

/// No input of this proof reaches the first two asserts of `check_clamp`, on purpose. The
/// option `.reach_checks = false` keeps those asserts from making the proof vacuous.
pub fn proof_inside_the_range() void {
    const value = sapo.any(u8);
    const low = sapo.any(u8);
    const high = sapo.any(u8);
    sapo.assume(low <= value and value <= high);
    check_clamp(value, low, high);
}

pub const proof_inside_the_range_options: sapo.Options = .{ .reach_checks = false };
```

A reach check does not find each vacuous proof:

- A proof with no `sapo.assert`, and an assume that no input meets, takes no reach check. Line
  coverage shows that no input reaches its lines.
- A reach check shows that some input reaches an assert. It does not show that those inputs are
  the ones that the proof means. A `sapo.cover` and line coverage show more.

On 4 x86-64 cores, with an empty cache of results, `zig build examples` took about 101 s with
the reach checks, and about 96 s before them. The examples also gained `examples/vacuous.zig`,
whose 4 proofs run for each architecture.

[Decision 38](decisions.md#38-vacuous-proofs-2026-12-19) records the rulings.

## Line coverage

A proof that passes can check less than it seems. An assume can remove each input that reaches a
branch, and a loop bound can stop a loop before a line. Line coverage shows each line that no input
reaches. Set `.coverage = true` in the options of `add_proofs`.

In this proof the assume removes each byte that is not a digit or a letter
([`examples/coverage.zig`](../examples/coverage.zig)):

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
- The report gives each `.zig` file outside Zig's standard library and outside Sapo.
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

Sapo runs CBMC a second time on each proof, in CBMC's mode of coverage, `--cover location`. On
seven proofs of `examples/`, the second run took about the time of the first
([decision 30](decisions.md#30-line-coverage-of-a-proof-2026-12-18)).

## Alerts on GitHub

GitHub reads SARIF, a JSON format for the results of analysis tools. It shows each result as an
alert, and marks the line in a pull request. Set `.sarif = true` in the options of `add_proofs`, and
the build also writes what fails it to a SARIF file. For `src/codec_proofs.zig` on x86-64, the file
is `zig-out/sarif/codec_proofs.x86_64.sarif`.

A step of the workflow then uploads the folder. It must also run after `zig build verify` fails:

```yaml
jobs:
  verify:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      security-events: write
      actions: read # A private repository needs it.
    steps:
      # The steps that check out the repository and install Zig come first.
      - run: zig build verify
      - uses: github/codeql-action/upload-sarif@v4
        if: ${{ !cancelled() }}
        with:
          sarif_file: zig-out/sarif
```

- A check that fails is an error. A check that CBMC did not decide, a proof with no verdict, a
  vacuous proof, and a proof that passes against its `.should_fail` are each a warning.
- A proof that gives the result it expects adds nothing, and neither does a cover. The report, each
  verdict and the exit status stay as they are.
- The rule of an alert is the [check name](#check-names). Its text is the report's, with the name of
  the proof, the inputs and the replay test. The calls from the proof to the check are its code flow.
- A check outside the project, such as one in Zig's standard library, is at the innermost call in a
  file of the project. The text names the line of the check. The project is the directory of the
  build, less the folders of packages and of built files.
- Each path starts from the nearest folder that holds a `.git`, so the project can be in a folder
  of its repository.
- Upload the file of a run of every proof. A run of [some proofs by name](#proofs-by-name) writes
  the results of those proofs alone.
- Two proof files with the same name in different folders write the same file. Give each one a name
  of its own.
- GitHub takes SARIF for a public repository, and for a private one with GitHub Code Security.

## The cache of results

Sapo keeps the result of each run of CBMC in the project's Zig cache, in
`.zig-cache/sapo/results/`. A later build gives a proof the result that the cache holds, and does
not run CBMC again. The result serves while the C of the proof file and CBMC's arguments for the
proof do not change. The report marks each line that the cache gave:

```text
sapo: proof_midpoint_stays_between: PROVED in 0.28 s, 4 checks, 40 MiB, from the cache
```

- The seconds and the peak are those of the run that the cache keeps.
- The key of a result reads the C of the whole proof file, CBMC's arguments, the bytes of `cbmc` and
  `kissat`, those of `z3` for a proof that chose it, and the version of `zig`. An edit to the proof
  file, or to a file that it imports, can change that C, and each proof of the file then runs again.
  The C holds the options of each proof, so a change to the options of one proof runs each proof of
  the file again too.
- The cache keeps each run that CBMC completed: PROVED, FAILED, or NOT DECIDED by CBMC's own
  checks. It also keeps a run that ran out of objects ([Object bits](#object-bits)). It keeps no
  run that a limit of time or memory stopped, so such a proof runs again in each build.
- When Zig compiles a proof file again, it can give the functions of the C other names, with no
  change to the source. The proofs of the file then run again.
- `.cache = false` in the options of `add_proofs` turns the cache off. The driver run by hand keeps
  no result unless `--cache=<dir>` names a directory.
- The cache removes no file, as Zig's cache removes none. To empty it, remove
  `.zig-cache/sapo/results/`.

On 4 x86-64 cores, a warm `zig build examples` took 21.6 s with the cache, and 1 min 37 s without
it ([decision 36](decisions.md#36-a-cache-of-proof-results-2026-12-19)).

## Object bits

CBMC gives each object of a proof a number in the high bits of a pointer. A proof with 10 object
bits holds 1024 objects. A proof with no contract and no loop invariants takes 16 bits, 65,536
objects. A proof with a contract or loop invariants starts at 10 bits, because CBMC's checks of
`modifies` hold arrays of 2^bits elements, and each bit costs about twice the time and memory.

When CBMC stops with "too many addressed objects", Sapo runs the proof again at 12 bits, then at
16. The table of `examples/object_bits.zig` points at 1100 constants, each an object of its own:

```zig
const cells: [cells_len]*const u32 = blk: {
    @setEvalBranchQuota(4 * cells_len);
    var pointers: [cells_len]*const u32 = undefined;
    for (&pointers, 0..) |*pointer, index| {
        const value: u32 = index;
        pointer.* = &value;
    }
    break :blk pointers;
};

fn cell_at(index: usize) u32 {
    return cells[index].*;
}
```

The proof of `cell_at`'s contract runs out of objects at 10 bits, and proves the contract at 12.
The report ends its line with the bits of the run that it gives:

```text
sapo: proof_cell_contract: PROVED in 11.78 s, 14 checks, 84 MiB, at 12 object bits
sapo: proof_cell_contract_at_12_bits: PROVED in 7.26 s, 14 checks, 84 MiB
```

- The run at 10 bits took 5 s. Set `.object_bits = 12`, as the mark names, and the proof runs
  once.
- A proof's `.object_bits`, the `.object_bits` of `add_proofs` and `--object-bits` set the bits of
  each run, and Sapo runs the proof once.
- The runs share the proof's time limit. Each run keeps the proof's memory limit.
- The cache keeps a run that ran out of objects. A later build reads it, and goes on to the run
  at the next bits.
- At 16 bits, a proof that runs out of objects is NOT DECIDED, with CBMC's message.

At 10 bits, the contracts of `examples/` took 38% to 95% of the time and 39% to 76% of the memory
that they took at 12. The contract proof of a protobuf decoder's `skip` held more than 256 objects,
and ran out of memory in 40 s at 12 bits
([decision 57](decisions.md#57-object-bits-by-retry-2026-12-21)).

## Values with no name

An enum has a name for some numbers of its tag, and an error set holds some errors. Zig checks a
value against them at four places, and panics when no name fits:

- `@enumFromInt`, as `[invalid_enum_value]`.
- `@tagName`, as `[invalid_enum_value]`.
- A `switch` on an enum or a tagged union, as `[corrupt_switch]`.
- `@errorCast`, as `[invalid_error_code]`.

A byte that comes from outside the program is a common source of such a value.
`examples/enum_values.zig` holds a slip at each place. Here no kind has the number 3:

```zig
/// The kinds of a record, as its format numbers them. No kind has the number 3.
const Kind = enum(u8) { data = 1, ack = 2, reset = 4 };
```

```zig
/// The slip: 0 and 3 pass the test, and no kind has them.
fn kind_of_slip(byte: u8) ?Kind {
    if (byte > @intFromEnum(Kind.reset)) return null;
    return @enumFromInt(byte);
}
```

```text
sapo: proof_kind_of_slip_makes_no_kind: FAILED, as should_fail expects in 0.32 s, 1 check, 36 MiB
examples/enum_values.zig:19:12: note: [invalid_enum_value] invalid enum value
    input u8 = 0 (0x0) at examples/enum_values.zig:28
    in kind_of_slip at examples/enum_values.zig:19
    in proof_kind_of_slip_makes_no_kind at examples/enum_values.zig:28
```

`std.enums.fromInt` tests each number, and gives null for one with no name:

```zig
/// The kind that a byte of a record gives, or null for a byte that no kind has.
fn kind_of(byte: u8) ?Kind {
    return std.enums.fromInt(Kind, byte);
}
```

A `@ptrCast` or a `@bitCast` that makes an enum of any byte takes no check in Zig, and none in Sapo.
The check comes at the first `@tagName` or `switch` that reads the value.

Zig 0.16.0's C backend leaves out most of these checks, so the C alone would give PROVED for code
that panics. The build compiles each proof file a second time, to LLVM IR, where Zig writes each
check. Sapo puts them in the C (decision 63).

Both compiles hold the same code. `builtin.zig_backend` is `.stage2_c` in each one, so a proof takes
the branch of Zig's C backend, as `examples/backend.zig` shows. Only `builtin.object_format`
differs: it is `.c` in the C alone. Sapo misses these checks in a branch that only that format
takes.

When Sapo cannot put a check in the C, the proof fails, and the message starts with `sapo cannot`.
Two cases are known:

- An enum whose tag has more than 64 bits fails at each of these places.
- A copy of a `u16` at the place of an `@errorCast` is checked as an error, because C keeps both in
  one type. The place of a call holds the arguments and the fields that the same expression copies.
  Give the `@errorCast` a statement of its own.

## Copies of a free length

A parser copies as many bytes as its input holds. The collector of `examples/copies.zig` takes the
bytes of a message that arrives in pieces:

```zig
    /// Takes the bytes of `piece` that still fit, and gives the rest of the piece.
    fn feed(collector: *Collector, piece: []const u8) []const u8 {
        const taken = @min(piece.len, collector.bytes.len - collector.len);
        @memcpy(collector.bytes[collector.len..][0..taken], piece[0..taken]);
        collector.len += taken;
        return piece[taken..];
    }
```

An input decides how many bytes `feed` copies. CBMC copies them through a new array of that length,
which can take more memory than the limit. With `.copy_len_max`, Sapo copies up to that many items,
one by one:

```zig
/// A message that arrives in two pieces gives the bytes of one that arrives whole.
pub const proof_a_split_changes_nothing_options: sapo.Options = .{ .copy_len_max = piece_max };
pub fn proof_a_split_changes_nothing() void {
```

A longer copy fails, so a limit that is too small cannot hide a fault. With `.copy_len_max = 4` and
a piece of 5 bytes, the report names the copy:

```text
sapo: proof_feed_past_the_limit: FAILED, as should_fail expects in 1.37 s, 93 checks, 71 MiB
examples/copies.zig:21:66: note: [unwind] a copy here can take more items than the proof's .copy_len_max allows
```

- The limit counts items, not bytes. It is for each `@memcpy` and `@memmove` of the proof whose
  length Zig does not know when it compiles, also those in `std`.
- The limit is 1 to 4,096. A larger one takes more memory: a copy into 300 bytes with a limit of 300
  took 175 MiB, and one of 4,095 passed the default `.memory_mib`.
- `.unwind` does not bound these copies, so a proof can set both. In a loop with an
  [invariant](#loop-invariants), the limit bounds the copy of each pass.
- The checks of CBMC's own copy stay: the source is readable, the target is writable, and the two
  parts of a `@memcpy` do not overlap. They fail at the line of the copy.
- MiniSat can take long for such a copy in a loop with an invariant. One proof took 103 s with it, and
  3 s with `.solver = .cadical`.
- A proof with no `.copy_len_max` copies as before. Set it when a proof with such a copy is slow or
  stops at its memory limit.
- Set it also when the source can be one of two objects and one of them has a single byte, such as the
  `""` of `if (is_bound) name else ""`. CBMC's own copy can then give the copied bytes any value. So a
  proof can fail at a claim that is true, and the replay of that failure passes. It proves no claim
  that is false.

## A memset of your own

A module can export a `memset` of its own, one that writes vectors for example. `examples/own_memset.zig`
exports `fill`:

```zig
comptime {
    @export(&fill, .{ .name = "memset" });
}
```

A program then runs `fill` for each `@memset`. A proof does not: Sapo gives `fill` a name of its own in
the C, and each `@memset` takes CBMC's model. The model sets each byte and nothing else, and it has no
loop that `.unwind` must bound. So prove that the function does the same, for each length up to a limit:

```zig
pub const proof_fill_is_a_memset_options: sapo.Options = .{ .unwind = store_len + 1 };
/// `fill` sets each byte of the slice to `value`, and changes no byte after it.
pub fn proof_fill_is_a_memset() void {
```

- The same holds for an exported `memcpy` and `memmove`, and for an `extern` declaration of one of the
  three.
- Without a proof of its own, a slip in the exported function stays unseen: no other proof runs it.
- Another function that a module exports, such as a `strlen`, keeps its name, and each call of that name
  runs the module's function.

## Reads of undefined memory

In Debug, Zig writes the byte 0xaa into memory that a program sets to `undefined`. A read of that
memory gives a value, and no safety check of Zig fails. With `.undefined_reads = true`, Sapo fails
the proof at the read. The parser of `examples/undefined.zig` holds such a slip:

```zig
/// The slip: a message of another kind leaves `length` undefined.
fn parse_header_slip(bytes: [header_len]u8) Header {
    var header: Header = undefined;
    header.kind = bytes[0];
    if (header.kind == kind_sized) header.length = @as(u16, bytes[1]) << 8 | bytes[2];
    return header;
}
```

The function returns the header, and `message_len` reads its length:

```zig
/// The bytes of the message that `header` starts.
fn message_len(header: Header) u32 {
    return header_len + @as(u32, header.length);
}
```

```zig
pub fn proof_header_slip_reads_undefined() void {
    const header = parse_header_slip(sapo.any([header_len]u8));
    sapo.assert(message_len(header) >= header_len, "a message holds its header");
}

pub const proof_header_slip_reads_undefined_options: sapo.Options = .{ .undefined_reads = true, .should_fail = true };
```

The report names the line of the read, and a message whose kind is not 1:

```text
sapo: proof_header_slip_reads_undefined: FAILED, as should_fail expects in 1.55 s, 60 checks, 48 MiB
examples/undefined.zig:36:40: note: [undefined] a read of undefined memory
    input [3]u8 = "\x03\x04\x00" at examples/undefined.zig:42
    in message_len at examples/undefined.zig:36
    in proof_header_slip_reads_undefined at examples/undefined.zig:43
```

A copy of an undefined byte is no failure, and a later read of the copy is one. Sapo follows the
byte through an assignment, `@memcpy`, `@memmove`, a return and an argument. A store over the byte
gives it a value. Memory from an allocator counts too: a read of an element that the code did not
write fails.

- The option is off by default, since code can read an undefined byte and drop the value.
  `.undefined_reads` of `add_proofs`, or `--undefined-reads`, turns it on for each proof that does
  not set it. A proof's own `.undefined_reads = false` leaves the proof out.
- A proof with loop invariants or a contract cannot check these reads. `.undefined_reads = true`
  with one of them is a compile error, and the option of `add_proofs` leaves such a proof out.
- A read of a pointer takes no check: code of `std` sets a pointer to `undefined` on purpose. The
  pointer checks of CBMC fail where the proof uses it.
- A read of an undefined packed struct does not fail, because Zig's C backend writes it as zeros.
- A read whose value the code drops, as `_ = bytes[i];`, does not fail, because the C backend writes
  no read for it.
- An undefined integer that no memory holds does not fail, as the result of a function that runs
  `return undefined;`. An undefined variable or constant is memory, and a read of it fails.
- A constant whose bytes are all 0xaa can count as undefined, because the C backend writes an
  undefined array of bytes and an array of 0xaa bytes as the same text.
- A native test reads 0xaa and does not fail, so an `[undefined]` failure prints no replay.

## Proofs by name

`zig build verify -- <part>` proves only the proofs whose names hold `<part>`, or whose files'
names do. Each run of `add_proofs` in the build takes the arguments after `--`:

```sh
zig build verify -- midpoint
```

- A proof runs when its name holds one of the parts. `-- midpoint` runs the three midpoint proofs
  of `examples/basic.zig`, and `-- midpoint sort` runs those and the proof of the sort.
- A proof also runs when a part is a part of its qualified name: the stem of its file, a dot and
  its name, as `basic.proof_midpoint_stays_between`. The stem is the file's name with no folder
  and no `.zig`. So `-- basic` runs each proof of `examples/basic.zig`, and
  `-- basic.proof_midpoint` runs its three midpoint proofs alone. Zig's test filter reads the
  name of a test the same way, as `basic.test.<name>`.
- The parts narrow `.proofs` of `add_proofs` when it names proofs too.
- Before any run of CBMC, the step `sapo names` reads the proofs of each proof file of the build.
  When a part matches no proof, the step writes the part and exits with status 2, and Zig stops
  the build. So a part with a typo proves nothing and fails:

  ```text
  sapo: no proof of the build matches midpiont
  ```

- A proof file whose proofs hold no part runs no CBMC, and writes one line:

  ```text
  sapo: no proof of examples/architecture.zig matches midpoint
  ```

- `add_replays` gives the parts to Zig's test filter, so its run holds only the tests whose names
  hold a part. A replay test takes the name of its proof, as `replay <proof>`. Zig names a test at
  the top level of a file `<stem>.test.replay <proof>`, so the build writes a part with a dot as
  `<stem>.test.replay <proof>` for the filter. Keep each replay test at the top level of its file:
  a test inside the struct `proofs` takes a name that a part with a dot does not match.
- The step `sapo names` reads the C of each proof file of the build. So the build compiles each
  proof file to C, also a file of a step that the build does not run.
- When two files have the same stem, a part of that stem matches the proofs of both files.
- The driver, run by hand, takes each part as `--name=<part>`, and the stem of its first
  `--module=`.

[Decision 37](decisions.md#37-proofs-named-at-the-command-line-2026-12-19) records the rulings, and
[decision 54](decisions.md#54-proofs-named-by-the-stem-of-their-file-2026-12-21) the names of files.

## Modules with a target

A project's build gives its modules a target and a mode, as `b.standardTargetOptions` and
`b.standardOptimizeOption` give them. Pass such a module in `.imports` as it is. The proofs build
it, and each module that it imports, for the architecture of `.architecture`, in Debug. The replay
tests build it for the host, in Debug. Sapo leaves out the module's own target and mode, so its
`builtin` gives the target and the mode that CBMC models.

`examples/module_target.zig` imports a module that the build makes for 32-bit x86 Linux, in
ReleaseFast. The module reads its target and its mode from `builtin`, and its proofs hold both to
the proofs':

```zig
pub fn proof_module_builds_for_the_proofs_architecture() void {
    sapo.assert(machine.architecture == builtin.cpu.arch, "the module builds for the proofs' architecture");
}

pub fn proof_module_builds_in_debug() void {
    sapo.assert(machine.mode == .Debug, "the module builds in Debug");
}
```

- `.architecture` alone chooses the architecture of the proofs. A project that builds for aarch64
  proves for x86-64 unless `.architecture` says `.aarch64`. The report gives no note when the two
  differ.
- The proofs build each module from a copy with no target and no mode. The copy keeps each other
  setting of the module, such as its C sources and `single_threaded`.
- Sapo's own module stays as it is. A module of the project may import `sapo`, for
  `pub const proofs`.
- The copies hold the imports that each module has when `add_proofs` or `add_replays` runs. Add
  each import to a module before you pass the module to Sapo.

A failure in a module that an import imports prints at the line of that module, as a failure in
the import does. `add_proofs` gives the driver the root file of each module of the graph, so the
driver can map each C line to a Zig line. `examples/module_graph.zig` fails in such a module.

A C name holds no module. Two modules can each hold a file at one path from their roots, with the
same declarations. A failure in one of them can then print at the line of the other.

[Decision 48](decisions.md#48-each-import-builds-for-the-proofs-target-in-debug-2026-12-20)
and [decision 50](decisions.md#50-the-driver-reads-each-module-of-the-import-graph-2026-12-20)
record the rulings.

## Reference

### The library

| Name | What it does |
| --- | --- |
| `sapo.any(T)` | Any value of `T`. See the list below this table. |
| `sapo.any_slice(T, storage)` | Fills `storage` with any values, and gives a slice of it of any length up to `storage.len`. |
| `sapo.any_new_slice(T, len_max)` | A slice of new memory, with any values, of any length up to `len_max`. See [Types that state their values](#types-that-state-their-values). |
| `sapo.any_sentinel_slice(T, sentinel, storage)` | Fills `storage` with any values, and gives a slice of it of any length up to `storage.len - 1`, with `sentinel` after it. See [Pointers with a sentinel](#pointers-with-a-sentinel). |
| `sapo.any_new_sentinel_slice(T, sentinel, len_max)` | A slice of new memory, with any values, of any length up to `len_max`, with `sentinel` after it. |
| `sapo.assume(condition)` | Keeps only the inputs for which `condition` holds. |
| `sapo.assert(condition, "message")` | A property with its own message, of at most 200 bytes. The report writes a byte that is no text as Zig does, `\x1e`. |
| `sapo.cover(condition, "message")` | Reports whether an input reaches this line with `condition` true. |
| `sapo.forall(len_max, len, context, predicate)` | Whether `predicate(context, index)` is true at each index below `len`, for a `len` of at most `len_max`. See [Facts about each item](#facts-about-each-item). |
| `sapo.exists(len_max, len, context, predicate)` | Whether `predicate(context, index)` is true at one index below `len` or more. |
| `sapo.quantifier_len_max` | The most items that `len_max` can name: 1,024. |
| `sapo.allocator` | A `std.mem.Allocator` whose each allocation can fail. CBMC finds a read of freed memory, a double free and a leak. |
| `sapo.replay(proof, values)` | Runs a proof natively with the values of a failure. |
| `sapo.stub(original, replacement)` | Makes a proof call `replacement` in place of `original`, a Zig function or an `extern` one. See [Stubs of extern functions](#stubs-of-extern-functions). |
| `sapo.stub_private(path, replacement)` | Makes a proof call `replacement` in place of the private function of another file that `path` names. See [Stubs of private functions](#stubs-of-private-functions). |
| `sapo.private(module, path)` | The declaration of `module` that `path` names, private or public. The module must be one of `.private_imports`. See [Private declarations of a module](#private-declarations-of-a-module). |
| `sapo.Contract(function, Spec)` | A contract of `requires`, `modifies`, `old`, `ensures` and `decreases`. `function` is a function, or the path of one ([Contracts by path](#contracts-by-path)). It gives `check`, `checked` and `stub`. |
| `sapo.std_contracts.find_byte` | The contract of `std.mem.findScalarPos` for bytes, which each search for one byte calls. It gives `check`, `checked`, `loop_invariants`, `stub` and `index`. See [The search for a byte](#the-search-for-a-byte). |
| `sapo.loop_invariant(function, holds, options)` | The invariant of one loop of `function`, with `.loop`, `.values`, `.modifies` and `.decreases`. |
| `sapo.passes` | A name for `.values`: the passes that a `for` loop finished, as a `usize`. See [Loop invariants of a `for`](#loop-invariants-of-a-for). |
| `sapo.loop_invariant_private(path, holds, options)` | The same for a private or a generic function, which `path` names. See [Loop invariants by path](#loop-invariants-by-path). |
| `sapo.automatic(module, options)` | A set of automatic proofs of the public functions of `module`, of each enum of it, and of each other type of it that states a rule. See [Automatic proofs](#automatic-proofs) and [Methods of a type](#methods-of-a-type). |
| `sapo.AutomaticOptions` | The options of a set of automatic proofs. |
| `sapo.FunctionTypes` | An entry of `.types_of`: the path of a generic function and its types. See [Generic functions](#generic-functions). |
| `sapo.Options` | The options of a proof. |
| `sapo.Solver` | `.minisat`, `.cadical`, `.kissat` or `.z3`. See [Solvers](#solvers). |

`sapo.any(T)` gives:

- for a `bool`, an integer or a vector, each value;
- for a float, each bit pattern, NaN and the infinities included, but for an 80-bit float, which
  is a compile error (see [Floats](#floats));
- for an exhaustive enum, each named value, and for a non-exhaustive enum, each value of its tag;
- for a struct, any value in each field, and for a packed struct, any value of its backing integer;
- for an array, any value in each element;
- for an optional, null or any value;
- for an error union, any value or any error of its set;
- for a tagged union, any field with any value;
- for a struct, an enum or a union that declares `sapo_any`, a value that it makes, and for one
  that declares `sapo_invariant`, only the values that its rule takes.

A pointer, `anyerror` and an untagged union are compile errors. For a pointer, make the storage and
fill it with `any`, take a slice from `any_slice` or `any_sentinel_slice`, or declare `sapo_any` in
the type that holds it.

### Options of a proof

| Option | Default | Meaning |
| --- | --- | --- |
| `.unwind` | none: CBMC unrolls each loop until it ends | The most passes of each loop of the code under proof. A loop that can run more fails at `[unwind]`. Sapo's fills run in full (see [Vectors](#vectors)). |
| `.should_fail` | `false` | The proof must fail. It then prints `note` in place of `error`. |
| `.reach_checks` | `true` | Whether a `sapo.assert` that no input reaches makes the proof fail as `VACUOUS`. |
| `.paths` | `false` | Whether CBMC checks each path apart, with `--paths lifo`. See [Text that a writer formats](#text-that-a-writer-formats). |
| `.solver` | the `.solver` of `add_proofs`, else MiniSat | The solver. CBMC links MiniSat and CaDiCaL, and runs Kissat and Z3 as programs of their own. See [Solvers](#solvers). |
| `.memory_mib` | the `.memory_mib` of `add_proofs`, else 4096 | The MiB of memory that CBMC may hold on the proof. |
| `.stubs` | none | The functions that the proof replaces. |
| `.contract` | none | The contract that the proof checks, as `<contract>.checked`. |
| `.loop_invariants` | none | The invariants of the loops that the proof reaches, at most 16. |
| `.undefined_reads` | the `.undefined_reads` of `add_proofs`, else `false` | Whether a read of a byte that `undefined` wrote fails at `[undefined]`. A proof with loop invariants or a contract cannot set it to `true`. See [Reads of undefined memory](#reads-of-undefined-memory). |
| `.copy_len_max` | none: CBMC's own copy | The most items of each `@memcpy` and `@memmove` whose length Zig does not know, 1 to 4,096. A longer copy fails at `[unwind]`. See [Copies of a free length](#copies-of-a-free-length). |
| `.object_bits` | the `.object_bits` of `add_proofs`, else 16, or 10, 12 and then 16 for a proof with loop invariants or a contract | The bits of a pointer that CBMC gives to the object number. A proof may hold 2^object_bits objects. With no bits set, a proof with loop invariants or a contract runs again at the next bits when it runs out of objects ([Object bits](#object-bits)). |

### Options of `add_proofs` and `add_replays`

| Option | Default | Meaning |
| --- | --- | --- |
| `.root_source_file` | required | The proof file. |
| `.imports` | none | The modules that the proof file imports. The proofs build each one for `.architecture`, and the replay tests for the host, both in Debug. A failure in a module of their graph prints at its Zig line. See [Modules with a target](#modules-with-a-target). |
| `.private_imports` | none | The names of `.imports` whose declarations the proofs read with `sapo.private`. The build gives the proofs a copy of each module, with an accessor in each file. See [Private declarations of a module](#private-declarations-of-a-module). |
| `.proofs` | each proof | The names of the proofs to prove. |
| `.architecture` | `.x86_64` | The architecture that the build compiles the proofs for, and that CBMC models: `.x86_64` or `.aarch64`. |
| `.cbmc` | `cbmc` on `PATH`, else the bundle | The CBMC program: a name on `PATH`, or a path. With none, the build takes `cbmc` from `PATH`, or fetches the bundle of the host when `PATH` holds none. |
| `.kissat` | the bundle's with the CBMC of the bundle, else `kissat` on `PATH`, else the bundle's | The Kissat program, which CBMC runs for each proof whose solver is Kissat. With a `cbmc` of your own and no `kissat` on `PATH`, the build fetches the bundle, whatever solver the proofs choose. With `.kissat = "kissat"` it fetches nothing for Kissat. |
| `.z3` | as `.kissat` | The Z3 program, which CBMC runs for each proof whose solver is Z3. The build takes it as it takes Kissat. |
| `.solver` | MiniSat | The solver of each proof whose options choose none. |
| `.object_bits` | 16, or 10, 12 and then 16 for a proof with loop invariants or a contract | The object bits of each proof whose options set none. A proof takes these bits for each run. |
| `.timeout_seconds` | 600 | The seconds that CBMC may run on one proof. 0 sets no limit. |
| `.jobs` | the count of CPUs | The proofs that CBMC proves at once. |
| `.memory_mib` | 4096 | The MiB that one run of CBMC may hold, for each proof whose options set none. |
| `.memory_total_mib` | half of the machine's memory | The MiB that the runs of CBMC may hold at once. |
| `.coverage` | `false` | Runs CBMC a second time on each proof, and reports each line that no input reaches. See [Line coverage](#line-coverage). |
| `.sarif` | `false` | Also writes what fails the build to a SARIF file, which GitHub shows as alerts. See [Alerts on GitHub](#alerts-on-github). |
| `.undefined_reads` | `false` | The `.undefined_reads` of each proof whose options set none, less each proof with loop invariants or a contract. See [Reads of undefined memory](#reads-of-undefined-memory). |
| `.cache` | `true` | Keeps the result of each run of CBMC in the project's Zig cache, and gives it to a proof whose C and CBMC's arguments did not change. See [The cache of results](#the-cache-of-results). |

`add_replays` reads `.root_source_file`, `.imports` and `.private_imports` alone. The arguments after `--` of
`zig build` narrow the proofs and the tests of both. See [Proofs by name](#proofs-by-name).

## Limits

- CBMC 6.11.0 can lose a write through a pointer that the code makes from an integer. It happens when
  `@ptrFromInt(@intFromPtr(pointer) + 4)` runs on one of two paths. A proof of a false property can then
  pass. A read through the pointer gives any value, so correct code can fail.
  - The CBMC of the two Linux bundles has a change that corrects this.
  - The bundle for macOS and a `cbmc` of your own do not have the change. There, move the pointer with a
    slice or with `pointer + 4`, which Sapo writes in a form that CBMC reads right
    ([`examples/pointer_moves.zig`](../examples/pointer_moves.zig)).
- A loop runs at most `.unwind` passes, and a proof with a longer loop fails at that loop. With no
  `.unwind`, CBMC unrolls each loop until it ends, and a loop whose count depends on an input does
  not end. A loop invariant removes the bound of its loop. Sapo's fills of an input run up to 4,096
  passes, whatever `.unwind` says (decision 53). A fill of integers of 8, 16, 32 or 64 bits has no
  passes (see [Long inputs](#long-inputs)).
- Sapo stops CBMC after 600 s on one proof by default, and reports NOT DECIDED.
  `.timeout_seconds` of `add_proofs` sets another limit.
- By default, a run of CBMC holds at most 4096 MiB. The runs of all of Sapo's builds of one user
  hold at most half of the machine's memory, in slots of 1 GiB that they share. Sapo stops a run
  past its limit and reports NOT DECIDED. Each result line ends with the proof's peak, so set
  `.memory_mib` from it. A proof whose formula does not fit can fit with `.paths`.
- A run of CBMC ends with the `sapo` that started it, and `sapo` ends with its `zig build` (decision 75).
  - On macOS, a `sapo` that gets SIGKILL leaves its runs of CBMC. Each other signal ends them.
  - When only `zig` is stopped, Zig's build runner goes on. A step of `add_proofs` that it starts after
    that runs to its end.
- A proof file holds any count of proofs. Its compile takes longer for each proof: a file of 550
  proofs took 11 s to compile to C, on a machine of 4 x86-64 cores. Zig refused one declaration of
  options that held 1000 stubs, and took 500.

## Speed

The solver's time grows fast with the inputs that a proof leaves free, and with each product of
two free values. Some measured times:

- A proof that holds a UTF-8 check to a simpler one took 3 s at 8 bytes, 42 s at 16, and
  351 s at 24.
- The parser of [`parse_integer.zig`](../examples/parse_integer.zig), held to its reference over
  each text of up to 11 bytes in a `u32`, took 150 s. Over each text of up to 6 bytes in a `u16`, it
  takes 1 s.
- A proof that compared a product of two free `u32` values with the same product in a `u64` had not
  ended after 4 minutes. Under CaDiCaL it took 5.4 s, and under Kissat and Z3 1.0 s. With a fixed
  record size, as [`bounds.zig`](../examples/bounds.zig) has it, the proof takes under 1 s.

The parser times and the product times were measured on a machine of 4 x86-64 cores, with CBMC
6.11.0, and with MiniSat where the text names no solver.

So fix a length or an operand where the code allows it. A length that the proof leaves free makes
each index a choice among all the bytes. On a slow proof, try each [solver](#solvers).

### Solvers

`.solver` of a proof's options, or of `add_proofs`, chooses the program that decides the proof.
One solver can be much faster than another on one proof:

- `.minisat`, the default, is the fastest on most of Sapo's examples.
- `.cadical` and `.kissat` are SAT solvers too. They can be faster on a proof that takes MiniSat
  minutes.
- `.z3` is an SMT solver. The others read each product as single bits, and Z3 reads it as a product.
  So Z3 proves that two forms of one product are equal, such as `a *% b` and `b *% a`.

[`solvers.zig`](../examples/solvers.zig) proves that a polynomial written with two products has the
value of the one written with three:

```zig
/// The value of a polynomial of degree 2, with two products in place of three.
fn polynomial(x: u32, a: u32, b: u32, c: u32) u32 {
    return (a *% x +% b) *% x +% c;
}

/// No SAT solver had a result in 30 s. Z3 reads each product as a product, and not as bits.
pub fn proof_polynomial_has_its_value() void {
    const x = sapo.any(u32);
    const a = sapo.any(u32);
    const b = sapo.any(u32);
    const c = sapo.any(u32);
    sapo.assert(polynomial(x, a, b, c) == a *% x *% x +% b *% x +% c, "both forms give one value");
}

pub const proof_polynomial_has_its_value_options: sapo.Options = .{ .solver = .z3 };
```

MiniSat, CaDiCaL and Kissat had no result for this proof in 30 s, and Z3 takes 0.6 s.

Z3 is no better choice for each proof. On Sapo's examples it took 1.7 times MiniSat's time, and it
had no result in 20 s for 6 proofs of 107. `value * percent / 100 <= value` took MiniSat 2 s, and Z3
had no result in 30 s. No solver of the four had a result in 30 s for a proof that a quotient times
the divisor plus the remainder gives the value back.

CBMC 6.11.0 can stop when it reads memory of a size that the proof leaves free back from Z3. The
verdict is then `NOT DECIDED`, with `invariant violation report` in the text from CBMC. Correct code
can get it too, most often with `.undefined_reads`. The CBMC of the bundle has a change that
corrects this. With another `cbmc`, on `PATH` or in `.cbmc`, another solver gives the verdict.

The same example holds each solver to the overflow of `+`, `-` and `*` for integers of 32, 64 and
128 bits. A solver that gives a wrong answer there fails `zig build examples`.
