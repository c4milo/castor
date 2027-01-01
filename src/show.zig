//! Writes the declared images, the ISO images, the disk images and then the resources, each in the order of the calls, in the
//! notation of the files.
const std = @import("std");
const adoption = @import("resources/adoption.zig");
const alondra = @import("alondra");
const aws = @import("resources/aws/aws.zig");
const data_source = @import("resources/aws/data_source.zig");
const disk_image = @import("disk_image.zig");
const ec2_image = @import("resources/aws/ec2_image.zig");
const iso_image = @import("iso_image.zig");
const linux_kernel = @import("linux_kernel/linux_kernel.zig");
const mask = @import("builtin/mask.zig");
const oci_image = @import("oci_image.zig");
const resource = @import("resources/resource.zig");
const resource_list = @import("resources/resource_list.zig");
const show_data_source = @import("show_data_source.zig");
const uikit = @import("uikit");

const Canvas = uikit.Canvas;
const Configuration = @import("configuration.zig").Configuration;
const Error = uikit.Error;
const ResourceList = resource_list.ResourceList;

/// The columns of a line. In a longer one, a list, a dict or a record takes more lines, as `castor fmt` writes it. A string
/// and a reference stay on one line.
const line_columns = 100;

pub fn show(configuration: *const Configuration, terminal: std.Io.Terminal) Error!void {
    const printer: Printer = .{ .resources = &configuration.resources, .canvas = .{ .terminal = terminal } };
    for (configuration.images.entries.items) |*image| try printer.write_image(image);
    for (configuration.isos.entries.items) |*iso| {
        try printer.write_declaration(iso_image.function, iso.declaration, &iso.trace, null);
        try printer.canvas.end_line();
    }
    for (configuration.disks.entries.items) |*disk| {
        try printer.write_declaration(disk_image.function, disk.declaration, &disk.trace, null);
        try printer.canvas.end_line();
    }
    try show_data_source.write_all(printer);
    for (configuration.resources.entries.items, 0..) |entry, index| {
        switch (entry.resource) {
            inline else => |declared, tag| try printer.write_declaration(@tagName(tag), declared, &entry.trace, configuration.resources.adopted_id(index)),
        }
        try show_data_source.write_unchecked(printer, index);
        try printer.canvas.end_line();
    }
    const images = configuration.images_count();
    const resources = configuration.resources.entries.items.len;
    const data_sources = show_data_source.count_named(printer.resources);
    var buffer: [3]uikit.Count = undefined;
    var counts: std.ArrayList(uikit.Count) = .initBuffer(&buffer);
    for ([_]uikit.Count{ .{ .count = resources, .noun = "resource" }, .{ .count = data_sources, .noun = "data source" }, .{ .count = images, .noun = "image" } }) |count| {
        if (count.count > 0) counts.appendAssumeCapacity(count);
    }
    const nothing = [_]uikit.Count{.{ .count = 0, .noun = "resource" }};
    try (uikit.Summary{ .counts = if (counts.items.len == 0) &nothing else counts.items }).write(printer.canvas);
    try show_data_source.write_not_read(printer);
}

/// Writes the title, and where the files declare it.
pub fn write_heading(canvas: Canvas, function: []const u8, declared: anytype, trace: *const alondra.StackTrace) Error!void {
    try title_of(function, declared).write(canvas);
    try canvas.write(.plain, "  ");
    const position = trace.call(0).position;
    try (uikit.Position{ .file = position.file, .line = position.line }).write(canvas);
    try canvas.end_line();
}

/// The function, and the name of a resource that has one: `aws_vpc "web"`.
pub fn title_of(function: []const u8, declared: anytype) uikit.Title {
    return .{ .kind = function, .name = name_of(declared) };
}

/// Null for a resource that has no name, such as a route.
pub fn name_of(declared: anytype) ?[]const u8 {
    const field = comptime resource_list.name_field(@TypeOf(declared));
    return if (field) |name| @field(declared, name) else null;
}

fn write_maskable(canvas: Canvas, value: mask.MaskableText) Error!void {
    switch (value) {
        .plain => |text| try canvas.write_quoted(.string, text),
        // The parentheses have no quotes, so the words cannot be a string of the file.
        .masked => try canvas.write(.literal, "(masked)"),
    }
}

