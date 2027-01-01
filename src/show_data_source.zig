//! Writes the data sources, and the checks that wait for them. show.zig and json_show.zig write the rest.
const std = @import("std");
const data_source = @import("resources/aws/data_source.zig");
const json_lines = @import("json_lines.zig");
const resource_list = @import("resources/resource_list.zig");
const show = @import("show.zig");
const uikit = @import("uikit");

const DataSource = data_source.DataSource;
const Error = uikit.Error;
const Line = json_lines.Line;
const Printer = show.Printer;
const ResourceList = resource_list.ResourceList;

/// The character before a data source in the output of a comparison.
pub const mark = "←";

/// The number of data sources that the files name. The list also has the VPCs that castor reads because of them.
pub fn count_named(resources: *const ResourceList) usize {
    var count: usize = 0;
    for (resources.providers.aws.data_sources.items) |*source| count += @intFromBool(is_named(source));
    return count;
}

pub fn is_named(source: *const DataSource) bool {
    return source.selector != .vpc_of;
}

/// The number of checks that wait for the read.
fn count_waiting(resources: *const ResourceList) usize {
    var count: usize = 0;
    for (resources.unchecked.items) |unchecked| count += @intFromBool(unchecked.reason == .after_read);
    return count;
}

/// Writes each data source that the files name, with the values that castor knows.
pub fn write_all(printer: Printer) Error!void {
    const canvas = printer.canvas;
    for (printer.resources.providers.aws.data_sources.items) |*source| {
        if (!is_named(source)) continue;
        try write_title(printer, source, false);
        try canvas.write(.plain, "  ");
        const position = source.trace.call(0).position;
        try (uikit.Position{ .file = position.file, .line = position.line }).write(canvas);
        try canvas.write(.quiet, if (source.answer == null) ", not read yet" else ", castor only reads it");
        try canvas.end_line();
        try write_values(printer, source);
        try canvas.end_line();
    }
}

/// Writes what castor found for a data source, after the read: `aws.data.vpc  vpc-0a1b2c3d  {"team": "network"}`.
pub fn write_match(printer: Printer, source: *const DataSource) Error!void {
    const canvas = printer.canvas;
    try canvas.write(.kind_reference, source.known.function());
    try canvas.print(.quiet, "  {f}", .{uikit.VisibleText{ .text = source.answer.?.id }});
    if (source.selector == .tags) {
        try canvas.write(.plain, "  ");
        try (Printer{ .resources = printer.resources, .canvas = canvas.in_style(.quiet) }).write_value(source.selector.tags);
    }
    if (shared_owner_of(printer.resources, source)) |owner| try canvas.print(.quiet, "  owner {f}", .{uikit.VisibleText{ .text = owner }});
}

/// Writes what a value names: `aws.data.vpc "vpc-0a1b2c3d"`, or `aws.data.vpc(tags = {"team": "network"})`.
pub fn write_reference(printer: Printer, source: *const DataSource) Error!void {
    if (source.answer == null and source.selector == .vpc_of) {
        try printer.canvas.write(.quiet, "the VPC of ");
        return write_title(printer, user_of(printer.resources, source), true);
    }
    return write_title(printer, source, true);
}

/// The subnet or the security group whose VPC this is.
fn user_of(resources: *const ResourceList, source: *const DataSource) *const DataSource {
    return &resources.providers.aws.data_sources.items[source.selector.vpc_of];
}

fn write_title(printer: Printer, source: *const DataSource, is_reference: bool) Error!void {
    const function = source.known.function();
    if (data_source.id_of(source)) |id| return (uikit.Title{ .kind = function, .name = id, .is_reference = is_reference }).write(printer.canvas);
    try printer.canvas.write(if (is_reference) .kind_reference else .kind, function);
    try printer.canvas.write(.quiet, "(");
    try (uikit.Key{ .name = "tags", .columns = "tags".len }).write(printer.canvas);
    try printer.write_value(source.selector.tags);
    try printer.canvas.write(.quiet, ")");
}

fn write_values(printer: Printer, source: *const DataSource) Error!void {
    const columns = switch (source.known) {
        .vpc => |vpc| if (vpc.enable_dns_support != null) "enable_dns_hostnames".len else "cidr_block".len,
        .subnet => "availability_zone".len,
        .security_group => "region".len,
    };
    try printer.write_field("region", columns, source.region);
    if (data_source.id_of(source) != null and source.selector == .tags) try printer.write_field("tags", columns, source.selector.tags);
    if (shared_owner_of(printer.resources, source)) |owner| try printer.write_field("owner", columns, owner);
    switch (source.known) {
        inline else => |known| inline for (@typeInfo(@TypeOf(known)).@"struct".fields) |field| {
            if (comptime is_value(field.name)) try write_value(printer, source, field.name, columns, @field(known, field.name));
        },
    }
}

