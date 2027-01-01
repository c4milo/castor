//! Writes the values of a resource that differ between the files and AWS. The value at AWS comes first.
const std = @import("std");
const comparison_module = @import("resources/aws/comparison.zig");
const ec2_image = @import("resources/aws/ec2_image.zig");
const prefix_list = @import("resources/aws/prefix_list.zig");
const resource_list = @import("resources/resource_list.zig");
const security_group = @import("resources/aws/security_group.zig");
const security_group_comparison = @import("resources/aws/security_group_comparison.zig");
const show = @import("show.zig");
const uikit = @import("uikit");

const Canvas = uikit.Canvas;
const Comparison = comparison_module.Comparison;
const Difference = comparison_module.Difference;
const Error = uikit.Error;
const PrefixListEntry = prefix_list.PrefixListEntry;
const Printer = show.Printer;
const SecurityGroupRule = comparison_module.SecurityGroupRule;
const Tags = @import("resources/scope.zig").Tags;
const VisibleText = uikit.VisibleText;

/// The columns of the longest name before a value.
pub fn columns_of_names(declared: anytype, differences: []const Difference) usize {
    var columns: usize = 0;
    for (differences) |difference| {
        if (difference.actual != .tags) {
            columns = @max(columns, difference.field.len);
            continue;
        }
        var tags = tag_changes(declared, difference);
        while (tags.next()) |tag| columns = @max(columns, tag.name().columns());
    }
    return columns;
}

fn tag_changes(declared: anytype, difference: Difference) TagChanges {
    if (!@hasField(@TypeOf(declared), "tags")) unreachable;
    return .{ .declared = declared.tags.entries, .actual = difference.actual.tags.entries };
}

/// Gives each tag that differs: first those of the files in their order, and then those that only AWS has.
const TagChanges = struct {
    declared: []const Tag,
    actual: []const Tag,
    index: usize = 0,

    const Tag = @typeInfo(@FieldType(Tags, "entries")).pointer.child;

    const TagChange = struct {
        key: []const u8,
        declared: ?[]const u8,
        actual: ?[]const u8,

        fn name(change: TagChange) Name {
            return .{ .field = "tags", .key = change.key };
        }
    };

    fn next(changes: *TagChanges) ?TagChange {
        while (changes.index < changes.declared.len + changes.actual.len) {
            defer changes.index += 1;
            const is_declared = changes.index < changes.declared.len;
            const tag = if (is_declared) changes.declared[changes.index] else changes.actual[changes.index - changes.declared.len];
            const other = find(if (is_declared) changes.actual else changes.declared, tag.key);
            if (!is_declared) {
                if (other == null) return .{ .key = tag.key, .declared = null, .actual = tag.value };
            } else if (other == null or !std.mem.eql(u8, other.?, tag.value)) return .{ .key = tag.key, .declared = tag.value, .actual = other };
        }
        return null;
    }

    fn find(tags: []const Tag, key: []const u8) ?[]const u8 {
        for (tags) |tag| {
            if (std.mem.eql(u8, tag.key, key)) return tag.value;
        }
        return null;
    }
};

/// The columns before a line below a resource.
pub const indent_columns = 5;

/// Starts a line below a resource. With colors, a vertical line in the style of its sign joins it to the resource.
pub fn start_detail(canvas: Canvas, style: uikit.Style) Error!void {
    try canvas.write(.plain, " ");
    try canvas.write(style, if (canvas.has_colors()) "│" else " ");
    try canvas.write(.plain, "   ");
}

/// The name of a parameter, or of one tag: `tags.team`.
const Name = struct {
    field: []const u8,
    key: ?[]const u8 = null,

    fn columns(name: Name) usize {
        return name.field.len + if (name.key) |key| 1 + uikit.columns_in(key, .line) else 0;
    }

    fn write(name: Name, canvas: Canvas) Error!void {
        try canvas.write(.plain, name.field);
        if (name.key) |key| try canvas.print(.plain, ".{f}", .{VisibleText{ .text = key }});
    }
};

