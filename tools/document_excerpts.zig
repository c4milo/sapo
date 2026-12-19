//! document_excerpts: holds each Zig block of sapo's documents to the file that it quotes. A block
//! quotes a file as it is: its lines are a run of the file's lines, whole and in order, less one
//! indent that each line of the run shares. A blank line of the block matches a blank line of the
//! file. So a document cannot show code that the build does not compile, or that no check runs.
//!
//! `build/checks.zig` names the documents and the files that they quote. The build gives each one
//! to this test as an anonymous import, so a change to one of them runs the test again. Each file
//! of the list must be quoted by a block, so the list holds no file that the documents left.
//!
//! A block that no file can hold follows a comment `<!-- not an excerpt: <reason> -->` on the line
//! before its fence. `marks_count` pins the number of these blocks.

const std = @import("std");
const excerpts = @import("excerpts");

/// The fence of a block, after its indent.
const fence = "```";
/// The language of a Zig block: the first word of the info string of its opening fence, as
/// GitHub-flavored Markdown reads it.
const language = "zig";
/// The start of the comment that marks a block as no excerpt.
const mark_open = "<!-- not an excerpt: ";
/// The end of the comment that marks a block as no excerpt.
const mark_close = " -->";
/// The blocks that the documents mark as no excerpt: the README's entry of `build.zig.zon`, which
/// `zig fetch` writes. A new mark changes this count, so the diff shows it.
const marks_count = 1;

/// A document or a file that a document quotes: its path from the root, and its text.
const File = struct { path: []const u8, text: []const u8 };

fn embedded(comptime paths: []const []const u8) [paths.len]File {
    var files: [paths.len]File = undefined;
    inline for (paths, 0..) |path, index| files[index] = .{ .path = path, .text = @embedFile(path) };
    return files;
}

const documents = embedded(excerpts.documents);
const sources = embedded(excerpts.sources);

/// A Zig block of a document.
const Block = struct {
    /// The lines between the two fences, each with the indent of the fences.
    text: []const u8,
    /// The indent of the fences, which a list item gives them.
    indent: []const u8,
    /// The line of the opening fence, counted from 1.
    line: u32,
    /// Whether the line before the opening fence marks the block as no excerpt.
    marked: bool,

    /// The lines of the block, each less the indent of the fences.
    fn lines(block: Block) Lines {
        return .{ .split = std.mem.splitScalar(u8, block.text, '\n'), .indent = block.indent };
    }
};

const Lines = struct {
    split: std.mem.SplitIterator(u8, .scalar),
    indent: []const u8,

    fn next(lines: *Lines) ?[]const u8 {
        const line = lines.split.next() orelse return null;
        return if (std.mem.startsWith(u8, line, lines.indent)) line[lines.indent.len..] else line;
    }
};

/// The Zig blocks of a document, in order.
const Blocks = struct {
    text: []const u8,
    /// The offset of the next line to read.
    offset: usize = 0,
    /// The number of the next line to read, counted from 1.
    line: u32 = 1,
    /// The line before the next line to read.
    previous: []const u8 = "",

    fn init(text: []const u8) Blocks {
        return .{ .text = text };
    }

    /// The next line of the document, or null at its end.
    fn read_line(blocks: *Blocks) ?[]const u8 {
        if (blocks.offset >= blocks.text.len) return null;
        const end = std.mem.indexOfScalarPos(u8, blocks.text, blocks.offset, '\n') orelse blocks.text.len;
        const line = blocks.text[blocks.offset..end];
        blocks.offset = end + 1;
        blocks.line += 1;
        return line;
    }

    /// The next Zig block, or null when the document holds no more. A block that has no closing
    /// fence is an error.
    fn next(blocks: *Blocks) error{UnclosedBlock}!?Block {
        while (blocks.read_line()) |line| {
            if (opening_indent(line)) |indent| {
                const marked = is_mark(indent, blocks.previous);
                return try blocks.close(.{ .text = "", .indent = indent, .line = blocks.line - 1, .marked = marked });
            }
            blocks.previous = line;
        }
        return null;
    }

    /// Reads the lines of `opened`, whose opening fence the last line was, up to its closing fence.
    fn close(blocks: *Blocks, opened: Block) error{UnclosedBlock}!Block {
        const start = blocks.offset;
        while (blocks.read_line()) |line| {
            if (!is_closing(line)) continue;
            blocks.previous = line;
            // The closing fence starts after the newline that ends the last line of the block.
            const end = blocks.offset - line.len - 1;
            var block = opened;
            block.text = if (end > start) blocks.text[start .. end - 1] else "";
            return block;
        }
        return error.UnclosedBlock;
    }
};

