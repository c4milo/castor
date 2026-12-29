//! Compares the resources that the files declare with those that AWS has. It only reads.
//!
//! AWS chooses the ID of a network, and castor saves none. So castor finds a resource again by the tag `castor:name`,
//! which holds its name in the files. It finds a resource without tags, such as an attachment, by the resources that it
//! joins.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../limits.zig");
const location = @import("location.zig");
const network_comparison = @import("network_comparison.zig");
const resource_list = @import("resource_list.zig");
const scope = @import("scope.zig");

const Allocator = std.mem.Allocator;
const Handle = alondra.Handle;
const Region = location.Region;
const ResourceList = resource_list.ResourceList;
const Tags = scope.Tags;

/// What AWS has for one declared resource.
pub const State = union(enum) {
    /// castor cannot compare this type of resource yet.
    not_compared,
    missing,
    found: Found,

    pub const Found = struct {
        /// The ID at AWS, such as `vpc-0a1b2c3d`. Null for a resource that has none, such as an attachment.
        id: ?[]const u8,
        /// Empty when AWS has what the files declare.
        differences: []const Difference,
    };
};

/// A field with another value at AWS than in the files.
pub const Difference = struct {
    /// The name of the parameter in the files.
    field: []const u8,
    /// The value at AWS.
    actual: Value,
    change: Change,
};

pub const Value = union(enum) {
    text: []const u8,
    boolean: bool,
    /// All tags but those that AWS or castor sets.
    tags: Tags,
    /// The ID of another resource.
    id: []const u8,
};

pub const Change = enum {
    in_place,
    /// AWS cannot change the field of a resource. Only a new resource can have the declared value.
    replacement,
};

/// A resource with the tag `castor:name` that the files do not declare. A file declared it before, or another
/// configuration declares it.
pub const Undeclared = struct {
    /// The function of its type, such as `aws_vpc`.
    function: []const u8,
    region: Handle(Region),
    id: []const u8,
    name: []const u8,
};

pub const Comparison = struct {
    /// The state of each resource, at its position in the `ResourceList`.
    states: std.ArrayList(State),
    /// Only from the regions that the files name.
    undeclared: std.ArrayList(Undeclared),
    /// The resource whose name AWS has twice, after `error.SameNameTwice`.
    same_name: ?SameName = null,
    /// The memory of the results. `init` gives each list its full capacity, so that no list moves.
    differences: std.ArrayList(Difference),
    tags: std.ArrayList(Tags.Entry),
    texts: std.ArrayList(u8),
    /// Holds one page of resources, and stays valid while `resource_answer` changes.
    page_answer: []u8,
    /// Holds the answer about one resource.
    resource_answer: []u8,

    pub const SameName = struct {
        /// The position of the resource in the `ResourceList`.
        index: usize,
        ids: [2][]const u8,
    };

    pub const Error = error{
        /// One region has two resources of the same type with the name of a declared one, and castor cannot tell which one is meant.
        SameNameTwice,
        /// The resources take more pages than `limits.answer_pages_max`.
        TooManyPages,
        /// AWS left out a value that it always gives.
        IncompleteAnswer,
        /// The results exceed a limit of limits.zig, such as `limits.differences_max`.
        TooManyResults,
    };

    pub fn init(gpa: Allocator) Allocator.Error!Comparison {
        var states: std.ArrayList(State) = try .initCapacity(gpa, limits.resources_max);
        errdefer states.deinit(gpa);
        var undeclared: std.ArrayList(Undeclared) = try .initCapacity(gpa, limits.resources_max);
        errdefer undeclared.deinit(gpa);
        var differences: std.ArrayList(Difference) = try .initCapacity(gpa, limits.differences_max);
        errdefer differences.deinit(gpa);
        var tags: std.ArrayList(Tags.Entry) = try .initCapacity(gpa, limits.different_tags_max);
        errdefer tags.deinit(gpa);
        var texts: std.ArrayList(u8) = try .initCapacity(gpa, limits.comparison_text_bytes_max);
        errdefer texts.deinit(gpa);
        const page_answer = try gpa.alloc(u8, limits.page_answer_bytes);
        errdefer gpa.free(page_answer);
        return .{
            .states = states,
            .undeclared = undeclared,
            .differences = differences,
            .tags = tags,
            .texts = texts,
            .page_answer = page_answer,
            .resource_answer = try gpa.alloc(u8, limits.resource_answer_bytes),
        };
    }

    pub fn deinit(comparison: *Comparison, gpa: Allocator) void {
        comparison.states.deinit(gpa);
        comparison.undeclared.deinit(gpa);
        comparison.differences.deinit(gpa);
        comparison.tags.deinit(gpa);
        comparison.texts.deinit(gpa);
        gpa.free(comparison.page_answer);
        gpa.free(comparison.resource_answer);
        comparison.* = undefined;
    }

    /// Asks AWS for the resources, and fills `states` and `undeclared`. Call it once.
    ///
    /// `client` sends the requests. It is a pointer to a type with this method, which returns the output of the operation
    /// and keeps the output's texts and lists in `answer` alone:
    ///
    /// `fn call(client: *Client, account: Account, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output`
    pub fn run(comparison: *Comparison, resources: *const ResourceList, client: anytype) !void {
        std.debug.assert(comparison.states.items.len == 0);
        comparison.states.appendNTimesAssumeCapacity(.not_compared, resources.entries.items.len);
        const reader: Reader(@TypeOf(client)) = .{ .comparison = comparison, .resources = resources, .client = client };
        try network_comparison.compare(reader);
    }

    /// Copies a text out of an answer.
    fn copy(comparison: *Comparison, text: []const u8) error{TooManyResults}![]const u8 {
        const start = comparison.texts.items.len;
        comparison.texts.appendSliceBounded(text) catch return error.TooManyResults;
        return comparison.texts.items[start..];
    }

    /// Starts the list of the differences of one resource.
    pub fn new_differences(comparison: *Comparison) Differences {
        return .{ .comparison = comparison, .start = comparison.differences.items.len };
    }
};