/// Writes a line for each value that differs: `size  10 → 20`. The value at AWS is on the left.
pub const ChangeLines = struct {
    printer: Printer,
    comparison: *const Comparison,
    /// The ID of the resource at AWS.
    id: ?[]const u8,
    /// The style of the vertical line beside the changes.
    style: uikit.Style,
    name_columns: usize,
    /// The width of the output.
    columns: usize,

    const arrow = " →";
    const arrow_columns = 2;

    pub fn write_difference(changes: ChangeLines, declared: anytype, difference: Difference) Error!void {
        const name: Name = .{ .field = difference.field };
        switch (difference.actual) {
            // The value can have 16 KiB, and AWS gives it in base 64.
            .base64 => {
                try changes.start(name);
                try changes.printer.canvas.write(.quiet, "castor does not show it");
                try changes.end(.of(@TypeOf(declared), difference.change));
            },
            .tags => try changes.write_tags(declared, difference),
            .security_group_rules => |rules| {
                if (@TypeOf(declared) != security_group.SecurityGroup) unreachable;
                if (std.mem.eql(u8, name.field, "ingress")) return changes.write_rules(name, declared.ingress, rules);
                try changes.write_rules(name, declared.egress, rules);
            },
            .prefix_list_entries => |entries| {
                if (@TypeOf(declared) != prefix_list.PrefixList) unreachable;
                try changes.write_entries(name, declared, entries);
            },
            else => try changes.write_field(declared, difference),
        }
    }

    /// Writes a line for each tag that differs.
    fn write_tags(changes: ChangeLines, declared: anytype, difference: Difference) Error!void {
        var tags = tag_changes(declared, difference);
        while (tags.next()) |tag| {
            const actual: comparison_module.Value = if (tag.actual) |text| .{ .text = text } else .none;
            try changes.write_change(tag.name(), actual, tag.declared, .of(@TypeOf(declared), difference.change));
        }
    }

    fn write_field(changes: ChangeLines, declared: anytype, difference: Difference) Error!void {
        const name: Name = .{ .field = difference.field };
        const need: Need = .of(@TypeOf(declared), difference.change);
        if (@TypeOf(declared) == ec2_image.Image and std.mem.eql(u8, name.field, "ami_name")) {
            return changes.write_change(name, difference.actual, declared.ami_name(changes.printer.resources).slice(), need);
        }
        inline for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
            if (std.mem.eql(u8, field.name, name.field)) {
                return changes.write_change(name, difference.actual, @field(declared, field.name), need);
            }
        }
        // Each other difference has the name of a parameter.
        unreachable;
    }

    /// Writes a line for each rule that only one side has.
    fn write_rules(changes: ChangeLines, name: Name, declared: anytype, actual: []const SecurityGroupRule) Error!void {
        const matcher: RuleMatcher = .{ .states = changes.comparison.states.items, .group_id = changes.id.? };
        var items: Items = .{ .changes = changes, .name = name };
        for (actual) |rule| {
            if (!matcher.is_declared(declared, rule)) try items.write_actual_rule(rule, matcher.group_id);
        }
        for (declared) |rule| {
            if (!matcher.is_at_aws(rule, actual)) try items.write_declared_rule(rule);
        }
        // One rule can name a prefix list, and another one can have the ID of the same list.
        if (items.is_empty) try items.explain("two rules of the file are the same rule at AWS");
    }

    /// Writes a line for each entry that only one side has.
    fn write_entries(changes: ChangeLines, name: Name, declared: prefix_list.PrefixList, actual: []const PrefixListEntry) Error!void {
        var items: Items = .{ .changes = changes, .name = name };
        for (actual) |entry| {
            if (!has_entry(declared, declared.entries, entry)) try items.write_entry(.removed, entry);
        }
        for (declared.entries) |entry| {
            if (!has_entry(declared, actual, entry)) try items.write_entry(.success, entry);
        }
    }

    /// Puts the second value below the first one when the line would be too long.
    fn write_change(changes: ChangeLines, name: Name, actual: comparison_module.Value, declared: anytype, need: Need) Error!void {
        const canvas = changes.printer.canvas;
        var counter: std.Io.Writer.Discarding = .init(&.{});
        const measure: Printer = .{ .resources = changes.printer.resources, .canvas = .plain(&counter.writer) };
        try write_actual(measure, actual);
        try measure.write_value(declared);
        const is_long = changes.value_column() + counter.fullCount() + arrow_columns + 1 + need.words.len > changes.columns;

        try changes.start(name);
        try write_actual(.{ .resources = changes.printer.resources, .canvas = canvas.in_style(.removed) }, actual);
        try canvas.write(.quiet, arrow);
        if (is_long) {
            try canvas.end_line();
            try changes.start_line();
        }
        try canvas.terminal.writer.splatByteAll(' ', if (is_long) changes.value_column() - indent_columns else 1);
        const file_printer: Printer = .{ .resources = changes.printer.resources, .canvas = canvas.in_style(.success) };
        try file_printer.write_value(declared);
        try changes.end(need);
    }

    fn value_column(changes: ChangeLines) usize {
        return indent_columns + changes.name_columns + 2;
    }

    fn start(changes: ChangeLines, name: Name) Error!void {
        const canvas = changes.printer.canvas;
        try changes.start_line();
        try name.write(canvas);
        try canvas.terminal.writer.splatByteAll(' ', changes.name_columns - name.columns() + 2);
    }

    fn start_line(changes: ChangeLines) Error!void {
        try start_detail(changes.printer.canvas, changes.style);
    }

    fn end(changes: ChangeLines, need: Need) Error!void {
        try changes.printer.canvas.write(need.style, need.words);
        try changes.printer.canvas.end_line();
    }
};

