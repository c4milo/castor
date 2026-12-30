//! Writes the declared images and then the resources, each in the order of the calls, in the notation of the files.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("resources/aws.zig");
const dique = @import("dique");
const oci_image = @import("oci_image.zig");

const Configuration = @import("configuration.zig").Configuration;
const Writer = std.Io.Writer;
const Error = Writer.Error;
const ResourceList = aws.ResourceList;
const text_module = dique.text;

pub fn show(configuration: *const Configuration, writer: *Writer) Error!void {
    try show_images(configuration, writer);
    try show_resources(&configuration.resources, writer);
    const images = configuration.images.entries.items.len;
    const resources = configuration.resources.entries.items.len;
    if (images == 0 or resources > 0) try write_count(writer, resources, "resource");
    if (images > 0 and resources > 0) try writer.writeAll(" and ");
    if (images > 0) try write_count(writer, images, "image");
    try writer.writeByte('\n');
}

fn write_count(writer: *Writer, count: usize, noun: []const u8) Error!void {
    try writer.print("{d} {s}{s}", .{ count, noun, if (count == 1) "" else "s" });
}

fn show_resources(resources: *const ResourceList, writer: *Writer) Error!void {
    const printer: Printer = .{ .resources = resources, .writer = writer };
    for (resources.entries.items) |entry| {
        switch (entry.resource) {
            inline else => |declared, tag| {
                try write_heading(writer, @tagName(tag), declared, &entry.trace);
                try printer.write_fields(declared);
            },
        }
        try writer.writeByte('\n');
    }
}

/// Writes each image with its digest.
fn show_images(configuration: *const Configuration, writer: *Writer) Error!void {
    const printer: Printer = .{ .resources = &configuration.resources, .writer = writer };
    for (configuration.images.entries.items) |image| {
        const declaration = image.declaration;
        try write_heading(writer, oci_image.function, declaration, &image.trace);
        try writer.writeAll("    files        = {\n");
        var columns: usize = 0;
        for (declaration.files.entries) |file| columns = @max(columns, columns_of(file.key));
        for (declaration.files.entries) |file| {
            try writer.writeAll("        ");
            try write_text(writer, file.key);
            try writer.writeAll(": ");
            try writer.splatByteAll(' ', columns - columns_of(file.key));
            try write_text(writer, file.value);
            try writer.writeAll(",\n");
        }
        try writer.print("    }}\n    architecture = \"{t}\"\n    entrypoint   = ", .{declaration.architecture});
        try printer.write_value(declaration.entrypoint);
        try writer.print("\n    digest       = \"{s}\"\n\n", .{image.digest.text()});
    }
}

/// Writes the title, and where the files declare it.
pub fn write_heading(writer: *Writer, function: []const u8, declared: anytype, trace: *const alondra.StackTrace) Error!void {
    try write_title(writer, function, declared);
    const position = trace.call(0).position;
    try writer.print("  # {f}:{d}\n", .{ VisibleText{ .text = position.file }, position.line });
}

/// Writes the function, and the name of a resource that has one: `aws_vpc "web"`.
pub fn write_title(writer: *Writer, function: []const u8, declared: anytype) Error!void {
    try writer.writeAll(function);
    if (!@hasField(@TypeOf(declared), "name")) return;
    try writer.writeByte(' ');
    try write_text(writer, declared.name);
}

