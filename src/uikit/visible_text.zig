//! A text from a file, written so that a terminal obeys nothing in it.
const std = @import("std");
const text_module = @import("dique").text;

const Writer = std.Io.Writer;
const Error = Writer.Error;

/// What a text is part of: a string in quotes, lines that a file prints, or a line of castor, such as a path.
const Context = enum { quoted, printed, line };

/// Writes a text. It escapes the control characters, which a terminal could obey, the characters that a reader cannot
/// see or takes for a space, and the bytes that are not UTF-8. A printed text keeps its line ends and its tabs.
fn write_visible(writer: *Writer, text: []const u8, context: Context) Error!void {
    var rest = text;
    while (rest.len > 0) {
        const length = visible_length(rest, context);
        if (length == 0) try write_escaped(writer, rest[0]) else try writer.writeAll(rest[0..length]);
        rest = rest[@max(length, 1)..];
    }
}

/// The columns that `write_visible` takes for a quoted text, when each character takes one.
pub fn columns_of(text: []const u8) usize {
    return columns_in(text, .quoted);
}

/// The bytes of the first character, or 1 for a byte that is not UTF-8.
pub fn character_length(text: []const u8) usize {
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return 1;
    return if (length <= text.len and std.unicode.utf8ValidateSlice(text[0..length])) length else 1;
}

pub fn columns_in(text: []const u8, context: Context) usize {
    var columns: usize = 0;
    var rest = text;
    while (rest.len > 0) {
        const length = visible_length(rest, context);
        columns += if (length > 0) 1 else switch (rest[0]) {
            '\n', '\t', '"', '\\' => 2,
            else => 4,
        };
        rest = rest[@max(length, 1)..];
    }
    return columns;
}

/// Formats a text from a file, so that a terminal obeys nothing in it.
pub const VisibleText = struct {
    text: []const u8,
    context: Context = .line,

    pub fn format(visible: VisibleText, writer: *Writer) Error!void {
        try write_visible(writer, visible.text, visible.context);
    }
};

/// Counts the columns of what a canvas without colors writes, when each character takes one. The text must be UTF-8, as
/// `VisibleText` writes it.
pub const ColumnCounter = struct {
    /// It must not move while something writes to it.
    writer: Writer = .{ .buffer = &.{}, .vtable = &.{ .drain = drain } },
    columns: usize = 0,

    fn drain(writer: *Writer, data: []const []const u8, splat: usize) Error!usize {
        const counter: *ColumnCounter = @alignCast(@fieldParentPtr("writer", writer));
        var bytes: usize = 0;
        for (data, 0..) |text, index| {
            const times = if (index + 1 == data.len) splat else 1;
            bytes += text.len * times;
            for (text) |byte| {
                // The other bytes of a character start with the bits 10.
                if (byte & 0xc0 != 0x80) counter.columns += times;
            }
        }
        return bytes;
    }
};

/// The bytes of the first character, or 0 when `write_visible` escapes its first byte.
fn visible_length(text: []const u8, context: Context) usize {
    const length = std.unicode.utf8ByteSequenceLength(text[0]) catch return 0;
    if (length > text.len) return 0;
    const character = std.unicode.utf8Decode(text[0..length]) catch return 0;
    if (is_invisible(character)) return 0;
    const is_escaped = switch (context) {
        .quoted => text_module.is_control(character) or character == '"' or character == '\\',
        .line => text_module.is_control(character),
        .printed => text_module.is_control(character) and character != '\n' and character != '\t',
    };
    return if (is_escaped) 0 else length;
}

/// Whether a reader cannot see the character, or takes it for a space. Some of these characters also change the order of the text around them, so
/// that a line does not show what AWS gets.
fn is_invisible(character: u21) bool {
    return switch (character) {
        // The property Default_Ignorable_Code_Point of Unicode.
        0xad, 0x34f, 0x61c, 0x115f...0x1160, 0x17b4...0x17b5, 0x180b...0x180f, 0x200b...0x200f, 0x202a...0x202e => true,
        0x2060...0x206f, 0x3164, 0xfe00...0xfe0f, 0xfeff, 0xffa0, 0xfff0...0xfff8 => true,
        0x1bca0...0x1bca3, 0x1d173...0x1d17a, 0xe0000...0xe0fff => true,
        // What looks like the ASCII space.
        0xa0, 0x1680, 0x2000...0x200a, 0x202f, 0x205f, 0x2800, 0x3000 => true,
        // The separators of lines and paragraphs, and the annotations.
        0x2028...0x2029, 0xfff9...0xfffb => true,
        else => false,
    };
}

fn write_escaped(writer: *Writer, byte: u8) Error!void {
    switch (byte) {
        '\n' => try writer.writeAll("\\n"),
        '\t' => try writer.writeAll("\\t"),
        '"', '\\' => try writer.print("\\{c}", .{byte}),
        else => try writer.print("\\x{x:0>2}", .{byte}),
    }
}

test "a text shows its control characters and its invisible characters" {
    var buffer: [64]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writer.print("\"{f}\"", .{VisibleText{ .text = "a\"\\\n\x1b[31m é\u{9b}1m\xff\u{202e}\u{a0}", .context = .quoted }});
    try std.testing.expectEqualStrings("\"a\\\"\\\\\\n\\x1b[31m é\\xc2\\x9b1m\\xff\\xe2\\x80\\xae\\xc2\\xa0\"", writer.buffered());
}

test "the columns of a text are those of what a reader sees" {
    try std.testing.expectEqual(3, columns_of("é/a"));
    try std.testing.expectEqual("\\\"\\n\\x1b\\xff".len, columns_of("\"\n\x1b\xff"));
}

test "a counter has the columns of all the texts" {
    var counter: ColumnCounter = .{};
    try counter.writer.print("{s} → {f}", .{ "diseño", VisibleText{ .text = "é\n" } });
    try counter.writer.splatByteAll(' ', 3);
    try std.testing.expectEqual("diseno > e\\n   ".len, counter.columns);
}

test "a printed line keeps its tabs, line ends and quotes" {
    var buffer: [64]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writer.print("{f}", .{VisibleText{ .text = "a\t\"b\"\n\x1b[31m\\", .context = .printed }});
    try std.testing.expectEqualStrings("a\t\"b\"\n\\x1b[31m\\", writer.buffered());
}

test "a path shows its line ends" {
    var buffer: [64]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writer.print("{f}", .{VisibleText{ .text = "a\n\x1b[8m.star" }});
    try std.testing.expectEqualStrings("a\\n\\x1b[8m.star", writer.buffered());
}
