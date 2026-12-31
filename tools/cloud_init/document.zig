//! Writes the page with the names of all types, their fields and their texts.
const std = @import("std");
const Choices = @import("type_writer.zig").Choices;
const shape_module = @import("shape.zig");

const Field = shape_module.Field;
const Record = shape_module.Record;
const Shape = shape_module.Shape;
const Writer = std.Io.Writer;

/// The first record has the arguments of `cloud_config`.
pub fn write(writer: *Writer, records: []const *const Record, choices: *const Choices, version: []const u8) Writer.Error!void {
    try writer.print(
        \\# The types of cloud_config
        \\
        \\`zig build cloud-init-types` writes this page from the schema of cloud-init {s}. [cloud_config.md](cloud_config.md)
        \\shows how to use the types, and the [documentation of cloud-init](https://docs.cloud-init.io/en/latest/reference/modules.html)
        \\says what each key does. A `?` marks an optional argument.
        \\
        \\## Arguments of cloud_config
        \\
        \\All arguments are optional.
        \\
        \\
    , .{version});
    for (records[0].fields) |field| {
        if (field.refusal != null) continue;
        try writer.print("- `{s}`: `", .{field.name});
        try write_annotation(writer, field.shape);
        try writer.writeAll("`\n");
    }
    try write_types(writer, records[1..]);
    try write_choices(writer, choices);
    try writer.writeAll("\n## Arguments that castor refuses\n\n| Argument | Why |\n| --- | --- |\n");
    try write_refusals(writer, "cloud_config", records[0]);
    for (records[1..]) |record| try write_refusals(writer, record.name, record);
}

fn write_types(writer: *Writer, records: []const *const Record) Writer.Error!void {
    try writer.writeAll("\n## Types with arguments\n");
    for (records) |record| {
        try writer.print("\n### cloud_init.{s}\n\n", .{record.name});
        try write_fields(writer, record);
    }
}

fn write_choices(writer: *Writer, choices: *const Choices) Writer.Error!void {
    try writer.writeAll("\n## Fixed texts\n\nAn argument of one of these types takes only the texts in its row.\n\n| Type | Texts |\n| --- | --- |\n");
    for (choices.keys(), choices.values()) |name, texts| {
        try writer.print("| `cloud_init.{s}` | ", .{name});
        for (texts, 0..) |text, index| try writer.print("{s}`{s}`", .{ if (index > 0) ", " else "", text });
        try writer.writeAll(" |\n");
    }
}

/// The name of the function or of the type comes first, as in a file.
fn write_refusals(writer: *Writer, name: []const u8, record: *const Record) Writer.Error!void {
    for (record.fields) |field| {
        const refusal = field.refusal orelse continue;
        try writer.print("| `{s}` of `{s}` | {s} |\n", .{ field.name, name, refusal });
    }
}

fn write_fields(writer: *Writer, record: *const Record) Writer.Error!void {
    // The required ones first.
    for ([_]bool{ true, false }) |is_required| for (record.fields) |field| {
        if (field.refusal != null or field.is_required != is_required) continue;
        try writer.print("- `{s}{s}`: `", .{ field.name, if (is_required) "" else "?" });
        try write_annotation(writer, field.shape);
        try writer.writeAll("`\n");
    };
}

/// The type as in an annotation of a file.
fn write_annotation(writer: *Writer, shape: *const Shape) Writer.Error!void {
    if (shape.is_any) return writer.writeAll("typing.Any");
    var count: usize = 0;
    for ([_]struct { bool, []const u8 }{
        .{ shape.is_boolean, "bool" },
        .{ shape.is_number, "float" },
        .{ shape.is_integer and !shape.is_number, "int" },
        .{ shape.is_text, "str" },
    }) |part| if (part[0]) try write_name(writer, &count, "", part[1]);
    if (shape.choices.items.len > 0) try write_name(writer, &count, "cloud_init.", shape.choice_name);
    if (shape.element) |element| {
        try write_name(writer, &count, "", "list[");
        try write_annotation(writer, element);
        try writer.writeAll(if (element.is_null) " | None]" else "]");
    }
    if (shape.entry) |entry| {
        try write_name(writer, &count, "", "dict[str, ");
        try write_annotation(writer, entry);
        try writer.writeAll("]");
    }
    for (shape.records.items) |record| try write_name(writer, &count, "cloud_init.", record.name);
}

fn write_name(writer: *Writer, count: *usize, module: []const u8, name: []const u8) Writer.Error!void {
    try writer.print("{s}{s}{s}", .{ if (count.* > 0) " | " else "", module, name });
    count.* += 1;
}