/// Whether the output has the field on a line of its own. The title has the name.
fn is_value(comptime name: []const u8) bool {
    return !std.mem.eql(u8, name, "name") and !std.mem.eql(u8, name, "region");
}

fn write_value(printer: Printer, source: *const DataSource, comptime name: []const u8, columns: usize, value: anytype) Error!void {
    if (!is_known(printer.resources, value)) {
        // Only a check asks for it, and then the resource has the line about it.
        if (!is_shown_unknown(source, name)) return;
        try printer.canvas.start_line(1);
        try (uikit.Key{ .name = name, .columns = columns }).write(printer.canvas);
        try printer.canvas.write(.quiet, "not read yet");
        return printer.canvas.end_line();
    }
    return printer.write_field(name, columns, value);
}

fn is_known(resources: *const ResourceList, value: anytype) bool {
    if (@typeInfo(@TypeOf(value)) == .optional) return value != null;
    const source = data_source.find(resources, value) orelse return true;
    return source.answer != null or source.selector != .vpc_of;
}

/// castor reads the attributes for DNS only when a check needs them.
fn is_shown_unknown(source: *const DataSource, name: []const u8) bool {
    return source.answer == null and !std.mem.startsWith(u8, name, "enable_dns_");
}

/// The account that shares the resource, when it is another one than the account that the file names.
fn shared_owner_of(resources: *const ResourceList, source: *const DataSource) ?[]const u8 {
    const owner = (source.answer orelse return null).owner_id orelse return null;
    const account = resources.get(resources.get(source.region).account);
    return if (std.mem.eql(u8, owner, account.id)) null else owner;
}

/// Writes a line for each check of the resource at `index` that castor did not do.
pub fn write_unchecked(printer: Printer, index: usize) Error!void {
    const canvas = printer.canvas;
    for (printer.resources.unchecked.items) |unchecked| {
        if (unchecked.resource != index) continue;
        try canvas.start_line(1);
        try write_check(printer, unchecked);
    }
}

/// Writes which check castor did not do, and why, to the end of the line.
pub fn write_check(printer: Printer, unchecked: resource_list.Unchecked) Error!void {
    const canvas = printer.canvas;
    switch (unchecked.reason) {
        .after_read => {
            try canvas.print(.label, "not checked yet: {s}", .{unchecked.parameter});
            try canvas.print(.plain, ", which needs {s} of ", .{unchecked.needs});
        },
        .not_read => {
            try canvas.print(.label, "not checked: {s}", .{unchecked.parameter});
            try canvas.print(.plain, ", because castor does not read the {s} of ", .{plural_of(unchecked.needs)});
        },
    }
    try write_reference(printer, &printer.resources.providers.aws.data_sources.items[unchecked.data_source]);
    try canvas.end_line();
}

/// The words for what castor does not read. The JSON has the name of the resource type.
fn plural_of(needs: []const u8) []const u8 {
    const words = [_][2][]const u8{
        .{ "internet_gateway", "internet gateways" },
        .{ "network_interface", "network interfaces" },
        .{ "security_group_vpc_association", "associations with other VPCs" },
        .{ "subnet", "other subnets" },
        .{ "transit_gateway_attachment", "attachments to transit gateways" },
        .{ "vpc_endpoint", "endpoints" },
        .{ "vpc_peering_connection", "peering connections" },
    };
    for (words) |pair| {
        if (std.mem.eql(u8, needs, pair[0])) return pair[1];
    }
    unreachable;
}

pub fn has_unchecked(resources: *const ResourceList, index: usize) bool {
    for (resources.unchecked.items) |unchecked| {
        if (unchecked.resource == index) return true;
    }
    return false;
}

/// Writes that the files have data sources that castor did not read, or nothing.
pub fn write_not_read(printer: Printer) Error!void {
    if (count_named(printer.resources) == 0) return;
    try printer.canvas.write(.plain, "castor show did not read the data sources. castor apply --dry-run reads them");
    const count = count_waiting(printer.resources);
    if (count > 0) try printer.canvas.print(.plain, ", and does {d} more check{s}", .{ count, plural_s(count) });
    try printer.canvas.end_line();
}