/// Reads the resources of AWS, one type after the other. The comparison of a type runs after those of the types that it
/// refers to, so that `id_of` knows their IDs.
fn Reader(comptime Client: type) type {
    return struct {
        comparison: *Comparison,
        resources: *const ResourceList,
        client: Client,

        const Self = @This();

        /// Compares the resources of an EC2 type that has tags. `Kind` declares:
        ///
        /// - `Declared`: the type in the files, such as `network.Vpc`.
        /// - `Describe`: the request that lists the resources, such as `ec2.DescribeVpcs`. It takes filters and gives pages.
        /// - `list` and `id`: the names of the field of the output with the resources, and of their field with the ID.
        /// - `fn compare(reader, differences: Differences, declared, actual) !void`: compares all fields but `name` and `tags`.
        pub fn compare_tagged(reader: Self, comptime Kind: type) !void {
            reader.set_missing(Kind.Declared);
            for (0..reader.resources.regions.items.len) |index| try compare_region(reader, Kind, .{ .index = @intCast(index) });
        }

        /// Marks the resources of a type as missing, until an answer has them.
        pub fn set_missing(reader: Self, comptime Declared: type) void {
            for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
                if (entry.as(Declared) != null) state.* = .missing;
            }
        }

        /// The region of a resource whose type has one.
        pub fn region_of(reader: Self, declared: anytype) Handle(Region) {
            return reader.resources.location_of(declared).region.?;
        }

        pub fn call(reader: Self, region: Handle(Region), operation: anytype, answer: []u8) !@TypeOf(operation).Output {
            const declared = reader.resources.get(region);
            return reader.client.call(reader.resources.get(declared.account), declared.name, operation, answer);
        }

        /// The ID of a declared resource, or null when AWS does not have the resource.
        pub fn id_of(reader: Self, handle: anytype) ?[]const u8 {
            return switch (reader.comparison.states.items[handle.index]) {
                .found => |found| found.id,
                .missing => null,
                // The comparison of its type runs first.
                .not_compared => unreachable,
            };
        }
    };
}

fn compare_region(reader: anytype, comptime Kind: type, region: Handle(Region)) !void {
    var next_token: ?[]const u8 = null;
    for (0..limits.answer_pages_max) |_| {
        const output = try reader.call(region, Kind.Describe{
            .filters = &.{.{ .name = "tag-key", .values = &.{scope.castor_name_tag} }},
            .max_results = limits.page_resources_max,
            .next_token = next_token,
        }, reader.comparison.page_answer);
        for (@field(output, Kind.list)) |actual| try compare_one(reader, Kind, region, actual);
        // The next page replaces this one in memory.
        const token = output.next_token orelse return;
        // Some operations end the last page with an empty token.
        if (token.len == 0) return;
        next_token = try reader.comparison.copy(token);
    }
    return error.TooManyPages;
}

