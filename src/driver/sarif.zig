//! The types of a SARIF 2.1.0 file, with the member names of the format, and its writer
//! (decision 61). They hold the members that GitHub reads, and stdx writes them as JSON. A member
//! with no value is left out, since the schema of SARIF refuses `null`.

const std = @import("std");
const Io = std.Io;
const json = @import("stdx").encoding.json;
const CpuFeatures = @import("stdx").platform.CpuFeatures;

const schema_uri = "https://json.schemastore.org/sarif-2.1.0.json";
/// The bytes of the buffer that a file goes through.
const buffer_len = 16 * 1024;

pub const Message = struct { text: []const u8 };

/// A file: a path from the root of the repository, or a `file:` URI for a file outside it.
pub const ArtifactLocation = struct { uri: []const u8 };

/// A part of a line. The end column is the one after the last character.
pub const Region = struct { startLine: u32, startColumn: u32, endLine: u32, endColumn: u32 };

pub const PhysicalLocation = struct { artifactLocation: ArtifactLocation, region: Region };

pub const Location = struct { physicalLocation: PhysicalLocation, message: ?Message = null };

pub const ThreadFlowLocation = struct { location: Location };

pub const ThreadFlow = struct { locations: []const ThreadFlowLocation };

pub const CodeFlow = struct { threadFlows: []const ThreadFlow };

pub const Level = enum { @"error", warning };

/// One alert.
pub const Result = struct {
    ruleId: []const u8,
    level: Level,
    message: Message,
    locations: []const Location,
    codeFlows: ?[]const CodeFlow = null,
};

/// What a rule is. GitHub needs each of the three texts.
pub const Rule = struct {
    id: []const u8,
    shortDescription: Message,
    fullDescription: Message,
    help: Message,
};

const Driver = struct { name: []const u8, informationUri: []const u8, rules: []const Rule };
const Tool = struct { driver: Driver };
const AutomationDetails = struct { id: []const u8 };
const ColumnKind = enum { unicodeCodePoints };

const Run = struct {
    tool: Tool,
    automationDetails: AutomationDetails,
    columnKind: ColumnKind = .unicodeCodePoints,
    results: []const Result,
};

const Log = struct {
    @"$schema": []const u8 = schema_uri,
    version: []const u8 = "2.1.0",
    runs: []const Run,
};

/// Writes the file of one run. `category` tells its results from those of another file for the same
/// commit. Each text must be UTF-8, which JSON holds alone.
pub fn write(out: *Io.Writer, features: CpuFeatures, category: []const u8, rules: []const Rule, results: []const Result) !void {
    const log: Log = .{ .runs = &.{.{
        .tool = .{ .driver = .{ .name = "sapo", .informationUri = "https://github.com/c4milo/sapo", .rules = rules } },
        .automationDetails = .{ .id = category },
        .results = results,
    }} };
    var encoder: json.ValueEncoder(Log) = undefined;
    encoder.init(.{ .framing = .text, .escapes = .required, .whitespace = .minified, .null_members = .omitted }, features);
    var buffer: [buffer_len]u8 = undefined;
    while (true) {
        const progress = try encoder.encode(&log, &buffer);
        try out.writeAll(buffer[0..progress.written]);
        if (progress.status == .done) return;
    }
}

const testing = std.testing;

test "write gives each member its name in SARIF, and leaves out a member with no value" {
    const at: Location = .{ .physicalLocation = .{ .artifactLocation = .{ .uri = "a%20b.zig" }, .region = .{ .startLine = 3, .startColumn = 5, .endLine = 3, .endColumn = 9 } } };
    const rule: Rule = .{ .id = "assert", .shortDescription = .{ .text = "s" }, .fullDescription = .{ .text = "f" }, .help = .{ .text = "h" } };
    const plain: Result = .{ .ruleId = "assert", .level = .@"error", .message = .{ .text = "a \"b\"\nc" }, .locations = &.{at} };
    var flowed = plain;
    flowed.level = .warning;
    var named = at;
    named.message = .{ .text = "in f" };
    flowed.codeFlows = &.{.{ .threadFlows = &.{.{ .locations = &.{.{ .location = named }} }} }};
    var written: Io.Writer.Allocating = .init(testing.allocator);
    defer written.deinit();
    try write(&written.writer, CpuFeatures.detect(), "sapo/p.x86_64/", &.{rule}, &.{ plain, flowed });
    const place = "{\"physicalLocation\":{\"artifactLocation\":{\"uri\":\"a%20b.zig\"},\"region\":{\"startLine\":3,\"startColumn\":5,\"endLine\":3,\"endColumn\":9}}";
    try testing.expectEqualStrings("{\"$schema\":\"" ++ schema_uri ++ "\",\"version\":\"2.1.0\",\"runs\":[{\"tool\":{\"driver\":{\"name\":\"sapo\"," ++
        "\"informationUri\":\"https://github.com/c4milo/sapo\",\"rules\":[{\"id\":\"assert\",\"shortDescription\":{\"text\":\"s\"}," ++
        "\"fullDescription\":{\"text\":\"f\"},\"help\":{\"text\":\"h\"}}]}},\"automationDetails\":{\"id\":\"sapo/p.x86_64/\"}," ++
        "\"columnKind\":\"unicodeCodePoints\",\"results\":[{\"ruleId\":\"assert\",\"level\":\"error\",\"message\":{\"text\":\"a \\\"b\\\"\\nc\"}," ++
        "\"locations\":[" ++ place ++ "}]},{\"ruleId\":\"assert\",\"level\":\"warning\",\"message\":{\"text\":\"a \\\"b\\\"\\nc\"},\"locations\":[" ++ place ++
        "}],\"codeFlows\":[{\"threadFlows\":[{\"locations\":[{\"location\":" ++ place ++ ",\"message\":{\"text\":\"in f\"}}}]}]}]}]}]}", written.written());
}

test "write gives a file longer than its buffer whole" {
    const text = "x" ** (3 * buffer_len);
    const result: Result = .{ .ruleId = "assert", .level = .@"error", .message = .{ .text = text }, .locations = &.{} };
    var written: Io.Writer.Allocating = .init(testing.allocator);
    defer written.deinit();
    try write(&written.writer, CpuFeatures.detect(), "c", &.{}, &.{result});
    try testing.expect(std.mem.indexOf(u8, written.written(), "\"" ++ text ++ "\"") != null);
    try testing.expect(std.mem.endsWith(u8, written.written(), "}]}]}"));
}