/// What AWS needs for a change, in words that end its line.
const Need = struct {
    words: []const u8 = "",
    style: uikit.Style = .plain,

    fn of(comptime Declared: type, change: comparison_module.Change) Need {
        return switch (change) {
            .in_place => .{},
            .while_stopped => .{ .words = "  needs a stopped instance", .style = .warning },
            .replacement => .{ .words = "  needs a new " ++ comptime noun_of(resource_list.function_of(Declared)), .style = .failure },
        };
    }
};

/// Writes the parts of a list that differ, each on a line with `-` or `+`. The name stands before the first one.
const Items = struct {
    changes: ChangeLines,
    name: Name,
    is_empty: bool = true,

    /// Starts a line. Everything of the item goes to the canvas that this returns.
    fn start(items: *Items, style: uikit.Style) Error!Canvas {
        try items.start_line();
        const canvas = items.changes.printer.canvas.in_style(style);
        try canvas.write(.plain, if (style == .removed) "- " else "+ ");
        return canvas;
    }

    fn end(items: *const Items, description: []const u8) Error!void {
        const canvas = items.changes.printer.canvas;
        if (description.len > 0) {
            try canvas.write(.plain, " ");
            try canvas.write_quoted(.quiet, description);
        }
        try canvas.end_line();
    }

    fn write_entry(items: *Items, style: uikit.Style, entry: PrefixListEntry) Error!void {
        const canvas = try items.start(style);
        try canvas.print(.plain, "{f}", .{VisibleText{ .text = entry.cidr }});
        try items.end(entry.description orelse "");
    }

    fn write_actual_rule(items: *Items, rule: SecurityGroupRule, group_id: []const u8) Error!void {
        const canvas = try items.start(.removed);
        try write_traffic(canvas, rule.ip_protocol, rule.from_port, rule.to_port);
        const peer = rule.peer.text();
        try canvas.print(.plain, "{f}", .{VisibleText{ .text = if (std.mem.eql(u8, peer, group_id)) "self" else peer }});
        try items.end(rule.description);
    }

    fn write_declared_rule(items: *Items, rule: anytype) Error!void {
        const canvas = try items.start(.success);
        try write_traffic(canvas, @tagName(security_group.protocol_of(rule)), rule.from_port, rule.to_port);
        try write_peer(.{ .resources = items.changes.printer.resources, .canvas = canvas }, rule);
        try items.end(rule.description orelse "");
    }

    fn explain(items: *Items, text: []const u8) Error!void {
        try items.start_line();
        try items.changes.printer.canvas.write(.quiet, text);
        try items.changes.printer.canvas.end_line();
    }

    fn start_line(items: *Items) Error!void {
        const changes = items.changes;
        if (items.is_empty) return items.start_first();
        try changes.start_line();
        try changes.printer.canvas.terminal.writer.splatByteAll(' ', changes.name_columns + 2);
    }

    fn start_first(items: *Items) Error!void {
        items.is_empty = false;
        try items.changes.start(items.name);
    }
};

