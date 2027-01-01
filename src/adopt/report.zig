//! Writes what `castor adopt` found: what is in the code, what is not, and why. docs/json.md lists the lines for a program.
const std = @import("std");
const adopt = @import("adopt.zig");
const adoption_reader = @import("../resources/aws/adoption_reader.zig");
const draft_module = @import("draft.zig");
const json_lines = @import("../json_lines.zig");
const project = @import("../resources/project.zig");
const resource_module = @import("../resources/resource.zig");
const uikit = @import("uikit");

const Draft = draft_module.Draft;
const Line = json_lines.Line;
const Reason = draft_module.Reason;
const Resource = draft_module.Resource;
const VisibleText = uikit.VisibleText;
const Writer = std.Io.Writer;

pub const Error = uikit.Error;

pub const AdoptionReport = struct {
    /// After its `run`.
    adopter: *const adopt.Adopter,
    search: Search,

    pub const Search = enum {
        everything,
        /// Some VPCs, and what is in them.
        vpcs,
        /// Single resources. castor then did not look for others.
        ids,
    };

    /// Writes the report for a person. It names a resource that is not in the code when it is alone in its group.
    pub fn write(report: AdoptionReport, writer: *Writer) Error!void {
        const adopter = report.adopter;
        const draft = &adopter.draft;
        for (draft.regions.items, 0..) |region, index| try write_region(draft, region, index, writer);
        try write_lookups(draft, writer);
        try write_undeclared_settings(draft, writer);
        var has_group = false;
        for (std.enums.values(Reason)) |reason| has_group = try report.write_left_out(reason, writer) or has_group;
        if (has_group) try writer.writeAll("To list each resource, run the same command with --json\n\n");
        try write_refused_regions(draft, writer);
        if (report.search == .vpcs) try writer.writeAll("Not searched: the elastic IPs that no NAT gateway of these VPCs has, because " ++ address_reason ++ "\n\n");
        if (report.search != .ids) try write_not_searched(writer);
        try report.write_end(writer);
    }

    /// Writes the totals, and what the person can do next.
    fn write_end(report: AdoptionReport, writer: *Writer) Error!void {
        const totals = report.count();
        const resources = if (totals.adopted == 1) "resource" else "resources";
        const settings = if (totals.not_declared == 1) "setting" else "settings";
        try writer.print("{d} {s} in the code, {d} left out, {d} {s} without an argument\n", .{ totals.adopted, resources, totals.left_out, totals.not_declared, settings });
        if (totals.adopted + totals.left_out == 0) return writer.writeAll("castor found no resource for this filter. Check the filter, the credentials and AWS_ENDPOINT_URL\n");
        if (totals.adopted == 0) return writer.writeAll("castor can adopt none of these resources. The reasons are above\n");
        if (report.adopter.project == null) try writer.writeAll("The code names no project. The file needs a line such as " ++ project.example ++ ", or give --project to this command\n");
        try writer.writeAll("Save the code in a file, such as web.star, and then run castor apply --dry-run web.star\n");
    }

    /// Writes the resources that castor left out for one reason. A resource that needs one of them only counts. Returns whether a
    /// line stands for several resources.
    fn write_left_out(report: AdoptionReport, reason: Reason, writer: *Writer) Error!bool {
        const draft = &report.adopter.draft;
        var has_title = false;
        var has_group = false;
        for (draft.resources.items, 0..) |*resource, index| {
            if (resource.left_out == null or resource.left_out.?.reason != reason or resource.cause != index) continue;
            const group = group_of(draft, index);
            if (group.first != index) continue;
            if (!has_title) try report.write_reason(reason, writer);
            has_title = true;
            has_group = has_group or group.count > 1;
            try write_group(draft, group, writer);
        }
        if (has_title) try writer.writeByte('\n');
        return has_group;
    }

    fn write_reason(report: AdoptionReport, reason: Reason, writer: *Writer) Error!void {
        try writer.print("Left out, because {s}", .{sentence_of(reason)});
        if (reason == .needs and report.search == .ids) try writer.writeAll(". If castor can adopt it, give its ID with --id too");
        try writer.writeAll(":\n");
    }

    /// Writes one object on each line.
    pub fn write_json(report: AdoptionReport, writer: *Writer) Error!void {
        const draft = &report.adopter.draft;
        for (draft.order.items) |index| {
            const resource = &draft.resources.items[index];
            var line = try start_line(writer, "adopted", draft, resource);
            if (resource.variable.len > 0) try line.member("variable", resource.variable);
            try line.end();
        }
        try write_lookup_lines(draft, writer);
        for (draft.undeclared_settings.items) |setting| {
            const resource = &draft.resources.items[setting.resource];
            if (resource.left_out != null) continue;
            var line = try start_line(writer, "not_declared", draft, resource);
            try line.member("setting", setting.name);
            try line.member("value", setting.value);
            try line.end();
        }
        for (draft.resources.items) |*resource| {
            if (resource.left_out != null) try write_left_out_line(draft, resource, writer);
        }
        try report.write_not_searched_lines(writer);
        if (report.adopter.source.len > 0) {
            var code: Line = try .start(writer, "code");
            try code.member("text", report.adopter.source);
            try code.end();
        }
        const totals = report.count();
        var line: Line = try .start(writer, "summary");
        inline for (.{ "adopted", "left_out", "not_declared" }) |name| try line.member(name, @field(totals, name));
        try line.member("account", if (report.adopter.source.len > 0) @as(?[]const u8, report.adopter.account.id) else null);
        try line.end();
    }

    fn write_not_searched_lines(report: AdoptionReport, writer: *Writer) Error!void {
        for (report.adopter.draft.regions.items) |region| {
            const refusal = region.refusal orelse continue;
            var line: Line = try .start(writer, "not_searched");
            try line.member("region", region.name);
            try line.member("message", refusal);
            try line.end();
        }
        if (report.search == .ids) return;
        if (report.search == .vpcs) {
            var line: Line = try .start(writer, "not_searched");
            try line.member("function", @as([]const u8, "aws.eip"));
            try line.member("message", @as([]const u8, "castor searched only the addresses of the NAT gateways, because " ++ address_reason));
            try line.end();
        }
        for (adoption_reader.not_searched) |function| {
            var line: Line = try .start(writer, "not_searched");
            try line.member("function", function);
            try line.member("message", @as([]const u8, "castor does not adopt this type yet"));
            try line.end();
        }
    }

    fn count(report: AdoptionReport) struct { adopted: usize, left_out: usize, not_declared: usize } {
        const draft = &report.adopter.draft;
        var not_declared: usize = 0;
        for (draft.undeclared_settings.items) |setting| not_declared += @intFromBool(draft.resources.items[setting.resource].left_out == null);
        return .{ .adopted = draft.order.items.len, .left_out = draft.resources.items.len - draft.order.items.len, .not_declared = not_declared };
    }
};

