//! Writes what a comparison found, and what castor has to do for each resource, in the notation of the files. It leaves out
//! each resource that is the same at AWS.
const std = @import("std");
const comparison_module = @import("resources/aws/comparison.zig");
const ec2_image = @import("resources/aws/ec2_image.zig");
const plan = @import("plan.zig");
const RedfishResource = @import("resources/redfish/redfish.zig").Resource;
const show = @import("show.zig");
const show_data_source = @import("show_data_source.zig");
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
    const resources = &configuration.resources;
    const states = comparison.states.items;
    try show_data_source.write_all(printer);
    for (resources.entries.items, states, 0..) |*entry, state, index| {
        if (state.outcome() == .same and !show_data_source.has_unchecked(resources, index)) continue;
        switch (entry.resource) {
            inline else => |declared, tag| {
                try show.write_heading(printer.canvas, @tagName(tag), declared, &entry.trace);
                try write_action(printer, state, entry.dependencies, states);
                try write_state(printer, declared, state, if (@hasField(RedfishResource, @tagName(tag))) .bmc else .aws);
            },
        }
        if (state.outcome() == .same) try writer.writeAll("    the same\n");
        try show_data_source.write_unchecked(printer, index);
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
    const actions = plan.count_actions(states);
    try writer.print("{d} to create, {d} to change, {d} to replace, {d} the same, {d} not compared, {d} not declared\n", .{
        actions.get(.create), actions.get(.change), actions.get(.replace), counts.get(.same), counts.get(.not_compared), comparison.undeclared.items.len,
    });
    try show_data_source.write_read(printer);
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

/// Writes a line such as `create, after aws_subnet "web-a", 2 aws_route (web.star:12)`.
fn write_action(printer: Printer, state: State, dependencies: []const u32, states: []const State) Error!void {
    const action = plan.action_of(state) orelse return;
    const writer = printer.canvas.terminal.writer;
    try writer.print("    {t}", .{action});
    var start: []const u8 = ", after ";
    for (dependencies, 0..) |index, position| {
        if (!plan.must_wait_for(states[index])) continue;
        // The first one with this reference has the number of all of them.
        if (count_waiting(printer, dependencies[0..position], states, index, 1) > 0) continue;
        const count = count_waiting(printer, dependencies[position..], states, index, dependencies.len);
        try writer.writeAll(start);
        if (count > 1) try writer.print("{d} ", .{count});
        try printer.write_entry_reference(index);
        start = ", ";
    }
    try writer.writeByte('\n');
    if (action == .replace) try writer.writeAll("    castor does not show yet which resources inside it need a replacement too\n");
}

/// How many of the dependencies have the same reference as the resource at `index`, such as the routes of one loop. It leaves
/// out those that are ready, and stops at `count_max`.
fn count_waiting(printer: Printer, dependencies: []const u32, states: []const State, index: u32, count_max: usize) usize {
    var count: usize = 0;
    for (dependencies) |other| {
        if (count == count_max) break;
        count += @intFromBool(plan.must_wait_for(states[other]) and printer.has_same_reference(index, other));
    }
    return count;
}

/// Writes why castor cannot adopt a resource, after `error.AdoptionRefused`.
pub fn show_refused_adoption(configuration: *const Configuration, refused: Comparison.RefusedAdoption, writer: *Writer) Error!void {
    const resources = &configuration.resources;
    const adoption = resources.adoptions.items[refused.index];
    const position = adoption.trace.call(0).position;
    const id: VisibleText = .{ .text = adoption.id };
    try writer.print("{f}:{d}:{d} adopts {f} as ", .{ VisibleText{ .text = position.file }, position.line, position.column, id });
    switch (resources.entries.items[adoption.index].resource) {
        inline else => |declared, tag| try show.title_of(@tagName(tag), declared).write(.plain(writer)),
    }
    switch (refused.reason) {
        .no_resource => try writer.writeAll(", but the region has no such resource with this ID"),
        .other_name => |name| try writer.print(", but its tag castor:name is \"{f}\". Another configuration can manage it", .{VisibleText{ .text = name }}),
        .other_id => |other| try writer.print(", but {f} has the tag castor:name with this name already", .{VisibleText{ .text = other }}),
    }
}

/// Where castor reads the actual values.
const Source = enum { aws, bmc };

fn write_state(printer: Printer, declared: anytype, state: State, source: Source) Error!void {
    const writer = printer.canvas.terminal.writer;
    // It has no name, and one line of a file can declare it for many hosts.
    if (source == .bmc and @hasField(@TypeOf(declared), "system")) {
        try writer.writeAll("    system = ");
        try write_declared(printer, declared, "system");
        try writer.writeByte('\n');
    }
    const found = switch (state) {
        .not_compared => return writer.writeAll("    castor cannot compare this type yet\n"),
        // The action says the rest.
        .missing => return if (source == .bmc) writer.writeAll("    the drive is empty\n"),
        .found => |found| found,
    };
    if (found.id) |id| try writer.print("    ID {f}\n", .{VisibleText{ .text = id }});
    for (found.differences) |difference| try write_difference(printer, declared, difference, source);
}

fn write_difference(printer: Printer, declared: anytype, difference: Difference, source: Source) Error!void {
    const writer = printer.canvas.terminal.writer;
    try writer.print("    {s}: {s}\n", .{ difference.field, if (source == .bmc) "castor apply can change it" else change_text(difference.change) });
    // The value can have 16 KiB, and AWS gives it in base 64.
    if (difference.actual == .base64) return;
    try writer.writeAll("        file: ");
    try write_declared(printer, declared, difference.field);
    try writer.writeAll(if (source == .bmc) "\n        BMC:  " else "\n        AWS:  ");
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
    const parameter = comparison_module.parameter_of(name);
    inline for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
        if (std.mem.eql(u8, field.name, parameter)) {
            return printer.write_value(@field(declared, field.name));
        }
    }
    // Each other difference has the name of a parameter, or of the tag that holds one.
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