/// Writes the values of the resources. A reference needs the list, to name what it stands for.
pub const Printer = struct {
    resources: *const ResourceList,
    canvas: Canvas,

    /// Writes an image with its digest. Each of its files has a line.
    fn write_image(printer: Printer, image: *const oci_image.Image) Error!void {
        const canvas = printer.canvas;
        const declaration = image.declaration;
        const columns = "architecture".len;
        try write_heading(canvas, oci_image.function, declaration, &image.trace);
        if (declaration.rootfs) |rootfs| try printer.write_field("rootfs", columns, rootfs);
        if (declaration.files.entries.len > 0) {
            try canvas.start_line(1);
            try (uikit.Key{ .name = "files", .columns = columns }).write(canvas);
            try printer.write_dict_lines(declaration.files, 1);
            try canvas.end_line();
        }
        try printer.write_field("architecture", columns, declaration.architecture);
        try printer.write_field("entrypoint", columns, declaration.entrypoint);
        const digest: []const u8 = &image.digest.text();
        try printer.write_field("digest", columns, digest);
        try canvas.end_line();
    }

    fn write_declaration(printer: Printer, function: []const u8, declared: anytype, trace: *const alondra.StackTrace, adopted_id: ?[]const u8) Error!void {
        try write_heading(printer.canvas, function, declared, trace);
        try printer.write_fields(declared, adopted_id);
        // A person needs this name to register the AMI.
        if (@TypeOf(declared) == ec2_image.Image) try printer.write_field("ami_name", "disk_image".len, declared.ami_name(printer.resources).slice());
    }

    /// Writes a line for each field that has a value, and one for the ID of a resource that a file adopts. The values start in
    /// one column.
    fn write_fields(printer: Printer, declared: anytype, adopted_id: ?[]const u8) Error!void {
        const fields = @typeInfo(@TypeOf(declared)).@"struct".fields;
        var columns: usize = if (adopted_id != null) adoption.function.len else 0;
        inline for (fields) |field| {
            if (is_shown(field, declared)) columns = @max(columns, field.name.len);
        }
        if (adopted_id) |id| try printer.write_field(adoption.function, columns, id);
        inline for (fields) |field| {
            if (is_shown(field, declared)) try printer.write_field(field.name, columns, @field(declared, field.name));
        }
    }

    pub fn write_field(printer: Printer, name: []const u8, columns: usize, value: anytype) Error!void {
        try printer.canvas.start_line(1);
        try printer.write_key_value(name, columns, value, 1);
        try printer.canvas.end_line();
    }

    fn write_key_value(printer: Printer, name: []const u8, columns: usize, value: anytype, depth: usize) Error!void {
        try (uikit.Key{ .name = name, .columns = columns }).write(printer.canvas);
        const start = depth * Canvas.indent_columns + columns + uikit.Key.separator_columns;
        try printer.write_fitted(value, depth, start);
    }

    /// Writes a value that starts in the column `start` of a line, and splits it when the line would be too long.
    fn write_fitted(printer: Printer, value: anytype, depth: usize, start: usize) Error!void {
        // Each line inside a list, a dict or a record ends with a comma. The line of a resource's field does not.
        const comma_columns = @intFromBool(depth > 1);
        if (start + try printer.columns_of_value(value) + comma_columns <= line_columns) return printer.write_value(value);
        try printer.write_split(value, depth);
    }

    /// Writes each part of a value on a line one level deeper than `depth`. A value without parts stays on one line.
    fn write_split(printer: Printer, value: anytype, depth: usize) Error!void {
        const Type = @TypeOf(value);
        if (Type == []const u8 or function_of_image(Type) != null) return printer.write_value(value);
        if (Type == iso_image.Kernel) return printer.write_kernel_split(value, depth);
        switch (@typeInfo(Type)) {
            .optional => if (value) |inner| return printer.write_split(inner, depth),
            .pointer => if (value.len == 1) return printer.write_only_item(value[0], depth) else if (value.len > 1) return printer.write_list_lines(value, depth),
            .@"struct" => {
                if (@hasDecl(Type, "is_dict")) return printer.write_dict_lines(value, depth);
                if (!@hasDecl(Type, "is_handle")) return printer.write_record_lines(value, depth);
            },
            else => {},
        }
        try printer.write_value(value);
    }

    /// The columns of the value on one line. A character that is not ASCII counts as its bytes, so its value can split early.
    fn columns_of_value(printer: Printer, value: anytype) Error!usize {
        var counter: std.Io.Writer.Discarding = .init(&.{});
        const measure: Printer = .{ .resources = printer.resources, .canvas = .plain(&counter.writer) };
        try measure.write_value(value);
        return @intCast(counter.fullCount());
    }

    /// Writes a list of one item. The brackets take no lines of their own.
    fn write_only_item(printer: Printer, item: anytype, depth: usize) Error!void {
        try printer.canvas.write(.quiet, "[");
        try printer.write_split(item, depth);
        try printer.canvas.write(.quiet, "]");
    }

    fn write_list_lines(printer: Printer, items: anytype, depth: usize) Error!void {
        try printer.start_lines("[");
        for (items) |item| {
            try printer.canvas.start_line(depth + 1);
            try printer.write_fitted(item, depth + 1, (depth + 1) * Canvas.indent_columns);
            try printer.end_item();
        }
        try printer.end_lines("]", depth);
    }

    fn write_dict_lines(printer: Printer, dict: anytype, depth: usize) Error!void {
        var columns: usize = 0;
        for (dict.entries) |entry| columns = @max(columns, uikit.columns_of(entry.key));
        try printer.start_lines("{");
        for (dict.entries) |entry| {
            try printer.canvas.start_line(depth + 1);
            try printer.canvas.write_quoted(.plain, entry.key);
            try printer.canvas.write(.quiet, ": ");
            try printer.canvas.terminal.writer.splatByteAll(' ', columns - uikit.columns_of(entry.key));
            // The two quotes, the colon and its space.
            try printer.write_fitted(entry.value, depth + 1, (depth + 1) * Canvas.indent_columns + columns + 4);
            try printer.end_item();
        }
        try printer.end_lines("}", depth);
    }

    fn write_record_lines(printer: Printer, record: anytype, depth: usize) Error!void {
        const fields = @typeInfo(@TypeOf(record)).@"struct".fields;
        var columns: usize = 0;
        inline for (fields) |field| {
            if (is_in_record(field, record)) columns = @max(columns, field.name.len);
        }
        try printer.canvas.write(.record, comptime name_of_record(@TypeOf(record)));
        try printer.start_lines("(");
        inline for (fields) |field| {
            if (is_in_record(field, record)) {
                try printer.canvas.start_line(depth + 1);
                try printer.write_key_value(field.name, columns, @field(record, field.name), depth + 1);
                try printer.end_item();
            }
        }
        try printer.end_lines(")", depth);
    }

    fn start_lines(printer: Printer, bracket: []const u8) Error!void {
        try printer.canvas.write(.quiet, bracket);
        try printer.canvas.end_line();
    }

    fn end_item(printer: Printer) Error!void {
        try printer.canvas.write(.quiet, ",");
        try printer.canvas.end_line();
    }

    fn end_lines(printer: Printer, bracket: []const u8, depth: usize) Error!void {
        try printer.canvas.start_line(depth);
        try printer.canvas.write(.quiet, bracket);
    }

    /// Writes a value on one line.
    pub fn write_value(printer: Printer, value: anytype) Error!void {
        const canvas = printer.canvas;
        const Type = @TypeOf(value);
        if (Type == []const u8) return canvas.write_quoted(.string, value);
        if (comptime function_of_image(Type)) |function| return (uikit.Title{ .kind = function, .name = value.name, .is_reference = true }).write(canvas);
        if (Type == mask.MaskableText) return write_maskable(canvas, value);
        if (Type == iso_image.Kernel) return printer.write_kernel(value);
        switch (@typeInfo(Type)) {
            .bool => try canvas.write(.literal, if (value) "True" else "False"),
            .int => try canvas.print(.literal, "{d}", .{value}),
            .@"enum" => try canvas.write_quoted(.string, @tagName(value)),
            .optional => if (value) |inner| try printer.write_value(inner) else try canvas.write(.literal, "None"),
            .pointer => try printer.write_list(value),
            .@"struct" => {
                if (@hasDecl(Type, "is_dict")) return printer.write_dict(value);
                if (@hasDecl(Type, "is_handle")) return printer.write_reference(value);
                try printer.write_record(value);
            },
            else => comptime unreachable,
        }
    }

    fn write_kernel(printer: Printer, kernel: iso_image.Kernel) Error!void {
        switch (kernel) {
            inline else => |value| try printer.write_value(value),
        }
    }

    fn write_kernel_split(printer: Printer, kernel: iso_image.Kernel, depth: usize) Error!void {
        switch (kernel) {
            inline else => |value| try printer.write_split(value, depth),
        }
    }

    fn write_list(printer: Printer, items: anytype) Error!void {
        if (items.len == 0) return printer.canvas.write(.literal, "[]");
        try printer.canvas.write(.quiet, "[");
        for (items, 0..) |item, index| {
            if (index > 0) try printer.canvas.write(.quiet, ", ");
            try printer.write_value(item);
        }
        try printer.canvas.write(.quiet, "]");
    }

    fn write_dict(printer: Printer, dict: anytype) Error!void {
        try printer.canvas.write(.quiet, "{");
        for (dict.entries, 0..) |entry, index| {
            if (index > 0) try printer.canvas.write(.quiet, ", ");
            try printer.canvas.write_quoted(.plain, entry.key);
            try printer.canvas.write(.quiet, ": ");
            try printer.write_value(entry.value);
        }
        try printer.canvas.write(.quiet, "}");
    }

    /// Writes a value such as `Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")`.
    fn write_record(printer: Printer, record: anytype) Error!void {
        try printer.canvas.write(.record, comptime name_of_record(@TypeOf(record)));
        try printer.canvas.write(.quiet, "(");
        var is_first = true;
        inline for (@typeInfo(@TypeOf(record)).@"struct".fields) |field| {
            if (is_in_record(field, record)) {
                if (!is_first) try printer.canvas.write(.quiet, ", ");
                is_first = false;
                try (uikit.Key{ .name = field.name, .columns = field.name.len }).write(printer.canvas);
                try printer.write_value(@field(record, field.name));
            }
        }
        try printer.canvas.write(.quiet, ")");
    }

    /// Writes what a handle stands for: `aws_vpc "web"`, or `aws_region "us-east-1" in aws_account "production" (111122223333)`.
    /// When another account, region or zone has a resource with the same type and name, that place follows the name. So do the
    /// VPCs of a private hosted zone.
    fn write_reference(printer: Printer, handle: anytype) Error!void {
        if (data_source.find(printer.resources, handle)) |source| return show_data_source.write_reference(printer, source);
        const target = printer.resources.target_of(handle);
        if (@TypeOf(target) == aws.Account) {
            try printer.write_reference_title("aws_account", target);
            return printer.canvas.print(.quiet, " ({s})", .{target.id});
        }
        if (@TypeOf(target) == aws.Region) {
            try printer.write_reference_title("aws_region", target);
            try printer.canvas.write(.quiet, " in ");
            return printer.write_reference(target.account);
        }
        const function = comptime resource_list.function_of(@TypeOf(target));
        if (comptime resource_list.name_field(@TypeOf(target)) == null) return printer.write_key_reference(function, target);
        try printer.write_reference_title(function, target);
        const place = resource.place_of(printer.resources, target) orelse return;
        if (printer.has_unique_name(target)) return;
        try printer.write_place(place);
        if (@hasDecl(@TypeOf(target), "reference_list")) try printer.write_reference_list(@TypeOf(target).reference_list, @field(target, @TypeOf(target).reference_list));
    }

    /// Writes the resource at a position of the list. One without a name has the place of its call instead.
    pub fn write_entry_reference(printer: Printer, index: u32) Error!void {
        const entry = &printer.resources.entries.items[index];
        switch (entry.resource) {
            inline else => |declared, tag| {
                if (name_of(declared) != null) return printer.write_reference(alondra.Handle(@TypeOf(declared)){ .index = index });
                const position = entry.trace.call(0).position;
                try printer.canvas.write(.record, @tagName(tag));
                try printer.canvas.print(.quiet, " ({f}:{d})", .{ uikit.VisibleText{ .text = position.file }, position.line });
            },
        }
    }

    /// Whether `write_entry_reference` writes the same for two positions: those of one resource, or of two without a name that
    /// one line declares.
    pub fn has_same_reference(printer: Printer, a: u32, b: u32) bool {
        if (a == b) return true;
        const entries = printer.resources.entries.items;
        if (std.meta.activeTag(entries[a].resource) != std.meta.activeTag(entries[b].resource)) return false;
        switch (entries[a].resource) {
            inline else => |declared| if (name_of(declared) != null) return false,
        }
        const positions = .{ entries[a].trace.call(0).position, entries[b].trace.call(0).position };
        return positions[0].line == positions[1].line and std.mem.eql(u8, positions[0].file, positions[1].file);
    }

    fn write_reference_list(printer: Printer, name: []const u8, items: anytype) Error!void {
        if (items.len == 0) return;
        try printer.canvas.print(.quiet, " with {s} = ", .{name});
        try printer.write_value(items);
    }

    fn write_place(printer: Printer, place: resource.Place) Error!void {
        try printer.canvas.write(.quiet, " in ");
        switch (place) {
            .aws => |location| if (location.region) |region| try printer.write_reference(region) else try printer.write_reference(location.account),
            .coreweave => |zone| try printer.write_value(zone),
        }
    }

    /// Writes what identifies a resource without a name: `aws_listener(load_balancer = aws_load_balancer "web", port = 443)`.
    fn write_key_reference(printer: Printer, function: []const u8, target: anytype) Error!void {
        try printer.canvas.write(.record, function);
        try printer.canvas.write(.quiet, "(");
        inline for (@TypeOf(target).key.fields, 0..) |name, index| {
            if (index > 0) try printer.canvas.write(.quiet, ", ");
            try (uikit.Key{ .name = name, .columns = name.len }).write(printer.canvas);
            try printer.write_value(@field(target, name));
        }
        try printer.canvas.write(.quiet, ")");
    }

    fn write_reference_title(printer: Printer, function: []const u8, target: anytype) Error!void {
        var title = title_of(function, target);
        title.is_reference = true;
        try title.write(printer.canvas);
    }

    /// Whether no other account, region or zone has a resource with the same type and name.
    fn has_unique_name(printer: Printer, target: anytype) bool {
        var count: usize = 0;
        var others = printer.resources.all(@TypeOf(target));
        while (others.next()) |other| {
            if (std.mem.eql(u8, name_of(other).?, name_of(target).?)) count += 1;
        }
        return count == 1;
    }
};

