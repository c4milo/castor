//! Finds the networks of an account for `castor adopt`, and puts them in a draft. It only reads.
//!
//! network_adoption.zig, route_adoption.zig and security_group_adoption.zig say what the draft gets of each type.
const std = @import("std");
const aws = @import("aws");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const comparison_module = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const dique = @import("dique");
const draft_module = @import("../../adopt/draft.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network_adoption = @import("network_adoption.zig");
const resource_list = @import("../resource_list.zig");
const resource_reader = @import("resource_reader.zig");
const tagged_comparison = @import("tagged_comparison.zig");
const route_adoption = @import("route_adoption.zig");
const scope = @import("../scope.zig");
const security_group_adoption = @import("security_group_adoption.zig");

const Allocator = std.mem.Allocator;
const Comparison = comparison_module.Comparison;
const Draft = draft_module.Draft;
const Resource = draft_module.Resource;
const Selector = resource_reader.Selector;
const Tag = draft_module.Tag;

/// What to look for. At most one of `vpc_ids`, `ids` and `tags` has something. Without all three, castor takes each resource.
pub const Options = struct {
    /// Empty for each region that the account has enabled. castor must know each one.
    regions: []const []const u8 = &.{},
    /// The region that says which ones the account has enabled. castor asks it only without `regions`.
    first_region: []const u8 = "us-east-1",
    /// The VPCs, with what is in them. No ID is there twice, and `is_adoptable_id` takes each.
    vpc_ids: []const []const u8 = &.{},
    /// As `vpc_ids`, for single resources.
    ids: []const []const u8 = &.{},
    /// A resource must have each of these tags.
    tags: scope.Tags = scope.no_tags,

    fn names_resources(options: Options) bool {
        return options.vpc_ids.len > 0 or options.ids.len > 0;
    }

    /// Whether the person asked for the resource with this ID.
    pub fn names_id(options: Options, id: []const u8) bool {
        for ([_][]const []const u8{ options.vpc_ids, options.ids }) |ids| {
            for (ids) |named| {
                if (std.mem.eql(u8, named, id)) return true;
            }
        }
        return false;
    }
};

/// The types with an ID, in the order of the requests. The one of elastic IPs needs the NAT gateways.
const types = .{
    network_adoption.Vpc,
    network_adoption.Subnet,
    network_adoption.InternetGateway,
    network_adoption.EgressOnlyInternetGateway,
    route_adoption.NatGateway,
    network_adoption.Eip,
    route_adoption.RouteTable,
    security_group_adoption.SecurityGroup,
};

/// The functions that a draft can have, in the order of the code. Each one comes after those that it names.
const functions = [_][]const u8{
    "aws.vpc",
    "aws.vpc_cidr_block",
    "aws.subnet",
    "aws.internet_gateway",
    "aws.vpc_gateway_attachment",
    "aws.egress_only_internet_gateway",
    "aws.eip",
    "aws.nat_gateway",
    "aws.route_table",
    "aws.route",
    "aws.subnet_route_table_association",
    "aws.security_group",
};

/// The types that can be in a VPC, or that connect one, and that castor can declare but does not look for yet.
pub const not_searched = [_][]const u8{
    "aws.network_acl",
    "aws.dhcp_options",
    "aws.flow_log",
    "aws.vpc_peering_connection",
    "aws.transit_gateway",
    "aws.transit_gateway_attachment",
    "aws.transit_gateway_route_table",
    "aws.customer_gateway",
    "aws.vpn_gateway",
    "aws.vpn_connection",
    "aws.vpc_endpoint",
    "aws.vpc_endpoint_service",
    "aws.prefix_list",
    "aws.instance",
    "aws.network_interface",
    "aws.volume",
    "aws.load_balancer",
    "aws.target_group",
    "aws.auto_scaling_group",
    "aws.launch_template",
    "aws.db_subnet_group",
    "aws.db_instance",
};

/// The functions that change what they name.
const changing_functions = [_][]const u8{ "aws.vpc_cidr_block", "aws.vpc_gateway_attachment", "aws.subnet_route_table_association" };

fn changes_references(comptime function: []const u8) bool {
    for (changing_functions) |changing| {
        if (std.mem.eql(u8, changing, function)) return true;
    }
    return false;
}

fn rank_of(comptime function: []const u8) u8 {
    for (functions, 0..) |known, rank| {
        if (std.mem.eql(u8, known, function)) return rank;
    }
    @compileError(function ++ " has no place in the code");
}

/// Whether castor can adopt a resource with this ID.
pub fn is_adoptable_id(id: []const u8) bool {
    inline for (types) |Type| {
        if (is_id_of(Type.Kind.Declared, id)) return true;
    }
    return false;
}

/// The function of the data source that finds the resource with this ID, such as `aws.data.vpc`. Null when no data source finds
/// its type.
pub fn data_source_of(id: []const u8) ?[]const u8 {
    inline for (@typeInfo(@TypeOf(data_source.functions)).@"struct".fields) |field| {
        if (is_id_of(@FieldType(resource_list.Resource, "aws." ++ field.name), id)) return "aws.data." ++ field.name;
    }
    return null;
}

pub const is_account_id = location.is_account_id;

/// Whether `aws.account` takes this name.
pub fn is_account_name(name: []const u8) bool {
    const count = dique.text.count_characters(name) orelse return false;
    return count > 0 and count <= limits.tag_value_characters_max;
}

/// Whether castor knows a region with this name.
pub fn is_region(name: []const u8) bool {
    return aws.region.find(name) != null;
}

pub fn is_vpc_id(id: []const u8) bool {
    return is_id_of(network_adoption.Vpc.Kind.Declared, id);
}

fn is_id_of(comptime Declared: type, id: []const u8) bool {
    return Declared.id_rule.format.is_valid(id);
}

/// The memory of a run, besides that of the draft.
pub const Memory = struct {
    selectors: std.ArrayList(Selector) = .empty,
    /// The resource of each element on a page, or null for one that the draft does not have.
    page: std.ArrayList(?u32) = .empty,

    pub fn init(gpa: Allocator) Allocator.Error!Memory {
        var memory: Memory = .{};
        errdefer memory.deinit(gpa);
        try memory.selectors.ensureTotalCapacityPrecise(gpa, limits.resources_max);
        try memory.page.ensureTotalCapacityPrecise(gpa, limits.resources_max);
        return memory;
    }

    pub fn deinit(memory: *Memory, gpa: Allocator) void {
        memory.selectors.deinit(gpa);
        memory.page.deinit(gpa);
        memory.* = undefined;
    }
};

/// Fills an empty draft. `comparison` only lends its memory for the answers and for the rules.
///
/// `client` is one that `Comparison.run` takes, and gets `account`. It also has:
///
/// - `service_error`: the last error of a service, with a field `code`.
/// - `fn find_unknown(client, list: []const u8, known: []const KnownElement, context) !void`: calls `unknown_elements.find` of
///   the module `aws` with the body of the last answer.
/// - `fn region_refusal(client) ?[]const u8`, if it gives `error.ConnectionFailed`: what AWS answered when only that region refused
///   the credentials, or null.
pub fn read(draft: *Draft, memory: *Memory, comparison: *Comparison, client: anytype, account: location.Account, options: Options) !void {
    var reader: Reader(@TypeOf(client)) = .{ .draft = draft, .memory = memory, .comparison = comparison, .client = client, .account = account, .options = options, .region = 0 };
    try find_regions(reader);
    var searched: usize = 0;
    var last_error: anyerror = error.ServiceError;
    for (draft.regions.items, 0..) |*region, index| {
        if (region.refusal != null) continue;
        const start = draft.resources.items.len;
        reader.region = @intCast(index);
        read_region(reader) catch |err| {
            const refusal = refusal_by_region(client, err) orelse return err;
            if (options.regions.len > 0) return err;
            draft.drop_from(start);
            region.refusal = try draft.print("AWS answered with {s}", .{refusal});
            last_error = err;
            continue;
        };
        searched += 1;
    }
    if (searched == 0) return last_error;
}

/// What AWS answered when it refused one region and not the whole account, or null for any other error.
fn refusal_by_region(client: anytype, err: anyerror) ?[]const u8 {
    if (err == error.ConnectionFailed) return if (comptime std.meta.hasMethod(@TypeOf(client), "region_refusal")) client.region_refusal() else null;
    return if (err == error.ServiceError and is_refusal(client.service_error.code)) client.service_error.code else null;
}

/// Whether the code says that the person has no access to a region, as a policy of an organization can say.
fn is_refusal(code: []const u8) bool {
    for ([_][]const u8{ "UnauthorizedOperation", "AuthFailure", "AccessDenied", "AccessDeniedException", "OptInRequired" }) |refusal| {
        if (std.mem.eql(u8, code, refusal)) return true;
    }
    return false;
}

fn Reader(comptime Client: type) type {
    return struct {
        draft: *Draft,
        memory: *Memory,
        comparison: *Comparison,
        client: Client,
        account: location.Account,
        options: Options,
        /// The position in `Draft.regions`.
        region: u32,

        const Self = @This();

        pub fn region_name(reader: Self) []const u8 {
            return reader.draft.regions.items[reader.region].name;
        }

        pub fn call(reader: Self, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
            return reader.client.call(reader.account, region, operation, answer);
        }

        /// The memory for one page, as resource_reader.zig needs it.
        pub fn page_memory(reader: Self) []u8 {
            return reader.comparison.page_answer;
        }

        pub fn keep(reader: Self, text: []const u8) ![]const u8 {
            return reader.draft.copy(text);
        }

        pub fn each_page(reader: Self, operation: anytype, context: anytype) !void {
            return resource_reader.each_page(reader, reader.region_name(), operation, context);
        }

        /// Adds a resource without an ID of its own.
        pub fn add_part(reader: Self, comptime function: []const u8, id: []const u8) !*Resource {
            return reader.draft.add(.{ .function = function, .rank = comptime rank_of(function), .region = reader.region, .id = id, .changes_references = comptime changes_references(function) });
        }

        /// Reports each element of the last answer that `known` does not have. `resources` has the resource of each element of
        /// the list, and `prefix` comes before each name.
        pub fn report_unknown(reader: Self, comptime Output: type, comptime field: []const u8, known: []const aws.unknown_elements.KnownElement, resources: []const ?u32, prefix: []const u8) !void {
            const list = comptime @field(Output.xml_fields, field).name.?;
            try reader.client.find_unknown(list, known, Unknown{ .draft = reader.draft, .resources = resources, .prefix = prefix });
        }
    };
}

fn find_regions(reader: anytype) !void {
    const regions = &reader.draft.regions;
    for (reader.options.regions) |name| regions.appendBounded(.{ .name = name }) catch return error.TooManyResults;
    if (regions.items.len == 0) {
        const output = try reader.call(reader.options.first_region, aws.ec2.DescribeRegions{}, reader.comparison.page_answer);
        for (output.regions) |region| {
            regions.appendBounded(.{ .name = try reader.draft.copy(region.region_name), .refusal = refusal_of(region.region_name, reader.options.first_region) }) catch return error.TooManyResults;
        }
    }
    std.mem.sort(draft_module.Region, regions.items, {}, is_region_before);
}

/// Why castor cannot search a region of the list, or null. An account is in one partition of AWS, but moto lists the regions of all.
fn refusal_of(name: []const u8, first_region: []const u8) ?[]const u8 {
    const region = aws.region.find(name) orelse return "castor does not know this region";
    const first = aws.region.find(first_region) orelse return null;
    return if (region.partition == first.partition) null else "it is in another partition of AWS than the account";
}

fn read_region(reader: anytype) !void {
    inline for (types) |Type| try read_type(reader, Type);
}

fn read_type(reader: anytype, comptime Type: type) !void {
    const start = reader.draft.resources.items.len;
    try select(reader, Type);
    if (reader.memory.selectors.items.len == 0) return;
    reader.memory.page.clearRetainingCapacity();
    try resource_reader.read(reader, Type.Kind, reader.region_name(), reader.memory.selectors.items, TypePage(@TypeOf(reader), Type){ .reader = reader });
    if (!@hasDecl(Type, "finish")) return;
    const end = reader.draft.resources.items.len;
    for (reader.draft.resources.items[start..end]) |*resource| {
        if (resource.needs_adopt and resource.left_out == null) try Type.finish(reader, resource);
    }
}

/// Fills the selectors for a type.
fn select(reader: anytype, comptime Type: type) !void {
    const selectors = &reader.memory.selectors;
    const options = reader.options;
    selectors.clearRetainingCapacity();
    if (options.tags.entries.len > 0) return selectors.appendAssumeCapacity(.{ .tags = options.tags });
    if (!options.names_resources()) return selectors.appendAssumeCapacity(.all);
    for (options.ids) |id| {
        if (is_id_of(Type.Kind.Declared, id)) selectors.appendAssumeCapacity(.{ .id = id });
    }
    if (options.vpc_ids.len == 0) return;
    if (@hasDecl(Type, "select_in_vpcs")) return Type.select_in_vpcs(reader);
    for (options.vpc_ids) |id| selectors.appendAssumeCapacity(if (Type == network_adoption.Vpc) .{ .id = id } else .{ .vpc = id });
}

/// Adds a resource with its name and its tags.
fn add_tagged(reader: anytype, comptime Type: type, actual: anytype) !*Resource {
    const Kind = Type.Kind;
    const resource = try reader.add_part(comptime resource_list.function_of(Kind.Declared), @field(actual, Kind.id));
    const tags = resource_reader.tags_of(Kind, actual);
    resource.needs_adopt = true;
    if (@hasField(@TypeOf(actual), "owner_id")) {
        if (actual.owner_id) |id| resource.owner = try reader.draft.copy(id);
    }
    const name = resource_reader.find_tag(tags, "Name") orelse "";
    const is_name = name.len > 0 and (dique.text.count_characters(name) orelse 0) > 0;
    resource.name = if (is_name) try reader.draft.copy(name) else resource.id;
    if (resource_reader.find_tag(tags, checks.castor_project_tag)) |project| resource.castor_project = try reader.draft.copy(project);
    const has_other_tag = resource_reader.find_tag(tags, checks.castor_name_tag) != null or resource_reader.find_tag(tags, checks.castor_source_tag) != null;
    const is_managed = resource.castor_project != null or has_other_tag;
    if (is_managed) resource.leave_out(.managed, try reader.draft.copy(tagged_comparison.name_of(Kind, actual)));
    if (find_owner(tags)) |owner| resource.leave_out(.other_owner, try reader.draft.print("the {s} {s}", .{ owner.title, owner.name }));
    try add_tags(reader, resource, tags);
    return resource;
}

fn add_tags(reader: anytype, resource: *Resource, tags: anytype) !void {
    const list = &reader.draft.tags;
    const start = list.items.len;
    for (tags) |tag| {
        const key = tag.key orelse continue;
        if (checks.is_castor_tag(key)) continue;
        const value = tag.value orelse "";
        if (checks.is_reserved_tag(key)) {
            try reader.draft.add_undeclared_setting(resource, try reader.draft.print("tag {s}", .{key}), value);
            continue;
        }
        list.appendBounded(.{ .key = try reader.draft.copy(key), .value = try reader.draft.copy(value) }) catch return error.TooManyResults;
    }
    resource.tags = list.items[start..];
    std.mem.sort(Tag, list.items[start..], {}, is_tag_before);
}

/// Puts the resources of a page in the draft.
fn TypePage(comptime ReaderType: type, comptime Type: type) type {
    return struct {
        reader: ReaderType,

        pub fn take(page: @This(), match: anytype) !void {
            const list = &page.reader.memory.page;
            // Two selectors can lead to one resource.
            if (match.position < list.items.len) return;
            list.appendNTimesBounded(null, match.position - list.items.len + 1) catch return error.TooManyResults;
            if (resource_state.is_gone(Type.Kind, match.actual)) return;
            const resource = try add_tagged(page.reader, Type, match.actual);
            list.items[match.position] = page.reader.draft.index_of(resource);
            try Type.fill(page.reader, resource, match.actual);
        }

        pub fn end_page(page: @This()) !void {
            const list = &page.reader.memory.page;
            try page.reader.report_unknown(Type.Kind.Describe.Output, Type.Kind.list, &Type.known, list.items, "");
            list.clearRetainingCapacity();
        }
    };
}

/// Reports the unknown elements of the resources in the draft.
const Unknown = struct {
    draft: *Draft,
    resources: []const ?u32,
    prefix: []const u8,

    pub fn take(unknown: Unknown, element: aws.unknown_elements.UnknownElement) !void {
        if (element.index >= unknown.resources.len) return;
        const resource = &unknown.draft.resources.items[unknown.resources[element.index] orelse return];
        // Each region has a border group with its own name. Only another one says something.
        const is_border_group = std.mem.endsWith(u8, element.path, "networkBorderGroup");
        if (is_border_group and std.mem.eql(u8, element.value, unknown.draft.regions.items[resource.region].name)) return;
        try unknown.draft.add_undeclared_setting(resource, try unknown.draft.print("{s}{s}", .{ unknown.prefix, element.path }), element.value);
    }
};

/// The tags by which a service of AWS, or the controller for load balancers of Kubernetes, marks what it made and changes.
const owner_tags = [_][2][]const u8{
    .{ "aws:cloudformation:stack-name", "CloudFormation stack" },
    .{ "aws:autoscaling:groupName", "Auto Scaling group" },
    .{ "aws:eks:cluster-name", "EKS cluster" },
    .{ "elbv2.k8s.aws/cluster", "AWS Load Balancer Controller of the cluster" },
};

fn find_owner(tags: anytype) ?struct { title: []const u8, name: []const u8 } {
    for (owner_tags) |owner| {
        if (resource_reader.find_tag(tags, owner[0])) |name| return .{ .title = owner[1], .name = name };
    }
    return null;
}

fn is_region_before(_: void, a: draft_module.Region, b: draft_module.Region) bool {
    return std.mem.lessThan(u8, a.name, b.name);
}

fn is_tag_before(_: void, a: Tag, b: Tag) bool {
    return std.mem.lessThan(u8, a.key, b.key);
}

test "the data source for an ID" {
    try std.testing.expectEqualStrings("aws.data.security_group", data_source_of("sg-01234567").?);
    try std.testing.expectEqual(null, data_source_of("igw-01234567"));
}

test "an ID of a type that castor adopts" {
    for ([_][]const u8{ "vpc-0123456789abcdef0", "sg-01234567", "eipalloc-0123456789abcdef0" }) |id| try std.testing.expect(is_adoptable_id(id));
    for ([_][]const u8{ "i-0123456789abcdef0", "vpc-", "" }) |id| try std.testing.expect(!is_adoptable_id(id));
}
