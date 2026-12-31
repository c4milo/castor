//! Writes the arguments of `cloud_config` as JSON that a parser of YAML 1.1 reads in the same way. cloud-init has one. The
//! encoder of stdx writes the JSON, and this file adds the escapes that only YAML and cloud-init need.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../../limits.zig");
const stdx = @import("stdx");

const Encoder = stdx.encoding.json.Encoder;
const Token = stdx.encoding.json.Token;
const Value = alondra.Value;
const Writer = std.Io.Writer;

/// cloud-init reads the whole user data as MIME when this text is in the first 4096 bytes, in any case.
const mime_header = "mime-version:";
const mime_hyphen = std.mem.findScalar(u8, mime_header, '-').?;

/// The digits of the longest float, without an exponent.
const number_bytes_max = std.fmt.float.bufferSize(.decimal, f64) + ".0".len;

const Output = struct {
    encoder: Encoder,
    writer: *Writer,

    fn init(writer: *Writer) Output {
        var output: Output = .{ .encoder = undefined, .writer = writer };
        output.encoder.init(.text, .controls_and_separators, .minified, .target());
        return output;
    }

    fn write(output: *Output, token: Token) Writer.Error!void {
        try output.write_bytes(token, "");
    }

    fn write_bytes(output: *Output, token: Token, bytes: []const u8) Writer.Error!void {
        var buffer: [256]u8 = undefined;
        var rest = bytes;
        var is_written = false;
        while (!is_written) {
            // checker.zig refuses text that is not UTF-8, and a value that is too deep.
            const progress = output.encoder.encode(token, rest, &buffer) catch unreachable;
            try output.writer.writeAll(buffer[0..progress.written]);
            rest = rest[progress.consumed..];
            is_written = progress.status != .needs_space;
        }
    }

    /// Writes the key of an object or a text. The escapes that stdx does not have go between two pieces of the text.
    fn write_text(output: *Output, comptime kind: enum { name, string }, text: []const u8) Writer.Error!void {
        var start: usize = 0;
        for (0..text.len) |index| {
            const escape = find_escape(text, index) orelse continue;
            try output.write_bytes(@unionInit(Token, @tagName(kind), .more), text[start..index]);
            try output.writer.writeAll(escape.text);
            start = index + escape.len;
        }
        try output.write_bytes(@unionInit(Token, @tagName(kind), .last), text[start..]);
    }

    fn write_number(output: *Output, comptime format: []const u8, number: f64) Writer.Error!void {
        var buffer: [number_bytes_max]u8 = undefined;
        // YAML 1.1 reads `1e5` as a text, and `{d}` writes no exponent.
        const text = std.fmt.bufPrint(&buffer, format, .{number}) catch unreachable;
        try output.write_bytes(.{ .number = .last }, text);
    }
};

const Escape = struct {
    text: []const u8,
    /// The bytes that it replaces.
    len: usize,
};

/// The escape for the character at `index`, when stdx writes the character as it is and YAML or cloud-init does not accept it.
fn find_escape(text: []const u8, index: usize) ?Escape {
    const rest = text[index..];
    if (rest[0] == '-' and index >= mime_hyphen and std.ascii.startsWithIgnoreCase(text[index - mime_hyphen ..], mime_header)) return .{ .text = "\\u002d", .len = 1 };
    if (std.mem.startsWith(u8, rest, "\u{fffe}")) return .{ .text = "\\ufffe", .len = "\u{fffe}".len };
    if (std.mem.startsWith(u8, rest, "\u{ffff}")) return .{ .text = "\\uffff", .len = "\u{ffff}".len };
    return null;
}

/// Writes a value that checker.zig has checked.
pub fn write(writer: *Writer, value: anytype) Writer.Error!void {
    var output: Output = .init(writer);
    try write_value(&output, value);
}

fn write_value(output: *Output, value: anytype) Writer.Error!void {
    const Host = @TypeOf(value);
    if (Host == Value) return write_free_value(output, value);
    switch (@typeInfo(Host)) {
        .optional => {
            const known = value orelse return output.write(.null);
            try write_value(output, known);
        },
        .bool => try output.write(.{ .boolean = value }),
        .int => try output.write(.{ .signed = value }),
        .float => try output.write_number("{d}", value),
        .@"enum" => try output.write_text(.string, @tagName(value)),
        .pointer => try if (Host == []const u8) output.write_text(.string, value) else write_list(output, value),
        .@"union" => switch (value) {
            inline else => |variant| try write_value(output, variant),
        },
        .@"struct" => try if (@hasDecl(Host, "is_dict")) write_dict(output, value.entries) else write_record(output, value),
        else => comptime unreachable,
    }
}