/// The function that returns a value of the type, or null when the type is not that of an image.
pub fn function_of_image(comptime Type: type) ?[]const u8 {
    return switch (Type) {
        oci_image.OciImage => oci_image.function,
        disk_image.DiskImage => disk_image.function,
        else => null,
    };
}

/// Whether a resource has a line for the field. Its title has the name.
pub fn is_shown(comptime field: std.builtin.Type.StructField, declared: anytype) bool {
    if (comptime std.mem.eql(u8, field.name, resource_list.name_field(@TypeOf(declared)) orelse "")) return false;
    return has_value(field, @field(declared, field.name));
}

/// Whether a record on a line has the field. A boolean with its default says nothing.
fn is_in_record(comptime field: std.builtin.Type.StructField, record: anytype) bool {
    const value = @field(record, field.name);
    if (field.type == bool and value == field.defaultValue()) return false;
    return has_value(field, value);
}

/// `Ingress`, for the type `aws.security_group.Ingress`. Files make some records with a function of another name.
fn name_of_record(comptime Record: type) []const u8 {
    if (Record == linux_kernel.LinuxKernel) return linux_kernel.function;
    const full_name = @typeName(Record);
    return full_name[std.mem.findScalarLast(u8, full_name, '.').? + 1 ..];
}

/// Whether a value says something. An empty list or dict does when the file must give it: `egress = []` lets no traffic
/// out.
pub fn has_value(comptime field: std.builtin.Type.StructField, value: field.type) bool {
    return switch (@typeInfo(field.type)) {
        .optional => value != null,
        .pointer => value.len > 0 or field.default_value_ptr == null or field.type == []const u8,
        .@"struct" => !@hasDecl(field.type, "is_dict") or value.entries.len > 0 or field.default_value_ptr == null,
        else => true,
    };
}
