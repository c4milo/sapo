//! Reads the proofs and their options from the C of a proof build. The proof root exports the
//! manifest that `sapo.manifest` writes as `sapo_manifest`. The C backend writes an array of
//! fewer than 4096 bytes as one string literal, and a longer one as a list of characters.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Solver = @import("cbmc.zig").Solver;

pub const Proof = struct {
    name: []const u8,
    unwind: ?u32,
    should_fail: bool,
    /// The solver the proof chose, or null for the driver's.
    solver: ?Solver = null,
    /// The MiB of memory the proof's run of CBMC may hold, or null for the driver's `--memory`.
    memory_mib: ?u32 = null,
    /// The object bits of the proof's run of CBMC, or null for the driver's choice.
    object_bits: ?u32 = null,
    /// The stubs of the proof (decision 15).
    stubs: u32 = 0,
    /// The struct of the proof file that holds the proof, `proofs`, or empty when the file itself
    /// holds it (decision 18).
    namespace: []const u8 = "",
    /// The loop invariants of the proof, as the manifest lists them (decision 21).
    loop_invariants: []const LoopInvariant = &.{},
    /// The loop contracts of the invariants. The driver makes them from the C after it rewrites it.
    contracts: []const @import("invariants.zig").Contract = &.{},
    /// The count of the places of the contract that the proof checks, or null for a proof that
    /// checks none (decision 22).
    contract_places: ?u32 = null,
    /// The C contract of the function that the proof checks. The driver makes it from the C after
    /// it rewrites it.
    function_contract: ?@import("contract_check.zig").FunctionContract = null,
    /// For an automatic proof (decision 31), the name of its set in the proof file, and the name
    /// of the function that it calls. Both are empty for each other proof.
    automatic_set: []const u8 = "",
    automatic_function: []const u8 = "",
    /// The `-D` macros that turn on the proof's stubs. The manifest does not hold them: the
    /// driver reads them from the C after it parses the manifest.
    defines: []const []const u8 = &.{},
};

/// One loop invariant of a proof, as the manifest lists it: `<loop>/<values>/<modifies>`, each list
/// joined by commas. The driver reads the C names of its function and its `holds` from the C.
pub const LoopInvariant = struct {
    loop: u32,
    values: []const []const u8,
    modifies: []const []const u8,
};

/// The most loop invariants of one proof: the library's `sapo.loop_invariants_max`.
pub const loop_invariants_max = 16;
/// The most names in the values, or in the `.modifies`, of one invariant: the library's
/// `values_max`.
pub const names_max = 16;
/// The most places of the contract that a proof checks: the library's `sapo.places_max`.
pub const places_max = 16;

pub const Error = error{ ManifestMissing, ManifestMalformed } || Allocator.Error;

/// The proofs that the manifest in `c_text` lists, in the order the proof file declares them.
pub fn parse(arena: Allocator, c_text: []const u8) Error![]Proof {
    const text = try exported_bytes(arena, c_text, "sapo_manifest");
    var proofs: std.ArrayList(Proof) = .empty;
    var entries = std.mem.splitScalar(u8, text, '\n');
    while (entries.next()) |entry| {
        if (entry.len == 0) continue;
        try proofs.append(arena, try parse_entry(arena, entry));
    }
    return proofs.items;
}

/// A function of an automatic set that takes no proof, and why (decision 31).
pub const Skipped = struct {
    name: []const u8,
    reason: []const u8,
};

/// The functions that `sapo_skipped` lists. The C defines no array of no bytes, so a C file that
/// does not define it lists none.
pub fn skipped(arena: Allocator, c_text: []const u8) Error![]const Skipped {
    const text = exported_bytes(arena, c_text, "sapo_skipped") catch |failure| switch (failure) {
        error.ManifestMissing => return &.{},
        else => return failure,
    };
    var found: std.ArrayList(Skipped) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        const tab = std.mem.indexOfScalar(u8, line, '\t') orelse return error.ManifestMalformed;
        try found.append(arena, .{ .name = line[0..tab], .reason = line[tab + 1 ..] });
    }
    return found.items;
}