fn compare_one(reader: anytype, comptime Kind: type, region: Handle(Region), actual: anytype) !void {
    const comparison = reader.comparison;
    if (@hasField(@TypeOf(actual), "state") and std.mem.eql(u8, actual.state, "deleting")) return;
    const id = try comparison.copy(@field(actual, Kind.id));
    const name = find_tag(actual.tags, scope.castor_name_tag) orelse return error.IncompleteAnswer;
    const index = find_declared(reader, Kind.Declared, region, name) orelse {
        const function = comptime resource_list.function_of(Kind.Declared);
        return comparison.undeclared.appendBounded(.{ .function = function, .region = region, .id = id, .name = try comparison.copy(name) }) catch error.TooManyResults;
    };
    const state = &comparison.states.items[index];
    if (state.* == .found) {
        comparison.same_name = .{ .index = index, .ids = .{ state.found.id.?, id } };
        return error.SameNameTwice;
    }
    const declared = reader.resources.entries.items[index].as(Kind.Declared).?;
    const differences = comparison.new_differences();
    try Kind.compare(reader, differences, declared, actual);
    try differences.check_tags(declared.name, declared.tags, actual.tags);
    state.* = .{ .found = .{ .id = id, .differences = differences.all() } };
}

fn find_declared(reader: anytype, comptime Declared: type, region: Handle(Region), name: []const u8) ?usize {
    for (reader.resources.entries.items, 0..) |entry, index| {
        const declared = entry.as(Declared) orelse continue;
        if (std.mem.eql(u8, declared.name, name) and reader.region_of(declared).index == region.index) return index;
    }
    return null;
}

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

    pub fn check_boolean(differences: Differences, field: []const u8, declared: bool, actual: ?bool, change: Change) Comparison.Error!void {
        const value = actual orelse return error.IncompleteAnswer;
        if (declared != value) try differences.add(field, .{ .boolean = value }, change);
    }

    /// Compares a reference to another resource. `declared` is null when AWS does not have that resource.
    pub fn check_id(differences: Differences, field: []const u8, declared: ?[]const u8, actual: ?[]const u8, change: Change) Comparison.Error!void {
        const id = actual orelse return error.IncompleteAnswer;
        if (declared) |text| if (std.mem.eql(u8, text, id)) return;
        try differences.add(field, .{ .id = try differences.comparison.copy(id) }, change);
    }

    fn check_tags(differences: Differences, name: []const u8, declared: Tags, actual: anytype) Comparison.Error!void {
        // A person can change the tag `Name` in the console of AWS.
        try differences.check_text("name", name, find_tag(actual, scope.name_tag) orelse "", .in_place);
        if (has_same_tags(declared, actual)) return;
        const tags = &differences.comparison.tags;
        const start = tags.items.len;
        for (actual) |tag| {
            const key = tag.key orelse return error.IncompleteAnswer;
            if (scope.is_reserved_tag(key)) continue;
            tags.appendBounded(.{ .key = try differences.comparison.copy(key), .value = try differences.comparison.copy(tag.value orelse "") }) catch return error.TooManyResults;
        }
        try differences.add("tags", .{ .tags = .{ .entries = tags.items[start..] } }, .in_place);
    }

    fn add(differences: Differences, field: []const u8, actual: Value, change: Change) error{TooManyResults}!void {
        differences.comparison.differences.appendBounded(.{ .field = field, .actual = actual, .change = change }) catch return error.TooManyResults;
    }
};

/// Whether the tags at AWS are the declared ones and those that castor or AWS sets. AWS gives them in any order, and each
/// key once.
fn has_same_tags(declared: Tags, actual: anytype) bool {
    var count: usize = 0;
    for (actual) |tag| count += @intFromBool(!scope.is_reserved_tag(tag.key orelse return false));
    if (count != declared.entries.len) return false;
    for (declared.entries) |tag| {
        const value = find_tag(actual, tag.key) orelse return false;
        if (!std.mem.eql(u8, value, tag.value)) return false;
    }
    return true;
}

fn find_tag(tags: anytype, key: []const u8) ?[]const u8 {
    for (tags) |tag| {
        if (std.mem.eql(u8, tag.key orelse continue, key)) return tag.value orelse "";
    }
    return null;
}
