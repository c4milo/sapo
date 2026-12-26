//! The tests of the whole driver: `run` of `main.zig` over a C file that holds a manifest alone.

const std = @import("std");
const Io = std.Io;
const main = @import("main.zig");
const main_programs = @import("main_programs.zig");

const testing = std.testing;

test "run stops before the first proof when a program that the proofs need does not start" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const c_text =
        \\#define root_sapo_manifest__1 sapo_manifest
        \\#define root_sapo_architecture__2 sapo_architecture
        \\struct arr_9_u8_1 const root_sapo_manifest__1 = {"proof_a unwind=null should_fail=false solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\n"};
        \\struct arr_6_u8_1 const root_sapo_architecture__2 = {"x86_64"};
        \\
    ;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = c_text });
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.ll", .data = "define void @a() {\n}\n" });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var out_buffer: [256]u8 = undefined;
    var errors_buffer: [1024]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: main.Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    const status = try main.run(&context, &.{
        "verify",
        try std.mem.concat(arena, u8, &.{ "--c=", root, "/proofs.c" }),
        try std.mem.concat(arena, u8, &.{ "--ir=", root, "/proofs.ll" }),
        "--zig-lib=/lib",
        try std.mem.concat(arena, u8, &.{ "--memory-slots=", root, "/slots" }),
        "--cbmc=/no/such/cbmc",
    });
    try testing.expectEqual(main.exit_unusable, status);
    // The line about CBMC comes first. The driver's gcc finds no zig on a PATH that holds its own
    // directory alone, so a line about it follows.
    const lines = errors.buffered();
    const cbmc_line = "sapo: cannot run /no/such/cbmc (FileNotFound). " ++ main_programs.cbmc_hint ++ "\n";
    try testing.expectStringStartsWith(lines, cbmc_line);
    const preprocessor_line = try std.mem.concat(arena, u8, &.{ "sapo: ", root, "/zig-cc/gcc --version failed. ", main_programs.preprocessor_hint, "\n" });
    try testing.expectEqualStrings(preprocessor_line, lines[cbmc_line.len..]);
    try testing.expectEqual(0, out.buffered().len);
}

test "run gives sapo names its arguments, and a verify whose names match no proof runs no CBMC" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const c_text =
        \\#define root_sapo_manifest__1 sapo_manifest
        \\struct arr_9_u8_1 const root_sapo_manifest__1 = {"proof_a unwind=null should_fail=false solver=null memory_mib=null object_bits=null stubs=0 invariants= contract=null namespace=\n"};
        \\#define root_sapo_skipped__2 sapo_skipped
        \\struct arr_9_u8_2 const root_sapo_skipped__2 = {"automatic_a\tit is generic\n"};
        \\
    ;
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "proofs.c", .data = c_text });
    const root = try tmp.dir.realPathFileAlloc(testing.io, ".", arena);
    var out_buffer: [256]u8 = undefined;
    var errors_buffer: [2048]u8 = undefined;
    var out: Io.Writer = .fixed(&out_buffer);
    var errors: Io.Writer = .fixed(&errors_buffer);
    const context: main.Context = .{ .arena = arena, .io = testing.io, .out = &out, .errors = &errors, .features = .{} };
    try testing.expectEqual(main.exit_unusable, try main.run(&context, &.{ "names", "--name=parse" }));
    try testing.expectStringStartsWith(errors.buffered(), "sapo: --c=<file.c> is missing\n\nusage: sapo names");
    errors.end = 0;
    // A CBMC that does not start would end the run with exit status 2.
    const status = try main.run(&context, &.{
        "verify",
        try std.mem.concat(arena, u8, &.{ "--c=", root, "/proofs.c" }),
        try std.mem.concat(arena, u8, &.{ "--ir=", root, "/proofs.ll" }),
        "--zig-lib=/lib",
        "--memory-slots=/no/such/slots",
        "--cbmc=/no/such/cbmc",
        "--module=/no/such/codec_proofs.zig",
        "--name=parse",
        "--name=_b",
    });
    try testing.expectEqual(main.exit_success, status);
    try testing.expectEqualStrings("sapo: no proof of /no/such/codec_proofs.zig matches parse or _b\n", out.buffered());
    try testing.expectEqual(0, errors.buffered().len);
}