/// The architecture that the C was built for: the Zig name of the target's CPU architecture,
/// which the proof root exports as `sapo_architecture` (decision 7).
pub fn architecture(arena: Allocator, c_text: []const u8) Error![]const u8 {
    return exported_bytes(arena, c_text, "sapo_architecture");
}

/// The bytes that the C defines the exported constant `symbol` with. The C names it by its
/// internal name, and `#define <internal> <symbol>` gives that name. Zig 0.16.0's C backend
/// writes an array of fewer than 4096 bytes as `{"<literal>"}`, and a longer one as
/// `{{'\x61','\xa',...}}`.
pub fn exported_bytes(arena: Allocator, c_text: []const u8, symbol: []const u8) Error![]const u8 {
    const name = internal_name(c_text, symbol) orelse return error.ManifestMissing;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, name) orelse continue;
        if (try initializer_bytes(arena, line[at + name.len ..])) |bytes| return bytes;
    }
    return error.ManifestMissing;
}

/// The internal name that `#define <internal> <symbol>` gives the exported constant `symbol`.
fn internal_name(c_text: []const u8, symbol: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "#define ") or !std.mem.endsWith(u8, line, symbol)) continue;
        const name_end = line.len - symbol.len;
        if (name_end <= "#define ".len or line[name_end - 1] != ' ') continue;
        return line["#define ".len .. name_end - 1];
    }
    return null;
}

/// The bytes of `rest`, the text after the internal name, when it is a definition in one of the
/// three forms of the C backend: a string literal, a list of characters, or `{}`.
fn initializer_bytes(arena: Allocator, rest: []const u8) Error!?[]const u8 {
    if (std.mem.startsWith(u8, rest, " = {\"") and std.mem.endsWith(u8, rest, "\"};")) {
        return try unescape(arena, rest[" = {\"".len .. rest.len - "\"};".len]);
    }
    if (std.mem.startsWith(u8, rest, " = {{") and std.mem.endsWith(u8, rest, "}};")) {
        return try characters(arena, rest[" = {{".len .. rest.len - "}};".len]);
    }
    if (std.mem.startsWith(u8, rest, " = {}")) return "";
    return null;
}

/// The bytes of a list of C character constants, each `'\x<hex>'` with one or two digits, as
/// the C backend writes them.
fn characters(arena: Allocator, list: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var items = std.mem.splitScalar(u8, list, ',');
    while (items.next()) |item| {
        if (!std.mem.startsWith(u8, item, "'\\x") or !std.mem.endsWith(u8, item, "'")) return error.ManifestMalformed;
        const digits = item["'\\x".len .. item.len - "'".len];
        if (digits.len == 0 or digits.len > 2) return error.ManifestMalformed;
        for (digits) |digit| if (!std.ascii.isHex(digit)) return error.ManifestMalformed;
        try out.append(arena, std.fmt.parseInt(u8, digits, 16) catch unreachable);
    }
    return out.items;
}

/// The bytes of a C string literal's body. Zig 0.16.0's C backend writes a byte as itself, as one
/// of the simple escapes of C11 §6.4.4.4, or as an octal escape of three digits.
fn unescape(arena: Allocator, literal: []const u8) Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var index: usize = 0;
    while (index < literal.len) : (index += 1) {
        if (literal[index] != '\\') {
            try out.append(arena, literal[index]);
            continue;
        }
        index += 1;
        if (index == literal.len) return error.ManifestMalformed;
        switch (literal[index]) {
            '"', '\'', '?', '\\' => try out.append(arena, literal[index]),
            'a', 'b', 't', 'n', 'v', 'f', 'r' => try out.append(arena, simple_escape(literal[index])),
            '0'...'7' => {
                const end = @min(index + 3, literal.len);
                const value = std.fmt.parseInt(u8, literal[index..end], 8) catch return error.ManifestMalformed;
                try out.append(arena, value);
                index = end - 1;
            },
            else => return error.ManifestMalformed,
        }
    }
    return out.items;
}