fn visible(text: []const u8) VisibleText {
    return .{ .text = text };
}

/// Writes how many resources of each type the code has in a region.
fn write_region(draft: *const Draft, region: draft_module.Region, region_index: usize, writer: *Writer) Error!void {
    var has_title = false;
    inline for (@typeInfo(resource_module.Resource).@"union".fields) |field| {
        var count: usize = 0;
        for (draft.order.items) |index| {
            const resource = &draft.resources.items[index];
            count += @intFromBool(resource.region == region_index and std.mem.eql(u8, resource.function, field.name));
        }
        if (count > 0) {
            if (!has_title) try writer.print("In the code, from {f}:\n", .{visible(region.name)});
            has_title = true;
            try writer.print("{d:>7} {s}\n", .{ count, field.name });
        }
    }
    if (has_title) try writer.writeByte('\n');
}

fn write_lookups(draft: *const Draft, writer: *Writer) Error!void {
    if (draft.lookups.items.len == 0) return;
    try writer.writeAll("In the code as data sources, because the resources refer to them. castor does not change them:\n");
    for (draft.lookups.items) |lookup| try writer.print("    {s} {f} in {f}\n", .{ lookup.function, visible(lookup.id), visible(draft.regions.items[lookup.region].name) });
    try writer.writeByte('\n');
}

fn write_lookup_lines(draft: *const Draft, writer: *Writer) Error!void {
    for (draft.lookups.items) |lookup| {
        var line: Line = try .start(writer, "looked_up");
        try line.member("function", lookup.function);
        try line.member("region", draft.regions.items[lookup.region].name);
        try line.member("id", lookup.id);
        try line.member("variable", lookup.variable);
        try line.end();
    }
}

fn write_undeclared_settings(draft: *const Draft, writer: *Writer) Error!void {
    var has_title = false;
    for (draft.undeclared_settings.items) |setting| {
        const resource = &draft.resources.items[setting.resource];
        if (resource.left_out != null) continue;
        if (!has_title) try writer.writeAll("castor has no argument for these settings, and does not change them:\n");
        has_title = true;
        try writer.writeAll("    ");
        try write_title(draft, resource, writer);
        try writer.print(": {f} is \"{f}\"\n", .{ visible(setting.name), VisibleText{ .text = setting.value, .context = .quoted } });
    }
    if (has_title) try writer.writeByte('\n');
}

const Group = struct { first: usize, count: usize = 0, dependents: usize = 0 };

fn write_group(draft: *const Draft, group: Group, writer: *Writer) Error!void {
    const resource = &draft.resources.items[group.first];
    const detail = resource.left_out.?.detail;
    try writer.writeAll("    ");
    if (group.count == 1) try write_title(draft, resource, writer) else try writer.print("{d} {s} in {f}", .{ group.count, resource.function, visible(draft.regions.items[resource.region].name) });
    if (resource.left_out.?.reason != .managed) {
        if (detail.len > 0) try writer.print(": {f}", .{visible(detail)});
    } else if (group.count == 1) try write_project_and_name(resource, writer);
    if (group.dependents > 0) try writer.print(", and {d} {s} {s}", .{
        group.dependents,
        if (group.dependents == 1) "resource that needs" else "resources that need",
        if (group.count == 1) "it" else "them",
    });
    try writer.writeByte('\n');
}