/// Matches the rules of the files with those of AWS, as the comparison does.
const RuleMatcher = struct {
    states: []const comparison_module.State,
    group_id: []const u8,

    /// `peer_of` calls this for the ID of a declared group or prefix list.
    pub fn id_of(matcher: RuleMatcher, handle: anytype) ?[]const u8 {
        const state = matcher.states[handle.index];
        return if (state == .found) state.found.id else null;
    }

    fn is_declared(matcher: RuleMatcher, declared: anytype, actual: SecurityGroupRule) bool {
        for (declared) |rule| {
            if (matcher.is_same(rule, actual)) return true;
        }
        return false;
    }

    fn is_at_aws(matcher: RuleMatcher, declared: anytype, actual: []const SecurityGroupRule) bool {
        for (actual) |rule| {
            if (matcher.is_same(declared, rule)) return true;
        }
        return false;
    }

    fn is_same(matcher: RuleMatcher, declared: anytype, actual: SecurityGroupRule) bool {
        const peer = security_group_comparison.peer_of(matcher, matcher.group_id, declared) orelse return false;
        return security_group_comparison.is_same_rule(declared, peer, actual);
    }
};

fn has_entry(list: prefix_list.PrefixList, entries: []const PrefixListEntry, wanted: PrefixListEntry) bool {
    for (entries) |entry| {
        if (list.is_same_block(entry.cidr, wanted.cidr)) return std.mem.eql(u8, entry.description orelse "", wanted.description orelse "");
    }
    return false;
}

/// Writes the protocol and the ports: `tcp 443 `, `udp 8000-8080 `, `icmp type 8 code 0 ` or `all `. A null port and -1 are all ports.
fn write_traffic(canvas: Canvas, protocol: []const u8, from_port: ?i32, to_port: ?i32) Error!void {
    if (std.mem.eql(u8, protocol, "-1")) return canvas.write(.plain, "all ");
    try canvas.print(.plain, "{f} ", .{VisibleText{ .text = protocol }});
    const from = from_port orelse -1;
    const to = to_port orelse -1;
    if (from == -1) return;
    if (std.mem.startsWith(u8, protocol, "icmp")) {
        try canvas.print(.plain, "type {d} ", .{from});
        return if (to != -1) canvas.print(.plain, "code {d} ", .{to});
    }
    try canvas.print(.plain, "{d}", .{from});
    if (to != from) try canvas.print(.plain, "-{d}", .{to});
    try canvas.write(.plain, " ");
}

/// Writes where the traffic of a declared rule comes from or goes to.
fn write_peer(printer: Printer, rule: anytype) Error!void {
    const Rule = @TypeOf(rule);
    if (rule.self) return printer.canvas.write(.plain, "self");
    if (@field(rule, Rule.group_field)) |group| return printer.write_value(group);
    if (@field(rule, Rule.list_field)) |list| return printer.write_value(list);
    const text = rule.cidr_ip orelse rule.cidr_ipv6 orelse @field(rule, Rule.list_field ++ "_id").?;
    try printer.canvas.print(.plain, "{f}", .{VisibleText{ .text = text }});
}

/// `route table`, for `aws_route_table`.
fn noun_of(comptime function: []const u8) []const u8 {
    const noun = function[std.mem.findScalar(u8, function, '_').? + 1 ..];
    var text: [noun.len]u8 = noun[0..noun.len].*;
    std.mem.replaceScalar(u8, &text, '_', ' ');
    const words = text;
    return &words;
}

fn write_actual(printer: Printer, actual: comparison_module.Value) Error!void {
    const canvas = printer.canvas;
    switch (actual) {
        inline .text, .boolean, .number => |value| try printer.write_value(value),
        .base64 => unreachable,
        .id => |id| try canvas.print(.plain, "{f}", .{VisibleText{ .text = id }}),
        .ids => |ids| {
            try canvas.write(.plain, "[");
            for (ids, 0..) |id, index| try canvas.print(.plain, "{s}{f}", .{ separator(index), VisibleText{ .text = id } });
            try canvas.write(.plain, "]");
        },
        // Each tag, rule and entry has a line of its own.
        .tags, .security_group_rules, .prefix_list_entries => unreachable,
        .none => try canvas.write(.plain, "None"),
    }
}

fn separator(index: usize) []const u8 {
    return if (index == 0) "" else ", ";
}
