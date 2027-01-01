//! Reads the data sources of the files between their two runs. It keeps only the values that `Answer` has, and drops the
//! rest of each answer of AWS.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("aws");
const checks = @import("checks.zig");
const comparison = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const data_source = @import("data_source.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network_comparison = @import("network_comparison.zig");
const resource_list = @import("../resource_list.zig");
const resource_reader = @import("resource_reader.zig");
const security_group_comparison = @import("security_group_comparison.zig");
const tagged_comparison = @import("tagged_comparison.zig");

const Allocator = std.mem.Allocator;
const Answer = data_source.Answer;
const DataSource = data_source.DataSource;
const ec2 = aws.ec2;
const Handle = alondra.Handle;
const Ipv4Block = @import("../ipv4_block.zig").Ipv4Block;
const Region = location.Region;
const ResourceList = resource_list.ResourceList;
const Selector = resource_reader.Selector;

/// Why castor cannot use a data source.
pub const Problem = struct {
    /// The position in the list of data sources.
    data_source: usize,
    reason: Reason,

    pub const Reason = union(enum) {
        no_match,
        /// The number of resources that match. `matches_of` has the first IDs.
        several_matches: usize,
        other_value: OtherValue,
        /// The action that the policy of the account must allow, such as `ec2:DescribeVpcs`.
        no_permission: []const u8,
        /// The name of the resource that the files declare and AWS has here.
        declared: []const u8,
        /// AWS does not show the VPC of the subnet or of the security group.
        no_vpc: []const u8,
    };

    /// A value in the file that is another one at AWS.
    pub const OtherValue = struct {
        /// The name of the parameter.
        field: []const u8,
        declared: []const u8,
        actual: []const u8,
    };
};

const Match = struct { data_source: usize, id: []const u8 };

pub const DataSourceReader = struct {
    /// What AWS has for each data source, at its position in the list. The second run of the files takes them.
    answers: std.ArrayList(Answer),
    /// Empty when the second run can use the answers.
    problems: std.ArrayList(Problem),
    /// The number of matches of each data source.
    counts: std.ArrayList(usize),
    /// The first `limits.shown_matches_max` matches of each data source.
    matches: std.ArrayList(Match),
    /// The IPv4 blocks of the VPCs.
    blocks: std.ArrayList([]const u8),
    texts: std.ArrayList(u8),
    /// Holds one page of an answer.
    page_answer: []u8,

    pub const Error = error{
        /// The answers exceed a limit of limits.zig.
        TooManyResults,
        /// AWS left out a value that it always gives.
        IncompleteAnswer,
    };

    pub fn init(gpa: Allocator) Allocator.Error!DataSourceReader {
        var answers: std.ArrayList(Answer) = try .initCapacity(gpa, limits.data_sources_max);
        errdefer answers.deinit(gpa);
        var problems: std.ArrayList(Problem) = try .initCapacity(gpa, limits.data_source_problems_max);
        errdefer problems.deinit(gpa);
        var counts: std.ArrayList(usize) = try .initCapacity(gpa, limits.data_sources_max);
        errdefer counts.deinit(gpa);
        var matches: std.ArrayList(Match) = try .initCapacity(gpa, limits.data_sources_max * limits.shown_matches_max);
        errdefer matches.deinit(gpa);
        var blocks: std.ArrayList([]const u8) = try .initCapacity(gpa, limits.data_source_blocks_max);
        errdefer blocks.deinit(gpa);
        var texts: std.ArrayList(u8) = try .initCapacity(gpa, limits.data_source_text_bytes_max);
        errdefer texts.deinit(gpa);
        return .{ .answers = answers, .problems = problems, .counts = counts, .matches = matches, .blocks = blocks, .texts = texts, .page_answer = try gpa.alloc(u8, limits.page_answer_bytes) };
    }

    pub fn deinit(reader: *DataSourceReader, gpa: Allocator) void {
        reader.answers.deinit(gpa);
        reader.problems.deinit(gpa);
        reader.counts.deinit(gpa);
        reader.matches.deinit(gpa);
        reader.blocks.deinit(gpa);
        reader.texts.deinit(gpa);
        // A service can repeat a credential in its answer.
        std.crypto.secureZero(u8, reader.page_answer);
        gpa.free(reader.page_answer);
        reader.* = undefined;
    }

    /// Forgets the answers, so that `read` can run again.
    pub fn clear(reader: *DataSourceReader) void {
        inline for (.{ "answers", "problems", "counts", "matches", "blocks", "texts" }) |name| @field(reader, name).clearRetainingCapacity();
    }

    /// Asks AWS for the data sources of the first run, and fills `answers` or `problems`. Call it once, or `clear` before it. `client` is one that
    /// `Comparison.run` takes. When it has a field `service_error` with a `code`, a missing permission is a problem of the
    /// data sources, and not an error.
    pub fn read(reader: *DataSourceReader, resources: *const ResourceList, client: anytype) !void {
        const count = resources.providers.aws.data_sources.items.len;
        for (resources.providers.aws.data_sources.items) |*source| reader.answers.appendAssumeCapacity(.{ .type = source.known, .region = source.region, .id = "" });
        reader.counts.appendNTimesAssumeCapacity(0, count);
        const source: Source(@TypeOf(client)) = .{ .reader = reader, .resources = resources, .client = client };
        try read_named(source);
        try read_unnamed_vpcs(source);
        try read_dns(source);
        try reader.name_adopted(resources);
        try reader.find_problems(resources);
        std.mem.sort(Problem, reader.problems.items, {}, comes_first);
    }

    /// Gives each resource that the files adopt the name that they declare it with. It has no tag of castor before the first
    /// apply, and the second run must see that it is the declared one.
    fn name_adopted(reader: *DataSourceReader, resources: *const ResourceList) !void {
        for (resources.adoptions.items) |adoption| {
            for (reader.answers.items) |*answer| {
                if (!std.mem.eql(u8, answer.id, adoption.id)) continue;
                switch (resources.entries.items[adoption.index].resource) {
                    inline else => |declared| if (@hasField(@TypeOf(declared), "name")) {
                        answer.castor_name = try reader.copy(declared.name);
                    },
                }
            }
        }
    }

    fn comes_first(_: void, a: Problem, b: Problem) bool {
        return a.data_source < b.data_source;
    }

    /// The IDs of the resources that match a data source, up to `limits.shown_matches_max`.
    pub fn matches_of(reader: *const DataSourceReader, position: usize, ids: *[limits.shown_matches_max][]const u8) []const []const u8 {
        var len: usize = 0;
        for (reader.matches.items) |match| {
            if (match.data_source != position) continue;
            ids[len] = match.id;
            len += 1;
        }
        return ids[0..len];
    }

    fn copy(reader: *DataSourceReader, text: []const u8) error{TooManyResults}![]const u8 {
        const start = reader.texts.items.len;
        reader.texts.appendSliceBounded(text) catch return error.TooManyResults;
        return reader.texts.items[start..];
    }

    fn copy_optional(reader: *DataSourceReader, text: ?[]const u8) error{TooManyResults}!?[]const u8 {
        return try reader.copy(text orelse return null);
    }

    fn add_problem(reader: *DataSourceReader, position: usize, reason: Problem.Reason) error{TooManyResults}!void {
        reader.problems.appendBounded(.{ .data_source = position, .reason = reason }) catch return error.TooManyResults;
    }

    fn has_problem(reader: *const DataSourceReader, position: usize) bool {
        for (reader.problems.items) |problem| {
            if (problem.data_source == position) return true;
        }
        return false;
    }

    fn find_problems(reader: *DataSourceReader, resources: *const ResourceList) !void {
        for (resources.providers.aws.data_sources.items, 0..) |*source, position| {
            if (reader.has_problem(position)) continue;
            switch (source.selector) {
                .vpc_of => |user| try reader.check_unnamed_vpc(position, user),
                .id, .tags => try reader.check_named(resources, source, position),
            }
        }
    }

    /// Checks the VPC of the subnet or the security group at `user`. When castor did not find that one, it did not ask for the
    /// VPC.
    fn check_unnamed_vpc(reader: *DataSourceReader, position: usize, user: usize) !void {
        if (reader.counts.items[position] > 0 or reader.counts.items[user] != 1 or reader.has_problem(user)) return;
        try reader.add_problem(user, .{ .no_vpc = reader.answers.items[user].vpc_id.? });
    }

    fn check_named(reader: *DataSourceReader, resources: *const ResourceList, source: *const DataSource, position: usize) !void {
        const count = reader.counts.items[position];
        if (count != 1) return reader.add_problem(position, if (count == 0) .no_match else .{ .several_matches = count });
        const answer = &reader.answers.items[position];
        if (find_declared(resources, source, answer)) |name| try reader.add_problem(position, .{ .declared = name });
        try reader.check_values(resources, source, position, answer);
    }

    /// Compares what the file says with what AWS has.
    fn check_values(reader: *DataSourceReader, resources: *const ResourceList, source: *const DataSource, position: usize, answer: *const Answer) !void {
        switch (source.known) {
            inline else => |known| {
                inline for (.{ "cidr_block", "availability_zone" }) |field| {
                    if (@hasField(@TypeOf(known), field)) try reader.check_value(position, field, @field(known, field), @field(answer, field));
                }
                if (@hasField(@TypeOf(known), "vpc")) {
                    const vpc = data_source.position_of(known.vpc).?;
                    const is_from_file = resources.providers.aws.data_sources.items[vpc].selector != .vpc_of;
                    if (is_from_file and reader.counts.items[vpc] == 1) try reader.check_value(position, "vpc", reader.answers.items[vpc].id, answer.vpc_id);
                }
            },
        }
    }

    fn check_value(reader: *DataSourceReader, position: usize, field: []const u8, declared: ?[]const u8, actual: ?[]const u8) !void {
        const expected = declared orelse return;
        // A subnet can have only IPv6.
        const found = actual orelse if (std.mem.eql(u8, field, "cidr_block")) "no IPv4 block" else return error.IncompleteAnswer;
        if (std.mem.eql(u8, expected, found)) return;
        try reader.add_problem(position, .{ .other_value = .{ .field = field, .declared = expected, .actual = found } });
    }
};

/// The name of the declared resource that AWS has for a data source. castor cannot both manage a resource and only read it.
fn find_declared(resources: *const ResourceList, source: *const DataSource, answer: *const Answer) ?[]const u8 {
    switch (source.known) {
        inline else => |_, tag| {
            const Type = @FieldType(resource_list.Resource, "aws." ++ @tagName(tag));
            const index = data_source.find_declared(Type, resources, source.region, answer) orelse return null;
            return resources.entries.items[index].as(Type).?.name;
        },
    }
}

/// Sends the requests, as resource_reader.zig needs it.
fn Source(comptime Client: type) type {
    return struct {
        reader: *DataSourceReader,
        resources: *const ResourceList,
        client: Client,

        const Self = @This();

        pub fn call(source: Self, region: Handle(Region), operation: anytype, answer: []u8) !@TypeOf(operation).Output {
            const named = source.resources.get(region);
            return source.client.call(source.resources.get(named.account), named.name, operation, answer);
        }

        pub fn page_memory(source: Self) []u8 {
            return source.reader.page_answer;
        }

        pub fn keep(source: Self, text: []const u8) error{TooManyResults}![]const u8 {
            return source.reader.copy(text);
        }
    };
}

/// Reads what the files name, one type and one region after the other.
fn read_named(source: anytype) !void {
    for (0..source.resources.providers.aws.regions.items.len) |index| {
        const region: Handle(Region) = .{ .index = @intCast(index) };
        try read_group(source, .vpc, network_comparison.Vpc, region, false);
        try read_group(source, .subnet, network_comparison.Subnet, region, false);
        try read_group(source, .security_group, security_group_comparison.SecurityGroup, region, false);
    }
}

/// Reads the VPCs of the subnets and the security groups. castor knows their IDs only now.
fn read_unnamed_vpcs(source: anytype) !void {
    for (0..source.resources.providers.aws.regions.items.len) |index| {
        try read_group(source, .vpc, network_comparison.Vpc, .{ .index = @intCast(index) }, true);
    }
}

fn read_group(source: anytype, comptime tag: std.meta.Tag(data_source.Known), comptime Kind: type, region: Handle(Region), is_unnamed: bool) !void {
    var selectors: [limits.data_sources_max]Selector = undefined;
    var positions: [limits.data_sources_max]usize = undefined;
    var len: usize = 0;
    for (source.resources.providers.aws.data_sources.items, 0..) |*wanted, position| {
        if (wanted.known != tag or wanted.region.index != region.index or (wanted.selector == .vpc_of) != is_unnamed) continue;
        selectors[len] = selector_of(source, wanted) orelse continue;
        positions[len] = position;
        len += 1;
    }
    if (len == 0) return;
    const matches: Matches(Kind) = .{ .reader = source.reader, .resources = source.resources, .positions = positions[0..len] };
    resource_reader.read(source, Kind, region, selectors[0..len], matches) catch |err| {
        if (err != error.ServiceError or !lacks_permission(source.client)) return err;
        for (positions[0..len]) |position| try refuse_permission(source, position, action_of(Kind.Describe));
    };
}

/// Null for the VPC of a subnet that castor did not find.
fn selector_of(source: anytype, wanted: *const DataSource) ?Selector {
    return switch (wanted.selector) {
        .id => |id| .{ .id = id },
        .tags => |tags| .{ .tags = tags },
        .vpc_of => |user| if (source.reader.counts.items[user] == 1) .{ .id = source.reader.answers.items[user].vpc_id.? } else null,
    };
}

/// The file has no line for the VPC of a subnet, so the problem belongs to the subnet.
fn refuse_permission(source: anytype, position: usize, action: []const u8) !void {
    const selector = source.resources.providers.aws.data_sources.items[position].selector;
    const named = if (selector == .vpc_of) selector.vpc_of else position;
    if (!source.reader.has_problem(named)) try source.reader.add_problem(named, .{ .no_permission = action });
}

/// Reads the attributes for DNS of each VPC for which a check needs them. AWS gives one attribute in an answer.
fn read_dns(source: anytype) !void {
    for (source.resources.unchecked.items) |unchecked| {
        if (!std.mem.startsWith(u8, unchecked.needs, "enable_dns_")) continue;
        const answer = &source.reader.answers.items[unchecked.data_source];
        if (source.reader.counts.items[unchecked.data_source] != 1 or answer.enable_dns_support != null) continue;
        read_attributes(source, unchecked.data_source, answer) catch |err| {
            if (err != error.ServiceError or !lacks_permission(source.client)) return err;
            try refuse_permission(source, unchecked.data_source, action_of(ec2.DescribeVpcAttribute));
        };
    }
}

fn read_attributes(source: anytype, position: usize, answer: *Answer) !void {
    const region = source.resources.providers.aws.data_sources.items[position].region;
    const support = try source.call(region, ec2.DescribeVpcAttribute{ .vpc_id = answer.id, .attribute = .enableDnsSupport }, source.page_memory());
    const has_support = (support.enable_dns_support orelse return error.IncompleteAnswer).value orelse return error.IncompleteAnswer;
    const hostnames = try source.call(region, ec2.DescribeVpcAttribute{ .vpc_id = answer.id, .attribute = .enableDnsHostnames }, source.page_memory());
    const has_hostnames = (hostnames.enable_dns_hostnames orelse return error.IncompleteAnswer).value orelse return error.IncompleteAnswer;
    // The checks of the second run ask the first data source with this ID.
    for (source.reader.answers.items) |*other| {
        if (!std.mem.eql(u8, other.id, answer.id)) continue;
        other.enable_dns_support = has_support;
        other.enable_dns_hostnames = has_hostnames;
    }
}

/// `ec2:DescribeVpcs`, for the type of the request.
fn action_of(comptime Operation: type) []const u8 {
    const name = @typeName(Operation);
    const start = comptime std.mem.findScalarLast(u8, name, '.').? + 1;
    return "ec2:" ++ name[start..];
}

fn lacks_permission(client: anytype) bool {
    if (!@hasField(@typeInfo(@TypeOf(client)).pointer.child, "service_error")) return false;
    // EC2 has the first code, and other services have the others.
    for ([_][]const u8{ "UnauthorizedOperation", "AccessDenied", "AccessDeniedException" }) |code| {
        if (std.mem.eql(u8, client.service_error.code, code)) return true;
    }
    return false;
}

/// Keeps the resources that the selectors of one type and region match.
fn Matches(comptime Kind: type) type {
    return struct {
        reader: *DataSourceReader,
        resources: *const ResourceList,
        /// The position of the data source of each selector.
        positions: []const usize,

        pub fn take(matches: @This(), match: anytype) !void {
            const reader = matches.reader;
            const position = matches.positions[match.selector];
            const id = try reader.copy(@field(match.actual, Kind.id));
            reader.counts.items[position] += 1;
            const count = reader.counts.items[position];
            if (count <= limits.shown_matches_max) reader.matches.appendAssumeCapacity(.{ .data_source = position, .id = id });
            if (count != 1) return;
            const answer = &reader.answers.items[position];
            answer.* = try answer_of(reader, answer.*, match.actual, id);
            answer.castor_name = try reader.copy_optional(tagged_comparison.name_in_project(matches.resources, Kind, match.actual));
        }
    };
}

/// Fills the answer for one data source. castor uses its values without another check, so a value of a wrong form is an
/// error here.
fn answer_of(reader: *DataSourceReader, empty: Answer, actual: anytype, id: []const u8) !Answer {
    var answer = empty;
    answer.id = try check_id(id, switch (empty.type) {
        .vpc => "vpc-",
        .subnet => "subnet-",
        .security_group => "sg-",
    });
    inline for (.{ "owner_id", "cidr_block", "availability_zone" }) |field| {
        if (@hasField(@TypeOf(actual), field)) @field(answer, field) = try reader.copy_optional(@field(actual, field));
    }
    // The answer has an empty element for a subnet without an IPv4 block.
    if (answer.cidr_block) |block| if (block.len == 0) {
        answer.cidr_block = null;
    };
    if (answer.cidr_block) |block| try check_block(block);
    // A VPC has its own ID in this field.
    if (@hasField(@TypeOf(actual), "cidr_block_association_set")) try add_blocks(reader, actual, &answer) else answer.vpc_id = try reader.copy(try check_id(actual.vpc_id orelse return error.IncompleteAnswer, "vpc-"));
    return answer;
}

fn check_id(text: []const u8, prefix: []const u8) error{IncompleteAnswer}![]const u8 {
    return if (checks.is_id(text, prefix)) text else error.IncompleteAnswer;
}

fn check_block(text: []const u8) error{IncompleteAnswer}!void {
    _ = Ipv4Block.parse(text) catch return error.IncompleteAnswer;
}

/// Adds the first block of a VPC, and then the others that it has.
fn add_blocks(reader: *DataSourceReader, vpc: anytype, answer: *Answer) !void {
    const first = answer.cidr_block orelse return error.IncompleteAnswer;
    if (answer.owner_id == null) return error.IncompleteAnswer;
    const start = reader.blocks.items.len;
    reader.blocks.appendBounded(first) catch return error.TooManyResults;
    for (vpc.cidr_block_association_set) |association| {
        const block = association.cidr_block orelse continue;
        if (!resource_state.is_in_use(association.cidr_block_state) or std.mem.eql(u8, block, first)) continue;
        try check_block(block);
        reader.blocks.appendBounded(try reader.copy(block)) catch return error.TooManyResults;
    }
    answer.cidr_blocks = reader.blocks.items[start..];
    answer.ipv6 = try ipv6_of(vpc);
}

fn ipv6_of(vpc: anytype) error{IncompleteAnswer}!data_source.Ipv6Blocks {
    var blocks: data_source.Ipv6Blocks = .none;
    for (vpc.ipv6_cidr_block_association_set) |association| {
        if (!resource_state.is_in_use(association.ipv6_cidr_block_state)) continue;
        const block = association.ipv6_cidr_block orelse return error.IncompleteAnswer;
        blocks = if (blocks == .none and std.mem.endsWith(u8, block, "/56")) .one_56 else .other;
    }
    return blocks;
}