/// Writes the values of the resources. A reference needs the list, to name what it stands for.
pub const Printer = struct {
    resources: *const ResourceList,
    writer: *Writer,

    /// Writes a line for each field that has a value. The values start in one column.
    fn write_fields(printer: Printer, declared: anytype) Error!void {
        const fields = @typeInfo(@TypeOf(declared)).@"struct".fields;
        var columns: usize = 0;
        inline for (fields) |field| {
            if (is_shown(field, declared)) columns = @max(columns, field.name.len);
        }
        inline for (fields) |field| {
            const value = @field(declared, field.name);
            if (is_shown(field, declared)) {
                try printer.writer.writeAll("    " ++ field.name);
                try printer.writer.splatByteAll(' ', columns - field.name.len);
                try printer.writer.writeAll(" = ");
                try printer.write_value(value);
                try printer.writer.writeByte('\n');
            }
        }
    }

    pub fn write_value(printer: Printer, value: anytype) Error!void {
        const Type = @TypeOf(value);
        if (Type == []const u8) return write_text(printer.writer, value);
        switch (@typeInfo(Type)) {
            .bool => try printer.writer.writeAll(if (value) "True" else "False"),
            .int => try printer.writer.print("{d}", .{value}),
            .@"enum" => try write_text(printer.writer, @tagName(value)),
            .optional => if (value) |inner| try printer.write_value(inner) else try printer.writer.writeAll("None"),
            .pointer => try printer.write_list(value),
            .@"struct" => {
                if (@hasDecl(Type, "is_dict")) return printer.write_dict(value);
                if (@hasDecl(Type, "is_handle")) return printer.write_reference(value);
                try printer.write_record(value);
            },
            else => comptime unreachable,
        }
    }

    fn write_list(printer: Printer, items: anytype) Error!void {
        try printer.writer.writeByte('[');
        for (items, 0..) |item, index| {
            if (index > 0) try printer.writer.writeAll(", ");
            try printer.write_value(item);
        }
        try printer.writer.writeByte(']');
    }

    fn write_dict(printer: Printer, dict: anytype) Error!void {
        try printer.writer.writeByte('{');
        for (dict.entries, 0..) |entry, index| {
            if (index > 0) try printer.writer.writeAll(", ");
            try write_text(printer.writer, entry.key);
            try printer.writer.writeAll(": ");
            try printer.write_value(entry.value);
        }
        try printer.writer.writeByte('}');
    }

    /// Writes a value such as `Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")`.
    fn write_record(printer: Printer, record: anytype) Error!void {
        const full_name = @typeName(@TypeOf(record));
        try printer.writer.writeAll(comptime full_name[std.mem.findScalarLast(u8, full_name, '.').? + 1 ..]);
        try printer.writer.writeByte('(');
        var is_first = true;
        inline for (@typeInfo(@TypeOf(record)).@"struct".fields) |field| {
            const value = @field(record, field.name);
            const is_default = if (field.type == bool) value == field.defaultValue() else false;
            if (has_value(field, value) and !is_default) {
                if (!is_first) try printer.writer.writeAll(", ");
                is_first = false;
                try printer.writer.writeAll(field.name ++ " = ");
                try printer.write_value(value);
            }
        }
        try printer.writer.writeByte(')');
    }

    /// Writes what a handle stands for: `aws_vpc "web"`, or `aws_region "us-east-1" in aws_account "production" (111122223333)`.
    /// When another account or region has a resource with the same type and name, the account or the region follows the name.
    fn write_reference(printer: Printer, handle: anytype) Error!void {
        const target = printer.resources.get(handle);
        if (@TypeOf(target) == aws.Account) {
            try write_title(printer.writer, "aws_account", target);
            return printer.writer.print(" ({s})", .{target.id});
        }
        if (@TypeOf(target) == aws.Region) {
            try write_title(printer.writer, "aws_region", target);
            try printer.writer.writeAll(" in ");
            return printer.write_reference(target.account);
        }
        try write_title(printer.writer, comptime aws.function_of(@TypeOf(target)), target);
        if (!printer.has_unique_name(target)) {
            const location = printer.resources.location_of(target);
            try printer.writer.writeAll(" in ");
            if (location.region) |region| try printer.write_reference(region) else try printer.write_reference(location.account);
        }
    }

    /// Whether no other account or region has a resource with the same type and name.
    fn has_unique_name(printer: Printer, target: anytype) bool {
        var count: usize = 0;
        var others = printer.resources.all(@TypeOf(target));
        while (others.next()) |other| {
            if (std.mem.eql(u8, other.name, target.name)) count += 1;
        }
        return count == 1;
    }
};

/// Whether a resource has a line for the field. Its title has the name.
fn is_shown(comptime field: std.builtin.Type.StructField, declared: anytype) bool {
    if (comptime std.mem.eql(u8, field.name, "name")) return false;
    return has_value(field, @field(declared, field.name));
}

/// Whether a value says something. An empty list does when the file must give the list: `egress = []` lets
/// no traffic out.
fn has_value(comptime field: std.builtin.Type.StructField, value: field.type) bool {
    return switch (@typeInfo(field.type)) {
        .optional => value != null,
        .pointer => value.len > 0 or field.default_value_ptr == null or field.type == []const u8,
        .@"struct" => !@hasDecl(field.type, "is_dict") or value.entries.len > 0,
        else => true,
    };
}

fn write_text(writer: *Writer, text: []const u8) Error!void {
    try writer.writeByte('"');
    try write_visible(writer, text, .quoted);
    try writer.writeByte('"');
}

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
fn columns_of(text: []const u8) usize {
    var columns: usize = 0;
    var rest = text;
    while (rest.len > 0) {
        const length = visible_length(rest, .quoted);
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
    try write_text(&writer, "a\"\\\n\x1b[31m é\u{9b}1m\xff\u{202e}\u{a0}");
    try std.testing.expectEqualStrings("\"a\\\"\\\\\\n\\x1b[31m é\\xc2\\x9b1m\\xff\\xe2\\x80\\xae\\xc2\\xa0\"", writer.buffered());
}

test "the columns of a text are those of what a reader sees" {
    try std.testing.expectEqual(3, columns_of("é/a"));
    try std.testing.expectEqual("\\\"\\n\\x1b\\xff".len, columns_of("\"\n\x1b\xff"));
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