/// Writes the project that has a resource, and its name there. Without the tag `castor:name`, the name is the one at AWS or the ID.
fn write_project_and_name(resource: *const Resource, writer: *Writer) Error!void {
    if (resource.castor_project) |name| try writer.print(": castor:project is \"{f}\", and its name there is", .{quoted(name)}) else try writer.writeAll(": its name is");
    try writer.print(" \"{f}\"", .{quoted(resource.left_out.?.detail)});
}

fn quoted(text: []const u8) VisibleText {
    return .{ .text = text, .context = .quoted };
}

/// The resources that one line of the report stands for. A large account can have thousands that differ only in their IDs.
fn group_of(draft: *const Draft, index: usize) Group {
    const resources = draft.resources.items;
    var group: Group = .{ .first = index };
    for (resources, 0..) |*other, position| {
        if (position != index and !is_in_group(&resources[index], other)) continue;
        group.first = @min(group.first, position);
        group.count += 1;
        group.dependents += other.dependents;
    }
    return group;
}

fn is_in_group(resource: *const Resource, other: *const Resource) bool {
    const left_out = resource.left_out.?;
    const other_left_out = other.left_out orelse return false;
    if (left_out.reason != other_left_out.reason or resource.region != other.region or !std.mem.eql(u8, resource.function, other.function)) return false;
    return switch (left_out.reason) {
        .managed, .default_vpc, .main_route_table, .default_security_group => true,
        .other_owner => std.mem.eql(u8, left_out.detail, other_left_out.detail),
        else => false,
    };
}

/// Why `--vpc` finds only the addresses of NAT gateways.
const address_reason = "AWS does not say which VPC an elastic IP belongs to";

fn write_refused_regions(draft: *const Draft, writer: *Writer) Error!void {
    var has_title = false;
    for (draft.regions.items) |region| {
        const refusal = region.refusal orelse continue;
        if (!has_title) try writer.writeAll("Not searched:\n");
        has_title = true;
        try writer.print("    {f}: {f}\n", .{ visible(region.name), visible(refusal) });
    }
    if (has_title) try writer.writeByte('\n');
}

fn write_not_searched(writer: *Writer) Error!void {
    try writer.writeAll("Not searched, because castor does not adopt these types yet:");
    for (adoption_reader.not_searched, 0..) |function, index| try writer.print("{s}{s}", .{ if (index % 4 == 0) "\n    " else ", ", function });
    try writer.writeAll("\n\n");
}

/// Writes a resource such as `aws.vpc "web" vpc-0a1b2c3d in us-east-1`.
fn write_title(draft: *const Draft, resource: *const Resource, writer: *Writer) Error!void {
    const has_id_as_name = std.mem.eql(u8, resource.name orelse "", resource.id);
    const title: uikit.Title = .{ .kind = resource.function, .name = if (has_id_as_name) null else resource.name };
    try title.write(.plain(writer));
    try writer.print(" {f} in {f}", .{ visible(resource.id), visible(draft.regions.items[resource.region].name) });
}

/// The end of a sentence that starts with "because".
fn sentence_of(reason: Reason) []const u8 {
    return switch (reason) {
        .managed => "they have a tag of castor, so castor manages them already",
        .other_owner => "another tool or service made them and changes them",
        .other_account => "they belong to another account",
        .default_vpc => "they are a default VPC, or subnets that AWS made in one. To adopt them, give the ID of the VPC with --vpc",
        .main_route_table => "they are the main route tables of their VPCs, which castor cannot declare",
        .default_security_group => "they are the default security groups of their VPCs, which castor cannot declare",
        .not_supported => "castor cannot declare one of their settings",
        .needs => "they need a resource that is not in the code, and a data source for it is not enough",
        .same_name => "castor finds a resource by its name, and another one has the same name",
        .cycle => "their rules lead to security groups that refer to each other, and the code can refer only to an earlier one",
        .refused => "a check of castor refuses them",
    };
}

fn write_left_out_line(draft: *const Draft, resource: *const Resource, writer: *Writer) Error!void {
    const left_out = resource.left_out.?;
    var line = try start_line(writer, "left_out", draft, resource);
    try line.member("reason", left_out.reason);
    if (left_out.detail.len > 0) try line.member("detail", left_out.detail);
    if (left_out.reason == .managed) try line.member("project", resource.castor_project);
    try line.name("needs");
    try line.json.beginArray();
    var references = resource.references();
    while (references.next()) |id| {
        const target = draft.find(id);
        if (target == null or target.?.left_out != null) try line.json.write(id);
    }
    try line.json.endArray();
    try line.end();
}

fn start_line(writer: *Writer, kind: []const u8, draft: *const Draft, resource: *const Resource) Error!Line {
    var line: Line = try .start(writer, kind);
    try line.member("function", resource.function);
    try line.member("name", resource.name);
    try line.member("region", draft.regions.items[resource.region].name);
    try line.member("id", resource.id);
    return line;
}

test "each reason has a sentence that follows because" {
    for (std.enums.values(Reason)) |reason| try std.testing.expect(!std.mem.endsWith(u8, sentence_of(reason), "."));
}
