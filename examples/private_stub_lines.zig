//! The first line of a text, and the bytes after it: the module of `examples/private_stub.zig`.
//! `line_len` is private, so a proof outside this file stubs it by its path (decision 49).

/// The bytes after the first line of `text` and its `\n`. The slip: when no `\n` ends the line,
/// the function skips a `\n` that is not there.
pub fn rest_slip(text: []const u8, width_max: usize) []const u8 {
    return text[line_len(text, width_max) + 1 ..];
}

/// The bytes after the first line of `text` and its `\n`, or the bytes after the line when no
/// `\n` ends it.
pub fn rest(text: []const u8, width_max: usize) []const u8 {
    const len = line_len(text, width_max);
    if (len == text.len or text[len] != '\n') return text[len..];
    return text[len + 1 ..];
}

/// The count of bytes of `text` before its first `\n`, at most `width_max`.
fn line_len(text: []const u8, width_max: usize) usize {
    const limit = @min(text.len, width_max);
    var index: usize = 0;
    while (index < limit and text[index] != '\n') index += 1;
    return index;
}
