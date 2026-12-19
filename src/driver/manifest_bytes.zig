//! Reads the bytes of a constant that the proof root exports, such as the manifest, from the C
//! that the C backend writes (design §3).

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const Error = error{ ManifestMissing, ManifestMalformed } || Allocator.Error;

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

// Tests.

const testing = std.testing;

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