/// The byte that the simple escape `\<letter>` of C11 §6.4.4.4 stands for.
fn simple_escape(letter: u8) u8 {
    return switch (letter) {
        'a' => 0x07,
        'b' => 0x08,
        't' => '\t',
        'n' => '\n',
        'v' => 0x0b,
        'f' => 0x0c,
        'r' => '\r',
        else => unreachable,
    };
}

/// The field of an automatic proof, the last of its entry. It takes the rest of the entry, since
/// the path of an instance of a generic function can hold a space, as `shl(u8, u8)`.
const automatic_field = " automatic=";

fn parse_entry(arena: Allocator, entry: []const u8) Error!Proof {
    const automatic = std.mem.indexOf(u8, entry, automatic_field);
    var fields = std.mem.splitScalar(u8, entry[0 .. automatic orelse entry.len], ' ');
    const name = fields.next() orelse return error.ManifestMalformed;
    var proof: Proof = .{ .name = name, .unwind = null, .should_fail = false };
    while (fields.next()) |field| try parse_field(arena, &proof, field);
    if (automatic) |start| try parse_automatic(&proof, entry[start + automatic_field.len ..]);
    return proof;
}

/// Reads the value of the field `automatic=`: the set, a `/`, and the path of the function.
fn parse_automatic(proof: *Proof, value: []const u8) Error!void {
    const slash = std.mem.indexOfScalar(u8, value, '/') orelse return error.ManifestMalformed;
    if (slash == 0 or slash + 1 == value.len) return error.ManifestMalformed;
    proof.automatic_set = value[0..slash];
    proof.automatic_function = value[slash + 1 ..];
}

/// Reads one `<option>=<value>` field of a manifest entry into `proof`.
fn parse_field(arena: Allocator, proof: *Proof, field: []const u8) Error!void {
    if (value_of(field, "unwind=")) |value| {
        proof.unwind = try parse_optional_number(value);
    } else if (value_of(field, "should_fail=")) |value| {
        proof.should_fail = std.mem.eql(u8, value, "true");
    } else if (value_of(field, "namespace=")) |value| {
        proof.namespace = value;
    } else if (value_of(field, "stubs=")) |value| {
        proof.stubs = try parse_number(value);
    } else return parse_other_field(arena, proof, field);
}

/// Reads one field of a manifest entry that `parse_field` does not read.
fn parse_other_field(arena: Allocator, proof: *Proof, field: []const u8) Error!void {
    if (value_of(field, "memory_mib=")) |value| {
        proof.memory_mib = try parse_optional_number(value);
    } else if (value_of(field, "object_bits=")) |value| {
        proof.object_bits = try parse_optional_number(value);
    } else if (value_of(field, "solver=")) |value| {
        proof.solver = if (is_null(value)) null else try parse_solver(value);
    } else if (value_of(field, "invariants=")) |value| {
        proof.loop_invariants = try parse_invariants(arena, value);
    } else if (value_of(field, "contract=")) |value| {
        proof.contract_places = try parse_places(value);
    } else return error.ManifestMalformed;
}

/// The count of the places of a contract, or null, at most `places_max`.
fn parse_places(value: []const u8) Error!?u32 {
    const places = try parse_optional_number(value) orelse return null;
    if (places > places_max) return error.ManifestMalformed;
    return places;
}

/// The loop invariants of `value`, joined by `;`, or none when it is empty.
fn parse_invariants(arena: Allocator, value: []const u8) Error![]const LoopInvariant {
    if (value.len == 0) return &.{};
    var invariants: std.ArrayList(LoopInvariant) = .empty;
    var entries = std.mem.splitScalar(u8, value, ';');
    while (entries.next()) |entry| {
        if (invariants.items.len == loop_invariants_max) return error.ManifestMalformed;
        var parts = std.mem.splitScalar(u8, entry, '/');
        const loop = parts.next() orelse return error.ManifestMalformed;
        const values = parts.next() orelse return error.ManifestMalformed;
        const modifies = parts.next() orelse return error.ManifestMalformed;
        if (parts.next() != null) return error.ManifestMalformed;
        try invariants.append(arena, .{
            .loop = try parse_number(loop),
            .values = try parse_names(arena, values),
            .modifies = try parse_names(arena, modifies),
        });
    }
    return invariants.items;
}