fn write_record(output: *Output, record: anytype) Writer.Error!void {
    const Record = @TypeOf(record);
    try output.write(.begin_object);
    inline for (@typeInfo(Record).@"struct".fields) |field| {
        const value = @field(record, field.name);
        if (@typeInfo(field.type) != .optional or value != null) {
            const is_refused = @hasDecl(Record, "refusals") and @hasField(@TypeOf(Record.refusals), field.name);
            // The checker lets only None through, which means no value.
            if (!is_refused) {
                const has_other_key = @hasDecl(Record, "keys") and @hasField(@TypeOf(Record.keys), field.name);
                try output.write_text(.name, if (has_other_key) @field(Record.keys, field.name) else field.name);
                try write_value(output, value);
            }
        }
    }
    try output.write(.end_object);
}

fn write_list(output: *Output, list: anytype) Writer.Error!void {
    try output.write(.begin_array);
    for (list) |element| try write_value(output, element);
    try output.write(.end_array);
}

fn write_dict(output: *Output, entries: anytype) Writer.Error!void {
    try output.write(.begin_object);
    for (entries) |entry| {
        try output.write_text(.name, if (@TypeOf(entry.key) == Value) entry.key.text().? else entry.key);
        try write_value(output, entry.value);
    }
    try output.write(.end_object);
}

/// The elements of a list or of a tuple.
pub fn elements_of(value: Value) []const Value {
    return if (value.as(alondra.object.List)) |list| list.slice() else value.cast(alondra.object.Tuple).slice();
}

fn write_free_value(output: *Output, value: Value) Writer.Error!void {
    switch (value.kind()) {
        .none => try output.write(.null),
        .boolean => try output.write(.{ .boolean = value == .true }),
        .integer => try output.write(.{ .signed = value.to_i64().? }),
        .float => {
            const number = value.cast(alondra.object.Float).number;
            // A program that reads the setting can treat `1` and `1.0` in two ways.
            try if (number == @trunc(number)) output.write_number("{d}.0", number) else output.write_number("{d}", number);
        },
        .string => try output.write_text(.string, value.text().?),
        .list, .tuple => try write_list(output, elements_of(value)),
        .dict => try write_dict(output, value.cast(alondra.object.Dict).table.all()),
        else => unreachable,
    }
}

/// Whether PyYAML reads the text as a key. It counts the characters in the file. The text must be UTF-8.
pub fn is_key(text: []const u8) bool {
    // A character has 4 bytes or fewer, so a text that is too long for this has too many of them.
    var buffer: [4 * limits.cloud_config_key_characters_max + "\"\"".len]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    write(&writer, text) catch return false;
    const characters = std.unicode.utf8CountCodepoints(writer.buffered()) catch unreachable;
    return characters <= limits.cloud_config_key_characters_max + "\"\"".len;
}

fn expect_json(expected: []const u8, value: anytype) !void {
    var buffer: [2048]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write(&writer, value);
    try std.testing.expectEqualStrings(expected, writer.buffered());
}

fn expect_text(expected: []const u8, text: []const u8) !void {
    try expect_json(expected, text);
}

test "a text has no character that YAML changes or refuses" {
    try expect_text("\"a\\\"b\\\\c\\n\\r\\t\"", "a\"b\\c\n\r\t");
    try expect_text("\"\\u0000\\b\\u000b\\f\\u001f\\u007f\\u0085\\u009f\"", "\x00\x08\x0b\x0c\x1f\x7f\u{85}\u{9f}");
    try expect_text("\"\\u2028\\u2029\\ufffe\\uffff\"", "\u{2028}\u{2029}\u{fffe}\u{ffff}");
    try expect_text("\"é\u{a0}\u{2027}\u{fffd}😀/\"", "é\u{a0}\u{2027}\u{fffd}😀/");
    // Longer than what the encoder writes at once.
    try expect_text("\"" ++ "é\\u0085" ** 200 ++ "\"", "é\u{85}" ** 200);
}

test "a text cannot make cloud-init read the file as MIME" {
    try expect_text("\"MIME\\u002dVersion: 1.0, mime\\u002dversion:\"", "MIME-Version: 1.0, mime-version:");
    try expect_text("\"mime-version, -version:, mime-\"", "mime-version, -version:, mime-");
}

test "a number has no exponent" {
    try expect_json("100000000000000000000", @as(f64, 1e20));
    try expect_json("0.0000001", @as(f64, 1e-7));
    try expect_json("30", @as(f64, 30));
    try expect_json("-9223372036854775808", @as(i64, std.math.minInt(i64)));
}

test "a key has as many characters as PyYAML allows" {
    const max = limits.cloud_config_key_characters_max;
    for ([_][]const u8{ "", "😀" ** max, "\n" ** (max / 2) }) |text| try std.testing.expect(is_key(text));
    for ([_][]const u8{ "a" ** (max + 1), "😀" ** (max + 1), "\n" ** (max / 2 + 1) }) |text| try std.testing.expect(!is_key(text));
}