/// The indent of `line` when it opens a Zig block, or null when it does not.
fn opening_indent(line: []const u8) ?[]const u8 {
    const text = std.mem.trimStart(u8, line, " ");
    if (!std.mem.startsWith(u8, text, fence)) return null;
    var words = std.mem.tokenizeScalar(u8, text[fence.len..], ' ');
    const first = words.next() orelse return null;
    if (!std.mem.eql(u8, first, language)) return null;
    return line[0 .. line.len - text.len];
}

/// Whether `line` closes a block: whether it holds a fence and nothing else.
fn is_closing(line: []const u8) bool {
    return std.mem.eql(u8, std.mem.trim(u8, line, " "), fence);
}

/// Whether `previous`, the line before a fence at `indent`, marks the block as no excerpt. The
/// comment must give a reason, and it has the indent of the fence.
fn is_mark(indent: []const u8, previous: []const u8) bool {
    if (!std.mem.startsWith(u8, previous, indent)) return false;
    const comment = previous[indent.len..];
    if (comment.len <= mark_open.len + mark_close.len) return false;
    return std.mem.startsWith(u8, comment, mark_open) and std.mem.endsWith(u8, comment, mark_close);
}

/// The indent that, before `line`, gives `candidate`, or null when no indent of spaces does.
fn indent_of(candidate: []const u8, line: []const u8) ?[]const u8 {
    if (!std.mem.endsWith(u8, candidate, line)) return null;
    const indent = candidate[0 .. candidate.len - line.len];
    for (indent) |byte| {
        if (byte != ' ') return null;
    }
    return indent;
}

fn is_blank(line: []const u8) bool {
    return std.mem.trim(u8, line, " ").len == 0;
}

/// Whether the lines of `block` are the lines at the start of `text`, less one indent that each
/// line of the run shares.
fn run_matches(block: Block, text: []const u8) bool {
    var wanted = block.lines();
    var have = std.mem.splitScalar(u8, text, '\n');
    var shared: ?[]const u8 = null;
    while (wanted.next()) |line| {
        const candidate = have.next() orelse return false;
        if (is_blank(line)) {
            if (!is_blank(candidate)) return false;
            continue;
        }
        const indent = shared orelse indent_of(candidate, line) orelse return false;
        shared = indent;
        if (!std.mem.startsWith(u8, candidate, indent)) return false;
        if (!std.mem.eql(u8, candidate[indent.len..], line)) return false;
    }
    return true;
}

/// Whether `block` quotes `file` as it is: whether its lines are a run of the lines of `file`.
fn quotes(block: Block, file: []const u8) bool {
    var offset: usize = 0;
    while (offset < file.len) {
        if (run_matches(block, file[offset..])) return true;
        offset = (std.mem.indexOfScalarPos(u8, file, offset, '\n') orelse return false) + 1;
    }
    return false;
}

/// The index in `sources` of the first file that `block` quotes, or null when it quotes none.
fn source_of(block: Block) ?usize {
    for (sources, 0..) |source, index| {
        if (quotes(block, source.text)) return index;
    }
    return null;
}

/// What `check_document` found in one document.
const Counts = struct { checked: u32 = 0, marked: u32 = 0 };

/// Holds each Zig block of `document` to the file it quotes, and sets `quoted` for each file that
/// a block quotes. A block that quotes no file is an error, which the test prints at its line.
fn check_document(document: File, quoted: *[sources.len]bool) !Counts {
    var counts: Counts = .{};
    var blocks = Blocks.init(document.text);
    while (try blocks.next()) |block| {
        if (block.marked) {
            counts.marked += 1;
            continue;
        }
        const index = source_of(block) orelse {
            std.debug.print("{s}:{d}: error: [excerpt] this Zig block quotes no file that " ++
                "build/checks.zig names, as it is\n", .{ document.path, block.line });
            return error.BlockQuotesNoFile;
        };
        quoted[index] = true;
        counts.checked += 1;
    }
    return counts;
}

