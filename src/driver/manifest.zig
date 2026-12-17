//! Reads the proofs and their options from the C of a proof build. The proof root exports the
//! manifest that `sapo.manifest` writes as `sapo_manifest`, and the C backend writes it as one
//! string literal.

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
    /// The stubs of the proof (decision 15).
    stubs: u32 = 0,
    /// The struct of the proof file that holds the proof, `proofs`, or empty when the file itself
    /// holds it (decision 18).
    namespace: []const u8 = "",
    /// The `-D` macros that turn on the proof's stubs. The manifest does not hold them: the
    /// driver reads them from the C after it parses the manifest.
    defines: []const []const u8 = &.{},
};

pub const Error = error{ ManifestMissing, ManifestMalformed } || Allocator.Error;

/// The proofs that the manifest in `c_text` lists, in the order the proof file declares them.
pub fn parse(arena: Allocator, c_text: []const u8) Error![]Proof {
    const literal = try manifest_literal(c_text);
    const text = try unescape(arena, literal);
    var proofs: std.ArrayList(Proof) = .empty;
    var entries = std.mem.splitScalar(u8, text, '\n');
    while (entries.next()) |entry| {
        if (entry.len == 0) continue;
        try proofs.append(arena, try parse_entry(entry));
    }
    return proofs.items;
}

/// The body of the string literal that the C defines `sapo_manifest` with. The C names it by its
/// internal name, and `#define <internal> sapo_manifest` gives that name.
fn manifest_literal(c_text: []const u8) Error![]const u8 {
    var internal: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        if (!std.mem.startsWith(u8, line, "#define ") or !std.mem.endsWith(u8, line, " sapo_manifest")) continue;
        internal = line["#define ".len .. line.len - " sapo_manifest".len];
        break;
    }
    const name = internal orelse return error.ManifestMissing;
    lines = std.mem.splitScalar(u8, c_text, '\n');
    while (lines.next()) |line| {
        const at = std.mem.indexOf(u8, line, name) orelse continue;
        const rest = line[at + name.len ..];
        if (std.mem.startsWith(u8, rest, " = {\"") and std.mem.endsWith(u8, rest, "\"};")) {
            return rest[" = {\"".len .. rest.len - "\"};".len];
        }
        if (std.mem.startsWith(u8, rest, " = {}")) return "";
    }
    return error.ManifestMissing;
}

/// The bytes of a C string literal's body. The manifest holds only the escapes `\n`, `\"` and
/// `\\`, and octal escapes.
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
            'n' => try out.append(arena, '\n'),
            '"', '\\' => try out.append(arena, literal[index]),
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

fn parse_entry(entry: []const u8) Error!Proof {
    var fields = std.mem.splitScalar(u8, entry, ' ');
    const name = fields.next() orelse return error.ManifestMalformed;
    var proof: Proof = .{ .name = name, .unwind = null, .should_fail = false };
    while (fields.next()) |field| try parse_field(&proof, field);
    return proof;
}

/// Reads one `<option>=<value>` field of a manifest entry into `proof`.
fn parse_field(proof: *Proof, field: []const u8) Error!void {
    if (value_of(field, "unwind=")) |value| {
        proof.unwind = try parse_optional_number(value);
    } else if (value_of(field, "should_fail=")) |value| {
        proof.should_fail = std.mem.eql(u8, value, "true");
    } else if (value_of(field, "namespace=")) |value| {
        proof.namespace = value;
    } else if (value_of(field, "stubs=")) |value| {
        proof.stubs = try parse_number(value);
    } else if (value_of(field, "memory_mib=")) |value| {
        proof.memory_mib = try parse_optional_number(value);
    } else if (value_of(field, "solver=")) |value| {
        proof.solver = if (is_null(value)) null else try parse_solver(value);
    } else return error.ManifestMalformed;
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
        \\struct arr_71_u8_5596 const root_sapo_manifest__215 = {"proof_a unwind=9 should_fail=false solver=cadical memory_mib=512 stubs=2 namespace=\nproof_b unwind=null should_fail=true solver=null memory_mib=null stubs=0 namespace=proofs\n"};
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
    try testing.expectEqual(2, proofs[0].stubs);
    try testing.expectEqual(0, proofs[1].stubs);
    try testing.expectEqualStrings("", proofs[0].namespace);
    try testing.expectEqualStrings("proofs", proofs[1].namespace);
}

test "parse reports a C file with no manifest" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    try testing.expectError(error.ManifestMissing, parse(arena_state.allocator(), "int x;\n"));
}