/// Writes how many data sources castor read, and how many checks it did not do, or nothing.
pub fn write_read(printer: Printer) Error!void {
    const count = count_named(printer.resources);
    if (count == 0) return;
    const unchecked = printer.resources.unchecked.items.len;
    try printer.canvas.print(.plain, mark ++ " {d} data source{s} read", .{ count, plural_s(count) });
    if (unchecked > 0) try printer.canvas.print(.plain, ", {d} check{s} not done", .{ unchecked, plural_s(unchecked) });
    try printer.canvas.end_line();
}

fn plural_s(count: usize) []const u8 {
    return if (count == 1) "" else "s";
}

/// Writes the values of a data source as members of its line.
pub fn write_json(line: *Line, resources: *const ResourceList, source: *const DataSource) json_lines.Error!void {
    try line.member("provider", "aws");
    try write_json_place(line, resources, source);
    try line.member("read", source.answer != null);
    if (source.answer) |answer| {
        try line.member("id", answer.id);
        try line.member("owner", answer.owner_id);
    }
    try write_json_values(line, resources, source);
    try write_json_unknown(line, resources, source);
}

fn write_json_values(line: *Line, resources: *const ResourceList, source: *const DataSource) json_lines.Error!void {
    try line.name("values");
    try line.json.beginObject();
    switch (source.known) {
        inline else => |known| inline for (@typeInfo(@TypeOf(known)).@"struct".fields) |field| {
            const value = @field(known, field.name);
            if (comptime is_value(field.name)) if (is_known(resources, value)) try write_json_value(line, resources, field.name, value);
        },
    }
    try line.json.endObject();
}

/// Writes the names of the values that castor has not read yet.
fn write_json_unknown(line: *Line, resources: *const ResourceList, source: *const DataSource) json_lines.Error!void {
    try line.name("unknown");
    try line.json.beginArray();
    switch (source.known) {
        inline else => |known| inline for (@typeInfo(@TypeOf(known)).@"struct".fields) |field| {
            if (comptime is_value(field.name)) if (!is_known(resources, @field(known, field.name)) and is_shown_unknown(source, field.name)) try line.json.write(field.name);
        },
    }
    try line.json.endArray();
}

fn write_json_place(line: *Line, resources: *const ResourceList, source: *const DataSource) json_lines.Error!void {
    const region = resources.get(source.region);
    try line.member("account", resources.get(region.account).id);
    try line.member("region", region.name);
    try write_json_selector(line, source);
}

fn write_json_value(line: *Line, resources: *const ResourceList, name: []const u8, value: anytype) json_lines.Error!void {
    if (@typeInfo(@TypeOf(value)) == .optional) return line.member(name, value);
    try line.name(name);
    // A subnet and a security group name their VPC.
    if (data_source.find(resources, value)) |vpc| return write_json_reference(line, resources, vpc);
    try line.json.beginObject();
    try line.member("ref", "aws.vpc");
    try line.member("name", resources.get(value).name);
    try line.json.endObject();
}

fn write_json_selector(line: *Line, source: *const DataSource) json_lines.Error!void {
    try line.name("selector");
    try line.json.beginObject();
    switch (source.selector) {
        .id => |id| try line.member("id", id),
        .tags => |tags| {
            try line.name("tags");
            try line.json.beginObject();
            for (tags.entries) |tag| try line.member(tag.key, tag.value);
            try line.json.endObject();
        },
        .vpc_of => {},
    }
    try line.json.endObject();
}

/// Writes what a value names. For the VPC of a data source that castor has not read, this is an object with `vpc_of`.
pub fn write_json_reference(line: *Line, resources: *const ResourceList, source: *const DataSource) json_lines.Error!void {
    try line.json.beginObject();
    if (source.answer == null and source.selector == .vpc_of) {
        try line.name("vpc_of");
        try write_json_reference(line, resources, user_of(resources, source));
        return line.json.endObject();
    }
    try line.member("ref", source.known.function());
    if (source.answer) |answer| try line.member("id", answer.id);
    try write_json_place(line, resources, source);
    try line.json.endObject();
}

/// Writes the checks of the resource at `index` that castor did not do, or nothing.
pub fn write_json_unchecked(line: *Line, resources: *const ResourceList, index: usize) json_lines.Error!void {
    if (!has_unchecked(resources, index)) return;
    try line.name("unchecked");
    try line.json.beginArray();
    for (resources.unchecked.items) |unchecked| {
        if (unchecked.resource != index) continue;
        try line.json.beginObject();
        try line.member("parameter", unchecked.parameter);
        try line.member("needs", unchecked.needs);
        try line.name("data_source");
        try write_json_reference(line, resources, &resources.providers.aws.data_sources.items[unchecked.data_source]);
        try line.member("reason", unchecked.reason);
        try line.json.endObject();
    }
    try line.json.endArray();
}
