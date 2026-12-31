//! Compares the resources that the files declare with those that AWS has. It only reads.
//!
//! AWS chooses the ID of a network, and castor saves none. So castor finds a resource again by the tag `castor:name`,
//! which holds its name in the files. It finds a resource without tags by what identifies it at AWS, such as the route
//! table and the block of a route.
const std = @import("std");
const alondra = @import("alondra");
const ec2_instance_comparison = @import("ec2_instance_comparison.zig");
const eip_comparison = @import("eip_comparison.zig");
const limits = @import("../limits.zig");
const location = @import("location.zig");
const network_comparison = @import("network_comparison.zig");
const network_interface_comparison = @import("network_interface_comparison.zig");
const resource_list = @import("resource_list.zig");
const route_comparison = @import("route_comparison.zig");
const scope = @import("scope.zig");
const security_group_comparison = @import("security_group_comparison.zig");
const volume_comparison = @import("volume_comparison.zig");

const Allocator = std.mem.Allocator;
const Handle = alondra.Handle;
const Region = location.Region;
const ResourceList = resource_list.ResourceList;
const Tags = scope.Tags;

/// What AWS has for one declared resource.
pub const State = union(enum) {
    /// castor cannot compare resources of this type yet.
    not_compared,
    missing,
    found: Found,

    pub const Found = struct {
        /// The ID at AWS, such as `vpc-0a1b2c3d`. Null for a resource that has none, such as the attachment of a volume.
        id: ?[]const u8,
        /// Empty when AWS has what the files declare.
        differences: []const Difference,
    };

    pub fn outcome(state: State) Outcome {
        return switch (state) {
            .not_compared => .not_compared,
            .missing => .missing,
            .found => |found| if (found.differences.len == 0) .same else .different,
        };
    }
};

/// What a comparison says about one resource. The totals have one number for each.
pub const Outcome = enum { same, different, missing, not_compared };
pub const Counts = std.EnumArray(Outcome, usize);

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
    number: i32,
    /// User data, as AWS gives it. The bytes can be other than text.
    base64: []const u8,
    /// All tags but those that AWS or castor sets.
    tags: Tags,
    /// The ID of another resource, or the ARN of an instance profile.
    id: []const u8,
    /// The IDs of all resources in a list, such as the security groups of an instance.
    ids: []const []const u8,
    /// All rules of one direction.
    security_group_rules: []const SecurityGroupRule,
    /// AWS has no value.
    none,
};

/// A rule of a security group, as AWS has it.
pub const SecurityGroupRule = struct {
    id: []const u8,
    is_egress: bool,
    ip_protocol: []const u8,
    /// AWS gives -1, or nothing, for all ports.
    from_port: ?i32,
    to_port: ?i32,
    peer: Peer,
    /// Empty when the rule has none.
    description: []const u8,

    /// Where the traffic comes from or goes to: a block, or the ID of something with blocks. The names are those of a rule in
    /// CloudFormation, but for the ID of the group, which has another name in each direction there.
    pub const Peer = union(enum) {
        cidr_ip: []const u8,
        cidr_ipv6: []const u8,
        prefix_list_id: []const u8,
        security_group_id: []const u8,

        pub fn text(peer: Peer) []const u8 {
            return switch (peer) {
                inline else => |value| value,
            };
        }
    };
};