/// The names of `value`, joined by commas, or none when it is empty.
fn parse_names(arena: Allocator, value: []const u8) Error![]const []const u8 {
    if (value.len == 0) return &.{};
    var names: std.ArrayList([]const u8) = .empty;
    var parts = std.mem.splitScalar(u8, value, ',');
    while (parts.next()) |name| {
        if (names.items.len == names_max) return error.ManifestMalformed;
        try names.append(arena, name);
    }
    return names.items;
}

/// A number, or `null`.
fn parse_optional_number(value: []const u8) Error!?u32 {
    if (is_null(value)) return null;
    return try parse_number(value);
}

fn value_of(field: []const u8, prefix: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, field, prefix)) return null;
    return field[prefix.len..];
}

fn is_null(value: []const u8) bool {
    return std.mem.eql(u8, value, "null");
}

fn parse_number(value: []const u8) Error!u32 {
    return std.fmt.parseInt(u32, value, 10) catch error.ManifestMalformed;
}

fn parse_solver(value: []const u8) Error!Solver {
    return std.meta.stringToEnum(Solver, value) orelse error.ManifestMalformed;
}

// Tests.

const testing = std.testing;

test "parse reads each proof and its options" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const c_text =
        \\#define root_sapo_manifest__215 sapo_manifest
        \\zig_extern struct arr_71_u8_5596 const sapo_manifest;
        \\struct arr_71_u8_5596 const root_sapo_manifest__215 = {"proof_a unwind=9 should_fail=false solver=cadical memory_mib=512 object_bits=10 stubs=2 contract=3 namespace=\nproof_b unwind=null should_fail=true solver=null memory_mib=null stubs=0 contract=null namespace=proofs\n"};
    ;
    const proofs = try parse(arena_state.allocator(), c_text);
    try testing.expectEqual(2, proofs.len);
    try testing.expectEqualStrings("proof_a", proofs[0].name);
    try testing.expectEqual(9, proofs[0].unwind.?);
    try testing.expect(!proofs[0].should_fail);
    try testing.expectEqual(null, proofs[1].unwind);
    try testing.expect(proofs[1].should_fail);
    try testing.expectEqual(.cadical, proofs[0].solver.?);
    try testing.expectEqual(null, proofs[1].solver);
    try testing.expectEqual(512, proofs[0].memory_mib.?);
    try testing.expectEqual(null, proofs[1].memory_mib);
    try testing.expectEqual(10, proofs[0].object_bits.?);
    try testing.expectEqual(null, proofs[1].object_bits);
    try testing.expectEqual(2, proofs[0].stubs);
    try testing.expectEqual(0, proofs[1].stubs);
    try testing.expectEqualStrings("", proofs[0].namespace);
    try testing.expectEqualStrings("proofs", proofs[1].namespace);
    try testing.expectEqual(3, proofs[0].contract_places.?);
    try testing.expectEqual(null, proofs[1].contract_places);
}

test "parse refuses a contract with more places than a contract may have" {
    var proof: Proof = .{ .name = "proof_a", .unwind = null, .should_fail = false };
    try parse_field(testing.allocator, &proof, "contract=16");
    try testing.expectEqual(16, proof.contract_places.?);
    try testing.expectError(error.ManifestMalformed, parse_field(testing.allocator, &proof, "contract=17"));
}

