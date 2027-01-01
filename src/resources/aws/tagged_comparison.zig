//! Finds the resources of the project of the files at AWS, and compares them. The tag `castor:project` leads to them, and the
//! tag `castor:name` says which one each of them is.
const std = @import("std");
const adoption_comparison = @import("adoption_comparison.zig");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const comparison_module = @import("comparison.zig");
const resource_list = @import("../resource_list.zig");
const resource_reader = @import("resource_reader.zig");
const resource_state = @import("resource_state.zig");
const tagged_types = @import("tagged_types.zig");

const Handle = alondra.Handle;
const Region = @import("location.zig").Region;
const ResourceList = resource_list.ResourceList;

/// A resource of the project that another file declares.
pub const OtherFile = struct {
    /// The function of its type, such as `aws.vpc`.
    function: []const u8,
    region: Handle(Region),
    id: []const u8,
    name: []const u8,
};

/// Compares the resources of one type. `reader` is the `Reader` of comparison.zig, which says what `Kind` has.
pub fn compare(reader: anytype, comptime Kind: type) !void {
    reader.set_missing(Kind.Declared);
    // Without a project, castor finds only what the files adopt.
    if (reader.resources.project) |project| {
        var regions = tagged_types.regions_of(reader, Kind).iterator(.{});
        while (regions.next()) |index| try compare_region(reader, Kind, .{ .index = @intCast(index) }, project.name);
    }
    try adoption_comparison.compare(reader, Kind);
}

fn compare_region(reader: anytype, comptime Kind: type, region: Handle(Region), project: []const u8) !void {
    const Page = struct {
        reader: @TypeOf(reader),
        region: Handle(Region),

        pub fn take(page: @This(), output: Kind.Describe.Output) !void {
            if (!@hasDecl(Kind, "groups")) return page.take_list(@field(output, Kind.list));
            for (@field(output, Kind.groups)) |group| try page.take_list(@field(group, Kind.list));
        }

        fn take_list(page: @This(), list: anytype) !void {
            for (list) |actual| try compare_one(page.reader, Kind, page.region, actual);
        }
    };
    const page: Page = .{ .reader = reader, .region = region };
    if (@hasDecl(Kind, "has_tag_filter")) return reader.each_page(region, resource_reader.request_of(Kind), page);
    try reader.each_page(region, resource_reader.filtered(Kind, &.{.{ .name = "tag:" ++ checks.castor_project_tag, .values = &.{project} }}), page);
}

fn compare_one(reader: anytype, comptime Kind: type, region: Handle(Region), actual: anytype) !void {
    const comparison = reader.comparison;
    if (resource_state.is_gone(Kind, actual)) return;
    if (@hasDecl(Kind, "is_from_castor") and !Kind.is_from_castor(actual)) return;
    // Some requests have no filter for tags, and moto ignores that of others.
    const name = name_in_project(reader.resources, Kind, actual) orelse return;
    try check_file(reader, Kind, region, actual, name);
    const index = find_declared(reader, Kind.Declared, region, name) orelse {
        const function = comptime resource_list.function_of(Kind.Declared);
        const id = try comparison.copy(@field(actual, Kind.id));
        return comparison.undeclared.appendBounded(.{ .function = function, .region = region, .id = id, .name = try comparison.copy(name) }) catch error.TooManyResults;
    };
    const state = comparison.states.items[index];
    if (state == .found) {
        comparison.same_name = .{ .index = index, .ids = .{ state.found.id.?, try comparison.copy(@field(actual, Kind.id)) } };
        return error.SameNameTwice;
    }
    try comparison_module.compare_found(reader, Kind, index, actual);
}

/// The name that a resource has in the files of the project, or null when it belongs to another project or to none.
pub fn name_in_project(resources: *const ResourceList, comptime Kind: type, actual: anytype) ?[]const u8 {
    const project = resources.project orelse return null;
    const found = resource_reader.find_tag(resource_reader.tags_of(Kind, actual), checks.castor_project_tag) orelse return null;
    return if (std.mem.eql(u8, found, project.name)) name_of(Kind, actual) else null;
}

/// The name of a resource that castor made. A name that cannot be a tag is only in the resource itself. When a person removed
/// the tag, nothing but the ID is left.
pub fn name_of(comptime Kind: type, actual: anytype) []const u8 {
    if (resource_reader.find_tag(resource_reader.tags_of(Kind, actual), checks.castor_name_tag)) |name| return name;
    const own_name: ?[]const u8 = if (@hasDecl(Kind, "own_name")) Kind.own_name(actual) else null;
    return own_name orelse @field(actual, Kind.id);
}

/// Whether the tag `castor:source` has the path of another file. The next apply writes a tag that is missing.
pub fn is_of_other_file(reader: anytype, comptime Kind: type, actual: anytype) bool {
    const source_path = &(reader.comparison.source_path orelse return false);
    const source = resource_reader.find_tag(resource_reader.tags_of(Kind, actual), checks.castor_source_tag) orelse return false;
    return !source_path.is_in(source);
}

/// Refuses a resource of the project that another file declares.
fn check_file(reader: anytype, comptime Kind: type, region: Handle(Region), actual: anytype, name: []const u8) !void {
    const comparison = reader.comparison;
    if (!is_of_other_file(reader, Kind, actual)) return;
    comparison.other_file = .{
        .function = comptime resource_list.function_of(Kind.Declared),
        .region = region,
        .id = try comparison.copy(@field(actual, Kind.id)),
        .name = try comparison.copy(name),
    };
    return error.OtherFile;
}

/// The position of the declared resource with this name.
pub fn find_declared(reader: anytype, comptime Declared: type, region: Handle(Region), name: []const u8) ?usize {
    for (reader.resources.entries.items, 0..) |entry, index| {
        const declared = entry.as(Declared) orelse continue;
        if (resource_list.is_equal(declared.name, name, Declared.key.ignores_case) and reader.region_of(declared).index == region.index) return index;
    }
    return null;
}