pub const Change = enum {
    in_place,
    /// AWS changes the field of an instance only while the instance is stopped.
    while_stopped,
    /// AWS cannot change the field to the declared value. Only a new resource can have it.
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
    ids: std.ArrayList([]const u8),
    security_group_rules: std.ArrayList(SecurityGroupRule),
    texts: std.ArrayList(u8),
    /// Holds one page of a list, or another answer that can be large. It stays valid while `resource_answer` changes.
    page_answer: []u8,
    /// Holds the answer about one resource.
    resource_answer: []u8,

    /// The number of resources with each outcome.
    pub fn count_outcomes(comparison: *const Comparison) Counts {
        var counts: Counts = .initFill(0);
        for (comparison.states.items) |state| counts.getPtr(state.outcome()).* += 1;
        return counts;
    }

    pub const SameName = struct {
        /// The position of the resource in the `ResourceList`.
        index: usize,
        ids: [2][]const u8,
    };

    pub const Error = error{
        /// One region has two resources of the same type with the name of a declared one, and castor cannot tell which one is meant.
        SameNameTwice,
        /// A list takes more pages than `limits.answer_pages_max`.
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
        var ids: std.ArrayList([]const u8) = try .initCapacity(gpa, limits.different_ids_max);
        errdefer ids.deinit(gpa);
        var security_group_rules: std.ArrayList(SecurityGroupRule) = try .initCapacity(gpa, limits.different_security_group_rules_max);
        errdefer security_group_rules.deinit(gpa);
        var texts: std.ArrayList(u8) = try .initCapacity(gpa, limits.comparison_text_bytes_max);
        errdefer texts.deinit(gpa);
        const page_answer = try gpa.alloc(u8, limits.page_answer_bytes);
        errdefer gpa.free(page_answer);
        return .{
            .states = states,
            .undeclared = undeclared,
            .differences = differences,
            .tags = tags,
            .ids = ids,
            .security_group_rules = security_group_rules,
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
        comparison.ids.deinit(gpa);
        comparison.security_group_rules.deinit(gpa);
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
        try security_group_comparison.compare(reader);
        try ec2_instance_comparison.compare(reader);
        try network_interface_comparison.compare(reader);
        try eip_comparison.compare(reader);
        try volume_comparison.compare(reader);
        try route_comparison.compare(reader);
    }

    /// Copies a text out of an answer.
    pub fn copy(comparison: *Comparison, text: []const u8) error{TooManyResults}![]const u8 {
        const start = comparison.texts.items.len;
        comparison.texts.appendSliceBounded(text) catch return error.TooManyResults;
        return comparison.texts.items[start..];
    }

    /// Starts the list of the differences of one resource.
    pub fn new_differences(comparison: *Comparison) Differences {
        return .{ .comparison = comparison, .start = comparison.differences.items.len };
    }

    /// Starts a list with the differences that a resource already has, to add more.
    pub fn continue_differences(comparison: *Comparison, found: State.Found) error{TooManyResults}!Differences {
        const differences = comparison.new_differences();
        comparison.differences.appendSliceBounded(found.differences) catch return error.TooManyResults;
        return differences;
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
        /// - `Describe`: the request that lists the resources, such as `ec2.DescribeVpcs`. It takes filters.
        /// - `list` and `id`: the names of the field of the output with the resources, and of their field with the ID.
        /// - `groups`, if the output has the resources in groups: the name of the field with the groups. Each group has `list`.
        /// - `tags`, if the name of the field with the tags is another one than `tags`.
        /// - `failed_state`, if AWS has one: the state of a resource that AWS could not make, or that it lost.
        /// - `fn compare(reader, differences: Differences, declared, actual) !void`: compares the fields but `tags`, which the
        ///   caller compares together with the tag `Name`. It can send requests of its own, with `resource_answer`. It compares
        ///   `name` only when AWS has it outside the tags too.
        /// - `fn compare_parts(reader, index: usize, actual) !void`, if the answer also has resources of other types that belong
        ///   to this one. `index` is the position of this one in the `ResourceList`.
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

        /// Asks for each page of a list, and gives it to `context.take(output)`. Some lists of AWS have no pages.
        pub fn each_page(reader: Self, region: Handle(Region), operation: anytype, context: anytype) !void {
            return read_pages(reader, region, operation, context);
        }

        /// The one resource of type `Part` whose field `parent` has the resource at `index`, or null when the files declare none.
        pub fn part_of(reader: Self, comptime Part: type, index: usize) ?struct { declared: Part, state: *State } {
            for (reader.resources.entries.items, reader.comparison.states.items) |*entry, *state| {
                const declared = entry.as(Part) orelse continue;
                if (@field(declared, Part.parent).index == index) return .{ .declared = declared, .state = state };
            }
            return null;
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

fn read_pages(reader: anytype, region: Handle(Region), operation: anytype, context: anytype) !void {
    if (!@hasField(@TypeOf(operation), "max_results")) return context.take(try reader.call(region, operation, reader.comparison.page_answer));
    var request = operation;
    request.max_results = limits.page_resources_max;
    for (0..limits.answer_pages_max) |_| {
        const output = try reader.call(region, request, reader.comparison.page_answer);
        try context.take(output);
        const token = output.next_token orelse return;
        // Some operations end the last page with an empty token.
        if (token.len == 0) return;
        // The next page replaces this one in memory.
        request.next_token = try reader.comparison.copy(token);
    }
    return error.TooManyPages;
}

fn compare_region(reader: anytype, comptime Kind: type, region: Handle(Region)) !void {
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
    var request: Kind.Describe = .{};
    // AWS names this parameter in the singular for NAT gateways.
    const parameter = comptime if (@hasField(Kind.Describe, "filters")) "filters" else "filter";
    @field(request, parameter) = &.{.{ .name = "tag-key", .values = &.{scope.castor_name_tag} }};
    try reader.each_page(region, request, Page{ .reader = reader, .region = region });
}

fn compare_one(reader: anytype, comptime Kind: type, region: Handle(Region), actual: anytype) !void {
    const comparison = reader.comparison;
    if (is_gone(Kind, actual)) return;
    const id = try comparison.copy(@field(actual, Kind.id));
    const tags = @field(actual, if (@hasDecl(Kind, "tags")) Kind.tags else "tags");
    const name = find_tag(tags, scope.castor_name_tag) orelse return error.IncompleteAnswer;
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
    try differences.check_tags(declared.name, declared.tags, tags);
    state.* = .{ .found = .{ .id = id, .differences = differences.all() } };
    if (@hasDecl(Kind, "compare_parts")) try Kind.compare_parts(reader, index, actual);
}

/// Whether AWS has removed an attachment that has this state, or is about to.
pub fn is_detached(state: []const u8) bool {
    return std.mem.eql(u8, state, "detaching") or std.mem.eql(u8, state, "detached");
}

/// Whether the resource failed, or AWS has deleted it, or will do so soon. AWS lists some resources for an hour after that.
fn is_gone(comptime Kind: type, actual: anytype) bool {
    if (!@hasField(@TypeOf(actual), "state")) return false;
    const state = if (@TypeOf(actual.state) == []const u8) actual.state else actual.state.name;
    if (@hasDecl(Kind, "failed_state") and std.mem.eql(u8, state, Kind.failed_state)) return true;
    for ([_][]const u8{ "deleting", "deleted", "shutting-down", "terminated" }) |gone| {
        if (std.mem.eql(u8, state, gone)) return true;
    }
    return false;
}

fn find_declared(reader: anytype, comptime Declared: type, region: Handle(Region), name: []const u8) ?usize {
    for (reader.resources.entries.items, 0..) |entry, index| {
        const declared = entry.as(Declared) orelse continue;
        if (resource_list.is_equal(declared.name, name, Declared.key.ignores_case) and reader.region_of(declared).index == region.index) return index;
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

    pub fn check_number(differences: Differences, field: []const u8, declared: u32, actual: ?i32, change: Change) Comparison.Error!void {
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

    pub fn add(differences: Differences, field: []const u8, actual: Value, change: Change) error{TooManyResults}!void {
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
