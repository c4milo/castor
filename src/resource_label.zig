//! Names a resource on one line: `aws.vpc web`, or `aws.route public, 0.0.0.0/0` for one without a name.
const std = @import("std");
const resource_list = @import("resources/resource_list.zig");
const show = @import("show.zig");
const uikit = @import("uikit");

const Canvas = uikit.Canvas;
const Error = uikit.Error;
const Printer = show.Printer;
const ResourceList = resource_list.ResourceList;
const VisibleText = uikit.VisibleText;

/// Writes the label of the resource at `index`.
pub fn write(resources: *const ResourceList, index: usize, canvas: Canvas) Error!void {
    switch (resources.entries.items[index].resource) {
        inline else => |declared, tag| {
            try canvas.write(.kind_reference, @tagName(tag));
            if (show.name_of(declared)) |name| try canvas.print(.name, " {f}", .{VisibleText{ .text = name }});
            if (comptime has_only_key(@TypeOf(declared))) try write_key(.{ .resources = resources, .canvas = canvas.in_style(.name) }, declared);
        },
    }
}

/// The columns that `write` takes.
pub fn columns_of(resources: *const ResourceList, index: usize) usize {
    var counter: uikit.ColumnCounter = .{};
    // A `ColumnCounter` cannot fail.
    write(resources, index, .plain(&counter.writer)) catch unreachable;
    return counter.columns;
}

/// Whether the resource has no name, such as a route. What it connects then identifies it.
pub fn has_only_key(comptime Declared: type) bool {
    return Declared != void and resource_list.name_field(Declared) == null and @hasDecl(Declared, "key");
}

/// Writes what identifies a resource without a name: ` public, 0.0.0.0/0`.
pub fn write_key(printer: Printer, declared: anytype) Error!void {
    const canvas = printer.canvas;
    var is_first = true;
    inline for (@TypeOf(declared).key.fields) |name| {
        const value = @field(declared, name);
        const has_value = if (@typeInfo(@TypeOf(value)) == .optional) value != null else true;
        if (has_value) {
            try canvas.write(.plain, if (is_first) " " else ", ");
            is_first = false;
            try write_key_value(printer, name, if (@typeInfo(@TypeOf(value)) == .optional) value.? else value);
        }
    }
}

fn write_key_value(printer: Printer, name: []const u8, value: anytype) Error!void {
    const Value = @TypeOf(value);
    if (@typeInfo(Value) == .@"struct" and @hasDecl(Value, "is_handle")) {
        if (show.name_of(printer.resources.get(value))) |target| return printer.canvas.print(.plain, "{f}", .{VisibleText{ .text = target }});
        return printer.write_value(value);
    }
    if (Value == []const u8) return printer.canvas.print(.plain, "{f}", .{VisibleText{ .text = value }});
    // A number or a boolean alone says nothing.
    try printer.canvas.print(.plain, "{s} ", .{name});
    try printer.write_value(value);
}
