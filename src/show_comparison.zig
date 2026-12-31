//! Writes what a comparison found, in the notation of the files. It leaves out each resource that is the same at AWS.
const std = @import("std");
const comparison_module = @import("resources/aws/comparison.zig");
const ec2_image = @import("resources/aws/ec2_image.zig");
const show = @import("show.zig");
const uikit = @import("uikit");

const Comparison = comparison_module.Comparison;
const Configuration = @import("configuration.zig").Configuration;
const Difference = comparison_module.Difference;
const Error = uikit.Error;
const Printer = show.Printer;
const SecurityGroupRule = comparison_module.SecurityGroupRule;
const State = comparison_module.State;
const VisibleText = uikit.VisibleText;
const Writer = std.Io.Writer;

/// `comparison` is the result of a run with the resources of `configuration`.
pub fn show_comparison(configuration: *const Configuration, comparison: *const Comparison, writer: *Writer) Error!void {
    const printer: Printer = .{ .resources = &configuration.resources, .canvas = .plain(writer) };
    for (configuration.resources.entries.items, comparison.states.items) |entry, state| {
        if (state.outcome() == .same) continue;
        switch (entry.resource) {
            inline else => |declared, tag| {
                try show.write_heading(printer.canvas, @tagName(tag), declared, &entry.trace);
                try write_state(printer, declared, state);
            },
        }
        try writer.writeByte('\n');
    }
    for (comparison.undeclared.items) |undeclared| {
        try writer.print("{s} ", .{undeclared.function});
        try printer.write_value(undeclared.name);
        try writer.print(" is {f} in ", .{VisibleText{ .text = undeclared.id }});
        try printer.write_value(undeclared.region);
        try writer.writeAll(", and the files do not declare it\n\n");
    }
    const counts = comparison.count_outcomes();
    try writer.print("{d} the same, {d} different, {d} missing, {d} not compared, {d} not declared\n", .{
        counts.get(.same), counts.get(.different), counts.get(.missing), counts.get(.not_compared), comparison.undeclared.items.len,
    });
}

/// Writes which resource AWS has twice, after `error.SameNameTwice`.
pub fn show_same_name(configuration: *const Configuration, same_name: Comparison.SameName, writer: *Writer) Error!void {
    switch (configuration.resources.entries.items[same_name.index].resource) {
        inline else => |declared, tag| try show.title_of(@tagName(tag), declared).write(.plain(writer)),
    }
    try writer.print(" is two resources at AWS, {f} and {f}. Remove the tag castor:name from one of them", .{
        VisibleText{ .text = same_name.ids[0] }, VisibleText{ .text = same_name.ids[1] },
    });
}

fn write_state(printer: Printer, declared: anytype, state: State) Error!void {
    const writer = printer.canvas.terminal.writer;
    const found = switch (state) {
        .not_compared => return writer.writeAll("    castor cannot compare this type yet\n"),
        .missing => return writer.writeAll("    missing\n"),
        .found => |found| found,
    };
    if (found.id) |id| try writer.print("    ID {f}\n", .{VisibleText{ .text = id }});
    for (found.differences) |difference| try write_difference(printer, declared, difference);
}

fn write_difference(printer: Printer, declared: anytype, difference: Difference) Error!void {
    const writer = printer.canvas.terminal.writer;
    try writer.print("    {s}: {s}\n", .{ difference.field, change_text(difference.change) });
    // The value can have 16 KiB, and AWS gives it in base 64.
    if (difference.actual == .base64) return;
    try writer.writeAll("        file: ");
    try write_declared(printer, declared, difference.field);
    try writer.writeAll("\n        AWS:  ");
    try write_actual(printer, difference.actual);
    try writer.writeByte('\n');
}

fn change_text(change: comparison_module.Change) []const u8 {
    return switch (change) {
        .in_place => "AWS can change it",
        .while_stopped => "AWS can change it while the instance is stopped",
        .replacement => "only a new resource can have the value of the file",
    };
}

fn write_declared(printer: Printer, declared: anytype, name: []const u8) Error!void {
    if (@TypeOf(declared) == ec2_image.Image and std.mem.eql(u8, name, "ami_name")) return printer.write_value(declared.ami_name(printer.resources).slice());
    inline for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
        if (std.mem.eql(u8, field.name, name)) {
            return printer.write_value(@field(declared, field.name));
        }
    }
    // Each other difference has the name of a parameter.
    unreachable;
}

fn write_actual(printer: Printer, actual: comparison_module.Value) Error!void {
    const writer = printer.canvas.terminal.writer;
    switch (actual) {
        inline .text, .boolean, .number, .tags, .prefix_list_entries => |value| try printer.write_value(value),
        .base64 => unreachable,
        .id => |id| try writer.print("{f}", .{VisibleText{ .text = id }}),
        .ids => |ids| {
            try writer.writeByte('[');
            for (ids, 0..) |id, index| try writer.print("{s}{f}", .{ separator(index), VisibleText{ .text = id } });
            try writer.writeByte(']');
        },
        .security_group_rules => |rules| {
            try writer.writeByte('[');
            for (rules, 0..) |rule, index| {
                try writer.writeAll(separator(index));
                try write_rule(printer, rule);
            }
            try writer.writeByte(']');
        },
        .none => try writer.writeAll("None"),
    }
}

fn separator(index: usize) []const u8 {
    return if (index == 0) "" else ", ";
}

/// Writes a rule such as `tcp 443-443 10.0.0.0/16 "web"` or `icmp type 8 code 0 10.0.0.0/16`, or `-1 10.0.0.0/16` for all
/// protocols and ports.
fn write_rule(printer: Printer, rule: SecurityGroupRule) Error!void {
    const writer = printer.canvas.terminal.writer;
    try writer.print("{f}", .{VisibleText{ .text = rule.ip_protocol }});
    const has_ports = rule.from_port != null and rule.to_port != null and rule.from_port.? != -1;
    const format = if (std.mem.startsWith(u8, rule.ip_protocol, "icmp")) .{ " type ", " code " } else .{ " ", "-" };
    if (has_ports) try writer.print("{s}{d}{s}{d}", .{ format[0], rule.from_port.?, format[1], rule.to_port.? });
    try writer.print(" {f}", .{VisibleText{ .text = rule.peer.text() }});
    if (rule.description.len == 0) return;
    try writer.writeByte(' ');
    try printer.write_value(rule.description);
}
