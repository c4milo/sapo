//! The prelude of the C that CBMC reads: the bodies of the functions that sapo.zig declares
//! `extern`, of the builtins of zig.h, and of the float functions that CBMC has no body for.

const std = @import("std");
const rewrite_floats = @import("rewrite_floats.zig");
const rewrite_remainder = @import("rewrite_remainder.zig");

/// The bodies of the functions that sapo.zig declares `extern`, and of the builtins of zig.h and
/// the float functions that CBMC has no body for. CBMC takes the value of a local that the code never sets as any value,
/// so each `sapo_nondet_` function returns any value.
pub const prelude =
    \\
    \\/* sapo: the bodies of the functions that sapo.zig declares extern. */
    \\bool sapo_nondet_bool(void) { uint8_t byte; bool value = (byte & 1) != 0; return value; }
    \\uint8_t sapo_nondet_u8(void) { uint8_t value; return value; }
    \\uint16_t sapo_nondet_u16(void) { uint16_t value; return value; }
    \\uint32_t sapo_nondet_u32(void) { uint32_t value; return value; }
    \\uint64_t sapo_nondet_u64(void) { uint64_t value; return value; }
    \\uint16_t sapo_nondet_f16(void) { uint16_t value; return value; }
    \\uint32_t sapo_nondet_f32(void) { uint32_t value; return value; }
    \\uint64_t sapo_nondet_f64(void) { uint64_t value; return value; }
    \\uint64_t sapo_nondet_f128(void) { uint64_t value; return value; }
    \\void sapo_assume(bool condition) { __CPROVER_assume(condition); }
    \\void sapo_unrewritten(void) {
    \\  __CPROVER_assert(0, "unrewritten|0|a safety check failed that sapo did not turn into a property");
    \\  __CPROVER_assume(0);
    \\}
++ address_builtins ++ allocator_externs ++ new_memory_extern ++ rewrite_floats.prelude ++ rewrite_remainder.prelude;

/// The builtins that zig.h writes for `@returnAddress()` and `@frameAddress()`, which CBMC has no
/// body for (design §3). Each address is 0, the value that zig.h writes for a C compiler without
/// the builtins (decision 27).
pub const address_builtins =
    \\
    \\/* sapo: the builtins of zig.h for @returnAddress() and @frameAddress() (decision 27). */
    \\void *__builtin_return_address(unsigned int level) { (void)level; return 0; }
    \\void *__builtin_extract_return_addr(void *address) { return address; }
    \\void *__builtin_frame_address(unsigned int level) { (void)level; return 0; }
    \\
;

/// The bodies of the externs of `sapo.allocator` (decision 26): CBMC's `malloc` and `free`, and
/// the size of the object that a pointer points into. CBMC's `malloc` can return null, and a
/// replay cannot make it fail, so `sapo_malloc` assumes that it does not.
pub const allocator_externs =
    \\
    \\/* sapo: the externs of sapo.allocator (decision 26). */
    \\void *malloc(__SIZE_TYPE__ size);
    \\void free(void *pointer);
    \\uint8_t *sapo_malloc(uintptr_t len) { void *memory = malloc(len); __CPROVER_assume(memory != 0); return memory; }
    \\void sapo_free(uint8_t *memory) { free(memory); }
    \\uintptr_t sapo_object_size(uint8_t const *memory) { return __CPROVER_OBJECT_SIZE(memory); }
    \\
;

/// The body of the extern of `sapo.any_new_slice` (decision 32): an object of CBMC's own
/// `__CPROVER_allocate`. CBMC's `malloc` records an object that it may report as a leak, and
/// `__CPROVER_allocate` records none, so the check of leaks does not count this memory.
pub const new_memory_extern =
    \\
    \\/* sapo: the extern of sapo.any_new_slice (decision 32). */
    \\uint8_t *sapo_new_memory(uintptr_t len) { return __CPROVER_allocate(len, 0); }
    \\
;

// Tests.

const testing = std.testing;

test "the prelude gives each builtin of an address, each extern of sapo.allocator and tan a body" {
    for ([_][]const u8{
        "__builtin_return_address(", "__builtin_extract_return_addr(", "__builtin_frame_address(",
        "uint8_t *sapo_malloc(",     "void sapo_free(",                "uintptr_t sapo_object_size(",
        "uint8_t *sapo_new_memory(", "zig_f64 __floatunsidf(",         "double tan(",
    }) |name| {
        const at = std.mem.indexOf(u8, prelude, name) orelse return error.TestUnexpectedResult;
        const line_end = std.mem.indexOfScalarPos(u8, prelude, at, '\n').?;
        try testing.expect(std.mem.endsWith(u8, prelude[at..line_end], "}"));
    }
    // Each failure of an allocation comes from sapo.any, so a replay makes the same choice.
    try testing.expect(std.mem.indexOf(u8, prelude, "malloc(len); __CPROVER_assume(memory != 0);") != null);
}