test "each Zig block of the documents quotes a file of the list, and each file of the list is quoted" {
    var quoted: [sources.len]bool = @splat(false);
    var marked: u32 = 0;
    for (documents) |document| {
        const counts = try check_document(document, &quoted);
        // A document whose fences this test no longer finds would check nothing and pass.
        try std.testing.expect(counts.checked > 0);
        marked += counts.marked;
    }
    try std.testing.expectEqual(marks_count, marked);
    for (sources, quoted) |source, was_quoted| {
        if (was_quoted) continue;
        std.debug.print("{s}: error: [excerpt] no Zig block of the documents quotes this file\n", .{source.path});
        return error.FileNotQuoted;
    }
}

fn first_block(text: []const u8) !Block {
    var blocks = Blocks.init(text);
    return (try blocks.next()).?;
}

test "a block quotes a run of whole lines, in order, less one indent that the run shares" {
    const file = "fn f() void {\n    const a = 1;\n\n    _ = a;\n}\n";
    try std.testing.expect(quotes(try first_block("```zig\nconst a = 1;\n\n_ = a;\n```\n"), file));
    try std.testing.expect(quotes(try first_block("```zig\nfn f() void {\n    const a = 1;\n```\n"), file));
    // The lines must keep their order, and the run must leave no line out.
    try std.testing.expect(!quotes(try first_block("```zig\n_ = a;\nconst a = 1;\n```\n"), file));
    try std.testing.expect(!quotes(try first_block("```zig\nconst a = 1;\n_ = a;\n```\n"), file));
    // A line matches whole: the end of a line is not that line.
    try std.testing.expect(!quotes(try first_block("```zig\na = 1;\n```\n"), file));
    // Each line of the run takes the same indent off, and that indent is spaces.
    try std.testing.expect(!quotes(try first_block("```zig\nconst a = 1;\n    _ = a;\n```\n"), "    const a = 1;\n_ = a;\n"));
    try std.testing.expect(!quotes(try first_block("```zig\na\nb\n```\n"), "  a\nxxb\n"));
    // A blank line of the block matches a blank line of the file alone.
    try std.testing.expect(!quotes(try first_block("```zig\nconst a = 1;\n\n_ = a;\n```\n"), "const a = 1;\nconst b = 2;\n_ = a;\n"));
}

test "a block inside a list item takes the indent of its fences off each line" {
    const block = try first_block("1. Add:\n\n   ```zig\n   const a = 1;\n   ```\n");
    try std.testing.expectEqual(3, block.line);
    try std.testing.expect(quotes(block, "const a = 1;\n"));
    try std.testing.expect(!block.marked);
}

test "a mark on the line before the fence must give a reason, at the indent of the fence" {
    try std.testing.expect((try first_block("<!-- not an excerpt: a template -->\n```zig\nx\n```\n")).marked);
    try std.testing.expect((try first_block("   <!-- not an excerpt: a template -->\n   ```zig\n   x\n   ```\n")).marked);
    try std.testing.expect(!(try first_block("<!-- not an excerpt:  -->\n```zig\nx\n```\n")).marked);
    try std.testing.expect(!(try first_block("<!-- not an excerpt: a template -->\n\n```zig\nx\n```\n")).marked);
    try std.testing.expect(!(try first_block("<!-- an excerpt -->\n```zig\nx\n```\n")).marked);
    try std.testing.expect(!(try first_block("<!-- not an excerpt: a template -->\n   ```zig\n   x\n   ```\n")).marked);
}

test "a document gives each of its Zig blocks, and none of another language" {
    var blocks = Blocks.init("```sh\nzig build\n```\n\n```zig\na\n```\n\n```zig\nb\nc\n```\n" ++
        "```zon\nd\n```\n```zigx\ne\n```\n``` zig title\nf\n```");
    try std.testing.expectEqualStrings("a", (try blocks.next()).?.text);
    const second = (try blocks.next()).?;
    try std.testing.expectEqualStrings("b\nc", second.text);
    try std.testing.expectEqual(9, second.line);
    // The language is the first word of the info string.
    try std.testing.expectEqualStrings("f", (try blocks.next()).?.text);
    try std.testing.expectEqual(null, try blocks.next());
    // A fence with an info string opens a block and closes none.
    try std.testing.expectEqualStrings("a\n```text\nb", (try first_block("```zig\na\n```text\nb\n```\n")).text);
    var unclosed = Blocks.init("```zig\na\n");
    try std.testing.expectError(error.UnclosedBlock, unclosed.next());
}
