//! The lines that the report writes for the automatic sets of the examples: the methods of a type
//! (decision 33), and the arguments that hold slices (decision 62). `checks.zig` reads them.

pub const type_methods = [_][]const u8{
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
    // An enum needs no rule, and a type with none gets one line (decision 62).
    "sapo: automatic_Weekday_is_weekend: PROVED in ",
    "examples/type_methods_counters.zig:77:47: error: [integer_overflow] integer overflow\n",
    "sapo: automatic_Rectangle: skipped, since the type declares no sapo_invariant and no sapo_any, so its 2 functions take no proof\n",
};

pub const slices = [_][]const u8{
    "sapo: automatic_cell_count: skipped, since sapo makes no argument of type automatic_slices_headers.Table\n",
    "sapo: automatic_find: PROVED in ",
    "examples/automatic_slices_headers.zig:21:24: error: [index_out_of_bounds] index out of bounds\n",
    "    input []const automatic_slices_headers.Header = .{ .{ .name = \"",
    " at argument 1 of pseudo_count\n",
    "    sapo.replay(headers_proofs.proof(\"pseudo_count\"), &.{",
    "sapo: automatic_is_permitted: PROVED in ",
    "sapo: automatic_Reader_next: PROVED in ",
    "examples/automatic_slices_headers.zig:54:23: error: [integer_overflow] integer overflow\n",
    "    input automatic_slices_headers.Reader = .{ .bytes = \"",
    " at argument 1 of Reader.take\n",
};
