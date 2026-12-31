//! Writes JSON Lines: one object on each line, for a program to read. `json_show.zig` says what the lines hold.
const std = @import("std");
const stdx = @import("stdx");

const Stringify = std.json.Stringify;
const Writer = std.Io.Writer;

pub const Error = Writer.Error;

/// One line. It has only printable ASCII, so that a text from a file or from AWS cannot control a terminal.
pub const Line = struct {
    json: Stringify,

    /// Starts a line, and its object.
    pub fn start(writer: *Writer, kind: []const u8) Error!Line {
        var line: Line = .{ .json = .{ .writer = writer, .options = .{ .escape_unicode = true } } };
        try line.json.beginObject();
        try line.member("type", kind);
        return line;
    }

    /// Ends the object and the line.
    pub fn end(line: *Line) Error!void {
        try line.json.endObject();
        try line.json.writer.writeByte('\n');
    }

    /// Writes the name of a member. A value must follow.
    pub fn name(line: *Line, text: []const u8) Error!void {
        try line.json.beginObjectFieldRaw();
        try line.write_quoted(&.{text});
        line.json.endObjectFieldRaw();
    }

    /// Writes the name of a member and its value: a number, a boolean, an enum, a text, or an optional of these. In a text,
    /// each byte that is not UTF-8 becomes U+FFFD, so that the value is always a string.
    pub fn member(line: *Line, key: []const u8, value: anytype) Error!void {
        switch (@TypeOf(value)) {
            []const u8 => try line.joined(key, &.{value}),
            ?[]const u8 => if (value) |text| try line.joined(key, &.{text}) else {
                try line.name(key);
                try line.json.write(null);
            },
            else => {
                try line.name(key);
                try line.json.write(value);
            },
        }
    }

    /// Writes the name of a member, and the parts of its text as one string.
    pub fn joined(line: *Line, key: []const u8, parts: []const []const u8) Error!void {
        try line.name(key);
        try line.json.beginWriteRaw();
        try line.write_quoted(parts);
        line.json.endWriteRaw();
    }

    /// Writes a text without a loss. JSON can hold only UTF-8, so other bytes become an object with their base 64.
    pub fn exact(line: *Line, text: []const u8) Error!void {
        if (std.unicode.utf8ValidateSlice(text)) return line.json.write(text);
        try line.json.beginObject();
        try line.name("base64");
        try line.json.print("\"{b64}\"", .{text});
        try line.json.endObject();
    }

    fn write_quoted(line: *Line, parts: []const []const u8) Error!void {
        const writer = line.json.writer;
        try writer.writeByte('"');
        for (parts) |part| {
            var rest = part;
            while (rest.len > 0) {
                const length = stdx.unicode.utf8.character_len(rest);
                if (length) |len| try Stringify.encodeJsonStringChars(rest[0..len], line.json.options, writer) else try writer.writeAll("\\ufffd");
                rest = rest[length orelse 1 ..];
            }
        }
        try writer.writeByte('"');
    }
};

fn expect_line(expected: []const u8, context: anytype, comptime write: fn (line: *Line, context: @TypeOf(context)) Error!void) !void {
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    var line: Line = try .start(&writer, "test");
    try write(&line, context);
    try line.end();
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

test "a line has only printable ASCII" {
    try expect_line("{\"type\":\"test\",\"a\":\"\\u001b[31m\\n\\u007f\\u202e\\u00e9\\ud83d\\ude00\"}\n", @as([]const u8, "\x1b[31m\n\x7f\u{202e}é😀"), struct {
        fn write(line: *Line, text: []const u8) Error!void {
            try line.member("a", text);
        }
    }.write);
}

test "an exact text that is not UTF-8 becomes base 64" {
    try expect_line("{\"type\":\"test\",\"a\":{\"base64\":\"" ++ "////" ** 33 ++ "/w==\"}}\n", @as([]const u8, "\xff" ** 100), struct {
        fn write(line: *Line, text: []const u8) Error!void {
            try line.name("a");
            try line.exact(text);
        }
    }.write);
}

test "a name and a member are strings for any bytes" {
    try expect_line("{\"type\":\"test\",\"a\\ufffdb\\ufffd\":\"\\ufffd.star\"}\n", {}, struct {
        fn write(line: *Line, _: void) Error!void {
            try line.member("a\xffb\xe2", @as([]const u8, "\xc3.star"));
        }
    }.write);
}
