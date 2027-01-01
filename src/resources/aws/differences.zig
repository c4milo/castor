//! The differences between one declared resource and that of AWS, for comparison.zig.
const std = @import("std");
const checks = @import("checks.zig");
const comparison_module = @import("comparison.zig");
const find_tag = @import("resource_reader.zig").find_tag;
const ResourceList = @import("../resource_list.zig").ResourceList;
const scope = @import("../scope.zig");

const Change = comparison_module.Change;
const Comparison = comparison_module.Comparison;
const Difference = comparison_module.Difference;
const Tags = scope.Tags;
const Value = comparison_module.Value;

/// Collects the differences of one resource. Only one can be in use at a time.
pub const Differences = struct {
    comparison: *Comparison,
    /// Where the differences of this resource start in the list of all.
    start: usize,

    pub fn all(differences: Differences) []const Difference {
        return differences.comparison.differences.items[differences.start..];
    }

    pub fn check_text(differences: Differences, field: []const u8, declared: []const u8, actual: ?[]const u8, change: Change) Comparison.Error!void {
        const text = actual orelse return error.IncompleteAnswer;
        if (std.mem.eql(u8, declared, text)) return;
        try differences.add(field, .{ .text = try differences.comparison.copy(text) }, change);
    }

    /// As `check_text`, for a field that can be empty in the files and at AWS.
    pub fn check_optional_text(differences: Differences, field: []const u8, declared: ?[]const u8, actual: ?[]const u8, change: Change) Comparison.Error!void {
        if (actual) |text| return differences.check_text(field, declared orelse "", text, change);
        if (declared != null) try differences.add(field, .none, change);
    }

    pub fn check_boolean(differences: Differences, field: []const u8, declared: bool, actual: ?bool, change: Change) Comparison.Error!void {
        const value = actual orelse return error.IncompleteAnswer;
        if (declared != value) try differences.add(field, .{ .boolean = value }, change);
    }

    /// `actual` is an optional integer.
    pub fn check_number(differences: Differences, field: []const u8, declared: u32, actual: anytype, change: Change) Comparison.Error!void {
        const value = actual orelse return differences.add(field, .none, change);
        if (declared != value) try differences.add(field, .{ .number = value }, change);
    }

    /// Compares a reference to another resource. `declared` is null when AWS does not have that resource.
    pub fn check_id(differences: Differences, field: []const u8, declared: ?[]const u8, actual: ?[]const u8, change: Change) Comparison.Error!void {
        const id = actual orelse return error.IncompleteAnswer;
        if (declared) |text| if (std.mem.eql(u8, text, id)) return;
        try differences.add(field, .{ .id = try differences.comparison.copy(id) }, change);
    }

    /// As `check_id`, for a field that can be empty at AWS.
    pub fn check_optional_id(differences: Differences, field: []const u8, declared: ?[]const u8, actual: ?[]const u8, change: Change) Comparison.Error!void {
        if (actual == null) return differences.add(field, .none, change);
        try differences.check_id(field, declared, actual, change);
    }

    /// Compares a list of other resources with those of AWS, in any order. Each element of `actual` is an ID, or a security
    /// group with its ID. `reader` is the `Reader` of comparison.zig.
    pub fn check_ids(differences: Differences, reader: anytype, field: []const u8, declared: anytype, actual: anytype, change: Change) Comparison.Error!void {
        if (!try has_same_ids(reader, declared, actual)) try differences.add_ids(field, actual, change);
    }

    /// Adds a list of an answer. Each element of `actual` is an ID, an ARN, a security group with its ID, or a
    /// value of a DHCP option.
    pub fn add_ids(differences: Differences, field: []const u8, actual: anytype, change: Change) Comparison.Error!void {
        const results = differences.comparison;
        const start = results.ids.items.len;
        for (actual) |item| results.ids.appendBounded(try results.copy(try id_of_item(item))) catch return error.TooManyResults;
        try differences.add(field, .{ .ids = results.ids.items[start..] }, change);
    }

    pub fn check_tags(differences: Differences, resources: *const ResourceList, name: []const u8, declared: Tags, actual: anytype) Comparison.Error!void {
        // An adopted resource does not have these tags before the first apply.
        if (resources.project) |project| try differences.check_optional_text(checks.castor_project_tag, project.name, find_tag(actual, checks.castor_project_tag), .in_place);
        if (checks.can_be_tag(name)) try differences.check_optional_text(checks.castor_name_tag, name, find_tag(actual, checks.castor_name_tag), .in_place);
        if (has_same_tags(declared, actual)) return;
        const tags = &differences.comparison.tags;
        const start = tags.items.len;
        for (actual) |tag| {
            const key = tag.key orelse return error.IncompleteAnswer;
            if (checks.is_reserved_tag(key)) continue;
            tags.appendBounded(.{ .key = try differences.comparison.copy(key), .value = try differences.comparison.copy(tag.value orelse "") }) catch return error.TooManyResults;
        }
        try differences.add("tags", .{ .tags = .{ .entries = tags.items[start..] } }, .in_place);
    }

    pub fn add(differences: Differences, field: []const u8, actual: Value, change: Change) error{TooManyResults}!void {
        differences.comparison.differences.appendBounded(.{ .field = field, .actual = actual, .change = change }) catch return error.TooManyResults;
    }
};

/// Whether the tags at AWS are the declared ones and those that castor or AWS sets. AWS gives them in any order, and each
/// key once.
fn has_same_tags(declared: Tags, actual: anytype) bool {
    var count: usize = 0;
    for (actual) |tag| count += @intFromBool(!checks.is_reserved_tag(tag.key orelse return false));
    if (count != declared.entries.len) return false;
    for (declared.entries) |tag| {
        const value = find_tag(actual, tag.key) orelse return false;
        if (!std.mem.eql(u8, value, tag.value)) return false;
    }
    return true;
}

/// Whether AWS has the declared resources and no others. Neither side has one twice.
fn has_same_ids(reader: anytype, declared: anytype, actual: anytype) Comparison.Error!bool {
    var known: usize = 0;
    for (actual) |item| {
        const id = try id_of_item(item);
        for (declared) |handle| known += @intFromBool(std.mem.eql(u8, reader.id_of(handle) orelse continue, id));
    }
    return known == actual.len and known == declared.len;
}

fn id_of_item(item: anytype) Comparison.Error![]const u8 {
    if (@TypeOf(item) == []const u8) return item;
    const id = if (@hasField(@TypeOf(item), "value")) item.value else item.group_id;
    return id orelse error.IncompleteAnswer;
}