test "parse reads the loop invariants of a proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const c_text =
        \\#define root_sapo_manifest__215 sapo_manifest
        \\struct arr_9_u8_1 const root_sapo_manifest__215 = {"proof_a unwind=null should_fail=false solver=null memory_mib=null stubs=0 invariants=0/index,n,total/;2/a/out,rest namespace=\nproof_b unwind=null should_fail=false solver=null memory_mib=null stubs=0 invariants= namespace=\n"};
    ;
    const proofs = try parse(arena_state.allocator(), c_text);
    const invariants = proofs[0].loop_invariants;
    try testing.expectEqual(2, invariants.len);
    try testing.expectEqual(0, invariants[0].loop);
    try testing.expectEqual(3, invariants[0].values.len);
    try testing.expectEqualStrings("total", invariants[0].values[2]);
    try testing.expectEqual(0, invariants[0].modifies.len);
    try testing.expectEqual(2, invariants[1].loop);
    try testing.expectEqualStrings("a", invariants[1].values[0]);
    try testing.expectEqualStrings("rest", invariants[1].modifies[1]);
    try testing.expectEqual(0, proofs[1].loop_invariants.len);
}

test "parse refuses a loop invariant without its three parts" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const c_text =
        \\#define root_sapo_manifest__215 sapo_manifest
        \\struct arr_9_u8_1 const root_sapo_manifest__215 = {"proof_a invariants=0/index\n"};
    ;
    try testing.expectError(error.ManifestMalformed, parse(arena_state.allocator(), c_text));
}

test "parse refuses more loop invariants, or more names, than a proof may have" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const at_limit = ("0/a/;" ** (loop_invariants_max - 1)) ++ "0/a/";
    try testing.expectEqual(loop_invariants_max, (try parse_invariants(arena, at_limit)).len);
    try testing.expectError(error.ManifestMalformed, parse_invariants(arena, at_limit ++ ";0/a/"));
    const names = ("a," ** (names_max - 1)) ++ "a";
    try testing.expectEqual(names_max, (try parse_names(arena, names)).len);
    try testing.expectError(error.ManifestMalformed, parse_names(arena, names ++ ",a"));
}

test "architecture reads the name that sapo_architecture holds, and no other constant's" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const c_text =
        \\#define root_sapo_manifest__215 sapo_manifest
        \\#define root_not_sapo_architecture__3 not_sapo_architecture
        \\#define root_sapo_architecture__216 sapo_architecture
        \\struct arr_7_u8_2 const root_not_sapo_architecture__3 = {"riscv64"};
        \\struct arr_7_u8_1 const root_sapo_architecture__216 = {"aarch64"};
        \\struct arr_9_u8_1 const root_sapo_manifest__215 = {"proof_a\n"};
    ;
    try testing.expectEqualStrings("aarch64", try architecture(arena_state.allocator(), c_text));
    try testing.expectError(error.ManifestMissing, architecture(arena_state.allocator(), "#define a sapo_manifest\n"));
}

test "parse reports a C file with no manifest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectError(error.ManifestMissing, parse(arena_state.allocator(), "int x;\n"));
}

test "parse reads a manifest that the C writes as a list of characters" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    // "proof_a unwind=3\nproof_b\n", as the C backend writes an array of 4096 bytes or more.
    const c_text =
        \\#define root_sapo_manifest__215 sapo_manifest
        \\zig_extern struct arr_25_u8_2 const sapo_manifest;
        \\struct arr_25_u8_2 const root_sapo_manifest__215 = {{'\x70','\x72','\x6f','\x6f','\x66','\x5f','\x61','\x20','\x75','\x6e','\x77','\x69','\x6e','\x64','\x3d','\x33','\xa','\x70','\x72','\x6f','\x6f','\x66','\x5f','\x62','\xa'}};
    ;
    const proofs = try parse(arena_state.allocator(), c_text);
    try testing.expectEqual(2, proofs.len);
    try testing.expectEqualStrings("proof_a", proofs[0].name);
    try testing.expectEqual(3, proofs[0].unwind);
    try testing.expectEqualStrings("proof_b", proofs[1].name);
}

