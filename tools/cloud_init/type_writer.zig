//! Writes types.zig: a struct for each object of the schema, and an enum for each list of a few texts.
const std = @import("std");
const Kinds = @import("constraint").Constraint.Kinds;
const shape_module = @import("shape.zig");

const Allocator = std.mem.Allocator;
const Constraint = shape_module.Constraint;
const Field = shape_module.Field;
const Record = shape_module.Record;
const Setting = shape_module.Setting;
const Shape = shape_module.Shape;
const Writer = std.Io.Writer;

pub const Choices = std.StringArrayHashMapUnmanaged([]const []const u8);
const Error = Allocator.Error || Writer.Error || error{UnsupportedSchema};

pub const TypeWriter = struct {
    arena: Allocator,
    writer: *Writer,
    /// The texts of each enum, in the order of the first use.
    choices: Choices = .empty,

    pub fn write_file(types: *TypeWriter, records: []const *const Record, version: []const u8) Error!void {
        try types.writer.print(
            \\//! The arguments of `cloud_config`, from the schema of cloud-init {s}. `zig build cloud-init-types` writes this
            \\//! file: change tools/cloud_init/overrides.zon, and not this file.
            \\const alondra = @import("alondra");
            \\const Constraint = @import("constraint.zig").Constraint;
            \\
            \\const Dict = alondra.Dict;
            \\/// A key that castor refuses with a message of its own, so it takes every value.
            \\const Refused = ?alondra.Value;
            \\
            \\const module_name = "cloud_init";
            \\
            \\
        , .{version});
        for (records) |record| try types.write_record(record);
        for (types.choices.keys(), types.choices.values()) |name, texts| {
            for (records) |record| if (std.mem.eql(u8, record.name, name)) return refuse(name, "an object and an enum have this name");
            try types.write_enum(name, texts);
        }
        try types.writer.writeAll("/// The types of the module `cloud_init`. The arguments of `cloud_config` itself are those of `CloudConfig`.\npub const module_types = .{\n");
        for (records[1..]) |record| try types.writer.print("{s},\n", .{record.name});
        for (types.choices.keys()) |name| try types.writer.print("{s},\n", .{name});
        try types.writer.writeAll("};\n");
    }

    fn refuse(name: []const u8, message: []const u8) error{UnsupportedSchema} {
        std.debug.print("{s}: {s}\n", .{ name, message });
        return error.UnsupportedSchema;
    }

    fn write_record(types: *TypeWriter, record: *const Record) Error!void {
        const writer = types.writer;
        try writer.print("pub const {s} = struct {{\n", .{record.name});
        // A struct needs its required fields first only for the reader.
        for (record.fields) |field| if (field.is_required) try types.write_field(field);
        for (record.fields) |field| if (!field.is_required) try types.write_field(field);
        try writer.writeAll("\npub const starlark_module = module_name;\n");
        try types.write_keys(record.fields);
        try types.write_refusals(record.fields);
        try types.write_constraints(record.fields);
        // A required field is enough for a minimum of one.
        if (record.fields_min > count_required(record.fields)) try writer.print("pub const fields_min = {d};\n", .{record.fields_min});
        if (record.exactly_one_of.len > 0) {
            try writer.writeAll("pub const exactly_one_of = ");
            try types.write_texts(record.exactly_one_of);
            try writer.writeAll(";\n");
        }
        try writer.writeAll("};\n\n");
    }

    fn count_required(fields: []const Field) usize {
        var count: usize = 0;
        for (fields) |field| count += @intFromBool(field.is_required);
        return count;
    }

    fn write_field(types: *TypeWriter, field: Field) Error!void {
        const writer = types.writer;
        try writer.print("{f}: ", .{std.zig.fmtId(field.name)});
        if (field.refusal != null) return writer.writeAll("Refused = null,\n");
        // `Value` has a value for None.
        if (!field.is_required) try writer.writeAll("?");
        try types.write_type(field.shape);
        try writer.writeAll(if (field.is_required) ",\n" else " = null,\n");
    }

    fn write_keys(types: *TypeWriter, fields: []const Field) Error!void {
        var is_open = false;
        for (fields) |field| {
            if (std.mem.eql(u8, field.key, field.name)) continue;
            if (!is_open) try types.writer.writeAll("/// The keys in the file of cloud-init that Starlark cannot have as a name.\npub const keys = .{\n");
            is_open = true;
            try types.writer.print(".{f} = \"{f}\",\n", .{ std.zig.fmtId(field.name), std.zig.fmtString(field.key) });
        }
        if (is_open) try types.writer.writeAll("};\n");
    }

    fn write_refusals(types: *TypeWriter, fields: []const Field) Error!void {
        var is_open = false;
        for (fields) |field| {
            const refusal = field.refusal orelse continue;
            if (!is_open) try types.writer.writeAll("pub const refusals = .{\n");
            is_open = true;
            try types.writer.print(".{f} = \"{f}\",\n", .{ std.zig.fmtId(field.name), std.zig.fmtString(refusal) });
        }
        if (is_open) try types.writer.writeAll("};\n");
    }

    fn write_constraints(types: *TypeWriter, fields: []const Field) Error!void {
        var is_open = false;
        for (fields) |field| {
            if (!is_constrained(field.shape)) continue;
            if (!is_open) try types.writer.writeAll("pub const constraints = .{\n");
            is_open = true;
            try types.writer.print(".{f} = Constraint{{", .{std.zig.fmtId(field.name)});
            try types.write_constraint(field.shape);
            try types.writer.writeAll("},\n");
        }
        if (is_open) try types.writer.writeAll("};\n");
    }

    fn write_type(types: *TypeWriter, shape: *const Shape) Error!void {
        if (shape.is_any) return types.writer.writeAll("alondra.Value");
        const is_union = shape.count_variants() > 1;
        if (is_union) try types.writer.writeAll("union(enum) {\n");
        if (shape.is_boolean) try types.write_variant(is_union, "boolean", "bool");
        if (shape.is_number) try types.write_variant(is_union, "number", "f64");
        if (shape.is_integer and !shape.is_number) try types.write_variant(is_union, "integer", "i64");
        if (shape.is_text) try types.write_variant(is_union, "text", "[]const u8");
        if (shape.choices.items.len > 0) try types.write_variant(is_union, "choice", try types.add_choices(shape));
        if (shape.element) |element| try types.write_collection(is_union, "list", "[]const ", element, "");
        if (shape.entry) |entry| try types.write_collection(is_union, "dict", "Dict([]const u8, ", entry, ")");
        for (shape.records.items) |record| try types.write_variant(is_union, try types.variant_name(record.name), record.name);
        if (is_union) try types.writer.writeAll("}");
    }

    fn write_variant(types: *TypeWriter, is_union: bool, name: []const u8, type_name: []const u8) Error!void {
        if (is_union) return types.writer.print("{s}: {s},\n", .{ name, type_name });
        try types.writer.writeAll(type_name);
    }

    /// `start` and `end` are what the type has around that of its elements.
    fn write_collection(types: *TypeWriter, is_union: bool, name: []const u8, start: []const u8, element: *const Shape, end: []const u8) Error!void {
        if (is_union) try types.writer.print("{s}: ", .{name});
        try types.writer.print("{s}{s}", .{ start, if (element.is_null) "?" else "" });
        try types.write_type(element);
        try types.writer.print("{s}{s}", .{ end, if (is_union) ",\n" else "" });
    }

    /// `AptSource` gives `apt_source`.
    fn variant_name(types: *TypeWriter, name: []const u8) Error![]const u8 {
        var result: std.ArrayList(u8) = .empty;
        for (name, 0..) |byte, index| {
            if (index > 0 and std.ascii.isUpper(byte)) try result.append(types.arena, '_');
            try result.append(types.arena, std.ascii.toLower(byte));
        }
        return result.items;
    }

    fn add_choices(types: *TypeWriter, shape: *const Shape) Error![]const u8 {
        const name = shape.choice_name;
        if (name.len == 0) return refuse(shape.choices.items[0], "the enum with this text has no name");
        const known = try types.choices.getOrPut(types.arena, name);
        if (known.found_existing) {
            if (known.value_ptr.*.ptr != shape.choices.items.ptr and !are_equal(known.value_ptr.*, shape.choices.items)) return refuse(name, "two enums have this name");
        } else known.value_ptr.* = shape.choices.items;
        return name;
    }

    fn are_equal(left: []const []const u8, right: []const []const u8) bool {
        if (left.len != right.len) return false;
        for (left, right) |one, other| {
            if (!std.mem.eql(u8, one, other)) return false;
        }
        return true;
    }

    fn write_enum(types: *TypeWriter, name: []const u8, texts: []const []const u8) Error!void {
        try types.writer.print("pub const {s} = enum {{\n", .{name});
        for (texts) |text| try types.writer.print("{f},\n", .{std.zig.fmtId(text)});
        try types.writer.writeAll("\npub const starlark_module = module_name;\n};\n\n");
    }

    fn write_texts(types: *TypeWriter, texts: []const []const u8) Error!void {
        try types.writer.writeAll("[_][]const u8{");
        try types.write_text_list(texts);
        try types.writer.writeAll("}");
    }

    fn write_text_list(types: *TypeWriter, texts: []const []const u8) Error!void {
        for (texts, 0..) |text, index| try types.writer.print("{s}\"{f}\"", .{ if (index > 0) ", " else "", std.zig.fmtString(text) });
    }

    fn is_constrained(shape: *const Shape) bool {
        if (shape.element) |element| if (is_constrained(element)) return true;
        if (shape.entry) |entry| if (is_constrained(entry)) return true;
        return !std.meta.eql(shape.constraint, Constraint{});
    }

    /// The parts of a constraint, without the braces around them.
    fn write_constraint(types: *TypeWriter, shape: *const Shape) Error!void {
        const writer = types.writer;
        const constraint = shape.constraint;
        if (constraint.elements_min > 0) try writer.print(".elements_min = {d},", .{constraint.elements_min});
        if (constraint.elements_max) |maximum| try writer.print(".elements_max = {d},", .{maximum});
        if (constraint.is_unique) try writer.writeAll(".is_unique = true,");
        if (constraint.entries_min > 0) try writer.print(".entries_min = {d},", .{constraint.entries_min});
        if (constraint.number_min) |minimum| try writer.print(".number_min = {d},", .{minimum});
        if (constraint.form) |form| try writer.print(".form = .{t},", .{form});
        if (constraint.key_form) |form| try writer.print(".key_form = .{t},", .{form});
        try types.write_text_part("texts", constraint.texts);
        try types.write_text_part("any_of", constraint.any_of);
        if (constraint.settings.len > 0) {
            try writer.writeAll(".settings = &.{\n");
            for (constraint.settings) |setting| try types.write_setting(setting);
            try writer.writeAll("},");
        }
        try types.write_inner("element", shape.element);
        try types.write_inner("entry", shape.entry);
    }

    fn write_text_part(types: *TypeWriter, name: []const u8, texts: []const []const u8) Error!void {
        if (texts.len == 0) return;
        try types.writer.print(".{s} = &.{{", .{name});
        try types.write_text_list(texts);
        try types.writer.writeAll("},");
    }

    fn write_inner(types: *TypeWriter, name: []const u8, shape: ?*const Shape) Error!void {
        const inner = shape orelse return;
        if (!is_constrained(inner)) return;
        try types.writer.print(".{s} = &.{{", .{name});
        try types.write_constraint(inner);
        try types.writer.writeAll("},");
    }

    fn write_kinds(types: *TypeWriter, shape: *const Shape) Error!void {
        const kinds: Kinds = .{
            .boolean = shape.is_boolean,
            .integer = shape.is_integer,
            .number = shape.is_number,
            .text = shape.is_text or shape.choices.items.len > 0,
            .none = shape.is_null,
        };
        try types.writer.writeAll(", .kinds = .{");
        inline for (@typeInfo(Kinds).@"struct".fields) |field| {
            if (@field(kinds, field.name)) try types.writer.writeAll("." ++ field.name ++ " = true,");
        }
        try types.writer.writeAll("}");
    }

    fn write_setting(types: *TypeWriter, setting: Setting) Error!void {
        const writer = types.writer;
        const shape = setting.shape;
        try writer.print(".{{ .key = \"{f}\"", .{std.zig.fmtString(setting.key)});
        if (setting.refusal) |refusal| return writer.print(", .refusal = \"{f}\" }},\n", .{std.zig.fmtString(refusal)});
        if (!shape.is_any) try types.write_kinds(shape);
        if (is_constrained(shape) or shape.choices.items.len > 0) {
            try writer.writeAll(", .constraint = .{");
            try types.write_text_part("texts", shape.choices.items);
            try types.write_constraint(shape);
            try writer.writeAll("}");
        }
        if (setting.is_required) try writer.writeAll(", .is_required = true");
        try writer.writeAll("},\n");
    }
};