test "characters refuses an item that is not a character constant of one or two hex digits" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    try testing.expectEqualStrings("a\x00\xff", try characters(arena, "'\\x61','\\x0','\\xff'"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'a'"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'\\x'"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'\\x100'"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'\\xzz'"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'\\x+1'"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'\\x61'x"));
    try testing.expectError(error.ManifestMalformed, characters(arena, "'\\x61x"));
}

test "parse reads the set and the function of an automatic proof" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const proof = try parse_entry(arena, "automatic_isDigit unwind=8 automatic=ascii/isDigit");
    try testing.expectEqualStrings("ascii", proof.automatic_set);
    try testing.expectEqualStrings("isDigit", proof.automatic_function);
    try testing.expectEqual(8, proof.unwind);
    inline for (.{ "automatic=ascii", "automatic=/isDigit", "automatic=ascii/" }) |field| {
        try testing.expectError(error.ManifestMalformed, parse_entry(arena, "automatic_isDigit " ++ field));
    }
    // The path of an instance holds its types, and a space after each comma.
    const instance = try parse_entry(arena, "automatic_shl_u8_u8 unwind=8 namespace=proofs automatic=bits/shl(u8, u8)");
    try testing.expectEqualStrings("bits", instance.automatic_set);
    try testing.expectEqualStrings("shl(u8, u8)", instance.automatic_function);
    try testing.expectEqualStrings("proofs", instance.namespace);
}

test "unescape reads each byte of a literal that the C backend writes" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    // Zig 0.16.0 writes the bytes 0 to 255 as this literal. A line break here is no byte of it.
    const lines =
        \\\000\001\002\003\004\005\006\a\b\t\n\v\f\r\016\017\020\021\022\023\024\025\026
        \\\027\030\031\032\033\034\035\036\037 !\"#$%&\'()*+,-./0123456789:;<=>\?@ABCDEFGH
        \\IJKLMNOPQRSTUVWXYZ[\\]^_`abcdefghijklmnopqrstuvwxyz{|}~\177\200\201\202\203\204
        \\\205\206\207\210\211\212\213\214\215\216\217\220\221\222\223\224\225\226\227\230
        \\\231\232\233\234\235\236\237\240\241\242\243\244\245\246\247\250\251\252\253\254
        \\\255\256\257\260\261\262\263\264\265\266\267\270\271\272\273\274\275\276\277\300
        \\\301\302\303\304\305\306\307\310\311\312\313\314\315\316\317\320\321\322\323\324
        \\\325\326\327\330\331\332\333\334\335\336\337\340\341\342\343\344\345\346\347\350
        \\\351\352\353\354\355\356\357\360\361\362\363\364\365\366\367\370\371\372\373\374
        \\\375\376\377
    ;
    const literal = try std.mem.replaceOwned(u8, arena, lines, "\n", "");
    const bytes = try unescape(arena, literal);
    try testing.expectEqual(256, bytes.len);
    for (bytes, 0..) |byte, index| try testing.expectEqual(index, byte);
}

test "skipped reads each function and its reason, and none when the C defines no list" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const c_text =
        \\#define root_sapo_skipped__217 sapo_skipped
        \\struct arr_44_u8_3 const root_sapo_skipped__217 = {"automatic_a\tit is generic\nautomatic_b\tit returns a type\n"};
    ;
    const found = try skipped(arena, c_text);
    try testing.expectEqual(2, found.len);
    try testing.expectEqualStrings("automatic_a", found[0].name);
    try testing.expectEqualStrings("it is generic", found[0].reason);
    try testing.expectEqualStrings("it returns a type", found[1].reason);
    try testing.expectEqual(0, (try skipped(arena, "#define root_sapo_skipped__217 sapo_skipped\nzig_extern struct arr_0_u8_1 const sapo_skipped;\n")).len);
    try testing.expectError(error.ManifestMalformed, skipped(arena, "#define root_sapo_skipped__9 sapo_skipped\nstruct a const root_sapo_skipped__9 = {\"no tab\\n\"};\n"));
}
