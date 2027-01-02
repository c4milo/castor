//! A fake EC2 for tests: the networks, their connections, security groups, instances, elastic IPs, network interfaces and
//! volumes of one region, in memory.
//!
//! It responds in the form of EC2's API reference, and refuses some of what the real one refuses: a wrong block, an
//! overlap, an unknown ID, tags for another type of resource. It ignores most parameters that it does not know,
//! and checks neither the signature itself nor the name of a zone.
const std = @import("std");
const ebs = @import("ebs.zig");
const ec2_connections = @import("ec2_connections.zig");
const ec2_instances = @import("ec2_instances.zig");
const ec2_network_interfaces = @import("ec2_network_interfaces.zig");
const ec2_routes = @import("ec2_routes.zig");
const ec2_security_groups = @import("ec2_security_groups.zig");
const ec2_tags = @import("ec2_tags.zig");
const ec2_volumes = @import("ec2_volumes.zig");
const form_module = @import("form.zig");
const limits = @import("limits.zig");
const resource_module = @import("resource.zig");
const xml = @import("ec2_xml.zig");

const Block = resource_module.Block;
const ResourceType = resource_module.ResourceType;
const Resource = resource_module.Resource;
const Writer = std.Io.Writer;

/// The name of an operation, and what does it.
pub const Action = struct { []const u8, *const fn (Call) Writer.Error!?[]const u8 };

/// The parts of a request that the service reads.
pub const Request = struct {
    authorization: []const u8,
    content_type: []const u8,
    body: []const u8,
};

pub const Response = struct { status: u16, body: []const u8 };

pub const Ec2 = struct {
    region: []const u8,
    resources: [limits.resources_max]Resource = undefined,
    resources_len: usize = 0,
    /// Each instance, volume, network interface, NAT gateway and snapshot has the index of its resource in `resources`.
    instances: [limits.resources_max]ec2_instances.Instance = undefined,
    volumes: [limits.resources_max]ec2_volumes.Volume = undefined,
    network_interfaces: [limits.resources_max]ec2_network_interfaces.NetworkInterface = undefined,
    blocks: [limits.resources_max]ebs.Blocks = undefined,
    nat_gateways: [limits.resources_max]ec2_routes.NatGateway = undefined,
    /// The regions that the account has enabled. The service itself has only the resources of `region`.
    enabled_regions: []const []const u8 = &.{ "us-east-1", "eu-west-1" },
    /// The code of an error that the service answers each request with, or null.
    refusal: ?[]const u8 = null,
    routes: ec2_routes.Routes = .{},
    rules: ec2_security_groups.Rules = .{},
    list_members: ec2_connections.ListMembers = .{},
    /// The most resources on a page. AWS can give fewer than a request asks for.
    page_max: usize = limits.page_max,
    /// Whether the last page has an empty token. Some operations of AWS end a list so.
    has_empty_last_token: bool = false,

    /// Does what the request asks, and writes the response in `buffer`.
    pub fn respond(ec2: *Ec2, request: Request, buffer: []u8) error{WriteFailed}!Response {
        var writer: Writer = .fixed(buffer);
        const code = ec2.check(request) orelse try ec2.run(.{ .body = request.body }, &writer) orelse return .{ .status = 200, .body = writer.buffered() };
        writer = .fixed(buffer);
        try xml.write_error(&writer, code);
        return .{ .status = 400, .body = writer.buffered() };
    }

    pub fn find(ec2: *Ec2, id: []const u8) ?*Resource {
        for (ec2.resources[0..ec2.resources_len]) |*resource| {
            if (std.mem.eql(u8, resource.id.slice(), id)) return resource;
        }
        return null;
    }

    /// Adds a resource without tags, or gives null when there is no space.
    pub fn add(ec2: *Ec2, resource_type: ResourceType) ?*Resource {
        if (ec2.resources_len == ec2.resources.len) return null;
        const resource = &ec2.resources[ec2.resources_len];
        ec2.resources_len += 1;
        var buffer: [32]u8 = undefined;
        const id = std.fmt.bufPrint(&buffer, "{s}{x:0>17}", .{ resource_type.prefix(), ec2.resources_len }) catch unreachable;
        resource.* = .{ .type = resource_type, .id = .from(id) };
        return resource;
    }

    pub fn count(ec2: *const Ec2, resource_type: ResourceType) usize {
        var total: usize = 0;
        for (ec2.resources[0..ec2.resources_len]) |*resource| total += @intFromBool(resource.type == resource_type);
        return total;
    }

    fn check(ec2: *const Ec2, request: Request) ?[]const u8 {
        if (ec2.refusal) |code| return code;
        var scope_buffer: [128]u8 = undefined;
        const scope = std.fmt.bufPrint(&scope_buffer, "/{s}/ec2/aws4_request,", .{ec2.region}) catch return "SignatureDoesNotMatch";
        if (!std.mem.startsWith(u8, request.authorization, "AWS4-HMAC-SHA256 Credential=")) return "MissingAuthenticationToken";
        if (std.mem.find(u8, request.authorization, scope) == null) return "SignatureDoesNotMatch";
        if (!std.mem.startsWith(u8, request.content_type, "application/x-www-form-urlencoded")) return "MissingAction";
        const form: form_module.Form = .{ .body = request.body };
        if (!form.fits()) return "InvalidParameterValue";
        var buffer: form_module.Form.Buffer = undefined;
        const version = form.get(&buffer, "Version", .{}) orelse return "MissingParameter";
        return if (std.mem.eql(u8, version, "2016-11-15")) null else "NoSuchVersion";
    }

    /// Gives the code of the error, or null when the response is in `writer`.
    fn run(ec2: *Ec2, form: form_module.Form, writer: *Writer) Writer.Error!?[]const u8 {
        const actions = [_]Action{
            .{ "CreateVpc", Call.create_vpc },
            .{ "DescribeVpcs", Call.describe_vpcs },
            .{ "DescribeVpcAttribute", Call.describe_vpc_attribute },
            .{ "ModifyVpcAttribute", Call.modify_vpc_attribute },
            .{ "CreateSubnet", Call.create_subnet },
            .{ "DescribeSubnets", Call.describe_subnets },
            .{ "ModifySubnetAttribute", Call.modify_subnet_attribute },
            .{ "CreateInternetGateway", Call.create_internet_gateway },
            .{ "AttachInternetGateway", Call.attach_internet_gateway },
            .{ "DescribeInternetGateways", Call.describe_internet_gateways },
            .{ "CreateRouteTable", ec2_routes.create_route_table },
            .{ "CreateRoute", ec2_routes.create_route },
            .{ "AssociateRouteTable", ec2_routes.associate_route_table },
            .{ "DescribeRouteTables", ec2_routes.describe_route_tables },
            .{ "CreateSecurityGroup", ec2_security_groups.create_security_group },
            .{ "AuthorizeSecurityGroupIngress", ec2_security_groups.authorize_ingress },
            .{ "AuthorizeSecurityGroupEgress", ec2_security_groups.authorize_egress },
            .{ "DescribeSecurityGroups", ec2_security_groups.describe_security_groups },
            .{ "DescribeSecurityGroupRules", ec2_security_groups.describe_security_group_rules },
            .{ "CreateNatGateway", ec2_routes.create_nat_gateway },
            .{ "DescribeNatGateways", ec2_routes.describe_nat_gateways },
            .{ "RunInstances", ec2_instances.run_instances },
            .{ "DescribeInstances", ec2_instances.describe_instances },
            .{ "DescribeInstanceAttribute", ec2_instances.describe_instance_attribute },
            .{ "AllocateAddress", ec2_instances.allocate_address },
            .{ "AssociateAddress", ec2_instances.associate_address },
            .{ "DescribeAddresses", ec2_instances.describe_addresses },
            .{ "CreateNetworkInterface", ec2_network_interfaces.create_network_interface },
            .{ "AttachNetworkInterface", ec2_network_interfaces.attach_network_interface },
            .{ "DescribeNetworkInterfaces", ec2_network_interfaces.describe_network_interfaces },
            .{ "CreateVolume", ec2_volumes.create_volume },
            .{ "AttachVolume", ec2_volumes.attach_volume },
            .{ "DescribeVolumes", ec2_volumes.describe_volumes },
            .{ "RegisterImage", ebs.register_image },
            .{ "CreateTags", Call.create_tags },
            .{ "DescribeTags", ec2_tags.describe_tags },
            .{ "DescribeRegions", Call.describe_regions },
        } ++ ec2_connections.actions;
        var buffer: form_module.Form.Buffer = undefined;
        const wanted = form.get(&buffer, "Action", .{}) orelse return "MissingAction";
        for (actions) |action| {
            if (!std.mem.eql(u8, action[0], wanted)) continue;
            try xml.open(writer, action[0]);
            const code = try action[1](.{ .ec2 = ec2, .form = form, .writer = writer });
            if (code == null) try xml.close(writer, action[0]);
            return code;
        }
        return "InvalidAction";
    }
};

/// One request. Each operation gives the code of its error, or null after it writes what the response holds.
pub const Call = struct {
    ec2: *Ec2,
    form: form_module.Form,
    writer: *Writer,

    pub const Result = Writer.Error!?[]const u8;
    pub const Buffer = form_module.Form.Buffer;

    fn create_vpc(call: Call) Result {
        var buffer: Buffer = undefined;
        const cidr_block = call.form.get(&buffer, "CidrBlock", .{}) orelse return "MissingParameter";
        if (Block.parse(cidr_block) == null) return "InvalidVpc.Range";
        const vpc = call.add(.vpc) orelse return "VpcLimitExceeded";
        vpc.cidr_block = .from(cidr_block);
        return call.finish_create(vpc, "vpc");
    }

    fn create_subnet(call: Call) Result {
        var buffer: Buffer = undefined;
        const vpc = call.find("VpcId", .vpc) orelse return ResourceType.vpc.not_found_code();
        var zone_buffer: Buffer = undefined;
        const zone = call.form.get(&zone_buffer, "AvailabilityZone", .{}) orelse return "MissingParameter";
        const cidr_block = call.form.get(&buffer, "CidrBlock", .{}) orelse return "MissingParameter";
        const block = Block.parse(cidr_block) orelse return "InvalidSubnet.Range";
        if (!Block.parse(vpc.cidr_block.slice()).?.contains(block)) return "InvalidSubnet.Range";
        const vpc_index = call.index_of(vpc);
        for (call.ec2.resources[0..call.ec2.resources_len]) |*other| {
            if (other.type != .subnet or other.vpc != vpc_index) continue;
            if (Block.parse(other.cidr_block.slice()).?.overlaps(block)) return "InvalidSubnet.Conflict";
        }
        const subnet = call.add(.subnet) orelse return "SubnetLimitExceeded";
        subnet.vpc = vpc_index;
        subnet.cidr_block = .from(cidr_block);
        subnet.availability_zone = .from(zone);
        return call.finish_create(subnet, "subnet");
    }

    fn create_internet_gateway(call: Call) Result {
        const gateway = call.add(.@"internet-gateway") orelse return "InternetGatewayLimitExceeded";
        return call.finish_create(gateway, "internetGateway");
    }

    fn attach_internet_gateway(call: Call) Result {
        const gateway = call.find("InternetGatewayId", .@"internet-gateway") orelse return ResourceType.@"internet-gateway".not_found_code();
        const vpc = call.find("VpcId", .vpc) orelse return ResourceType.vpc.not_found_code();
        if (gateway.vpc != null) return "Resource.AlreadyAssociated";
        const vpc_index = call.index_of(vpc);
        for (call.ec2.resources[0..call.ec2.resources_len]) |*other| {
            if (other.type == .@"internet-gateway" and other.vpc == vpc_index) return "InvalidParameterValue";
        }
        gateway.vpc = vpc_index;
        return call.succeed();
    }

    fn modify_vpc_attribute(call: Call) Result {
        const vpc = call.find("VpcId", .vpc) orelse return ResourceType.vpc.not_found_code();
        const support = call.flag("EnableDnsSupport.Value");
        const hostnames = call.flag("EnableDnsHostnames.Value");
        if ((support == null) == (hostnames == null)) return "InvalidParameterCombination";
        if (support) |value| vpc.enable_dns_support = value;
        if (hostnames) |value| vpc.enable_dns_hostnames = value;
        return call.succeed();
    }

    fn modify_subnet_attribute(call: Call) Result {
        const subnet = call.find("SubnetId", .subnet) orelse return ResourceType.subnet.not_found_code();
        subnet.map_public_ip_on_launch = call.flag("MapPublicIpOnLaunch.Value") orelse return "MissingParameter";
        return call.succeed();
    }

    fn describe_vpc_attribute(call: Call) Result {
        const vpc = call.find("VpcId", .vpc) orelse return ResourceType.vpc.not_found_code();
        var buffer: Buffer = undefined;
        const attribute = call.form.get(&buffer, "Attribute", .{}) orelse return "MissingParameter";
        const value = if (std.mem.eql(u8, attribute, "enableDnsSupport"))
            vpc.enable_dns_support
        else if (std.mem.eql(u8, attribute, "enableDnsHostnames"))
            vpc.enable_dns_hostnames
        else if (std.mem.eql(u8, attribute, "enableNetworkAddressUsageMetrics"))
            vpc.enable_network_address_usage_metrics
        else
            return "InvalidParameterValue";
        try call.writer.print("<vpcId>{s}</vpcId><{s}><value>{}</value></{s}>", .{ vpc.id.slice(), attribute, value, attribute });
        return null;
    }

    fn describe_regions(call: Call) Result {
        try call.writer.writeAll("<regionInfo>");
        for (call.ec2.enabled_regions) |name| try call.writer.print("<item><regionName>{s}</regionName><regionEndpoint>ec2.{s}.amazonaws.com</regionEndpoint><optInStatus>opt-in-not-required</optInStatus></item>", .{ name, name });
        try call.writer.writeAll("</regionInfo>");
        return null;
    }

    fn describe_vpcs(call: Call) Result {
        return call.describe(.vpc, "vpcSet", "VpcId.{d}");
    }

    fn describe_subnets(call: Call) Result {
        return call.describe(.subnet, "subnetSet", "SubnetId.{d}");
    }

    fn describe_internet_gateways(call: Call) Result {
        return call.describe(.@"internet-gateway", "internetGatewaySet", "InternetGatewayId.{d}");
    }

    fn create_tags(call: Call) Result {
        var buffer: Buffer = undefined;
        if (call.form.get(&buffer, "ResourceId.1", .{}) == null) return "MissingParameter";
        for (1..limits.list_max + 1) |number_of_id| {
            const id = call.form.get(&buffer, "ResourceId.{d}", .{number_of_id}) orelse break;
            const resource = call.ec2.find(id) orelse return "InvalidID";
            if (call.set_tags(resource, "Tag.{d}")) |code| return code;
        }
        return call.succeed();
    }

    /// The token of the next page is the index in `resources` where the search continues.
    pub fn describe(call: Call, resource_type: ResourceType, set: []const u8, comptime id_name: []const u8) Result {
        if (call.check_describe(resource_type, id_name)) |code| return code;
        var buffer: Buffer = undefined;
        const has_ids = call.form.get(&buffer, id_name, .{1}) != null;
        const max_results = @min(call.number("MaxResults") orelse limits.page_max, call.ec2.page_max);
        var place = call.number("NextToken") orelse 0;
        var written: usize = 0;
        try call.writer.print("<{s}>", .{set});
        while (place < call.ec2.resources_len and written < max_results) : (place += 1) {
            const resource = &call.ec2.resources[place];
            if (resource.type != resource_type or !call.is_wanted(resource, id_name, has_ids)) continue;
            try call.writer.writeAll("<item>");
            try call.write(resource);
            try call.writer.writeAll("</item>");
            written += 1;
        }
        try call.writer.print("</{s}>", .{set});
        if (place < call.ec2.resources_len) try call.writer.print("<nextToken>{d}</nextToken>", .{place}) else if (call.ec2.has_empty_last_token) try call.writer.writeAll("<nextToken/>");
        return null;
    }

    fn check_describe(call: Call, resource_type: ResourceType, comptime id_name: []const u8) ?[]const u8 {
        var buffer: Buffer = undefined;
        if (call.form.get(&buffer, "MaxResults", .{}) != null) {
            if (call.form.get(&buffer, id_name, .{1}) != null) return "InvalidParameterCombination";
            const max_results = call.number("MaxResults") orelse return "InvalidParameterValue";
            if (max_results < 5 or max_results > limits.page_max) return "InvalidParameterValue";
        }
        if (call.form.get(&buffer, "NextToken", .{}) != null and call.number("NextToken") == null) return "InvalidNextToken";
        if (call.missing_id(resource_type, id_name)) return resource_type.not_found_code();
        return if (call.filters_known(resource_type)) null else "InvalidParameterValue";
    }

    fn missing_id(call: Call, resource_type: ResourceType, comptime id_name: []const u8) bool {
        var buffer: Buffer = undefined;
        for (1..limits.list_max + 1) |number_of_id| {
            const id = call.form.get(&buffer, id_name, .{number_of_id}) orelse return false;
            const resource = call.ec2.find(id) orelse return true;
            if (resource.type != resource_type) return true;
        }
        return false;
    }

    fn is_wanted(call: Call, resource: *const Resource, comptime id_name: []const u8, has_ids: bool) bool {
        var buffer: Buffer = undefined;
        const has_id = !has_ids or for (1..limits.list_max + 1) |number_of_id| {
            const id = call.form.get(&buffer, id_name, .{number_of_id}) orelse break false;
            if (std.mem.eql(u8, id, resource.id.slice())) break true;
        } else false;
        if (!has_id) return false;
        for (1..limits.list_max + 1) |filter| {
            const name = call.form.get(&buffer, "Filter.{d}.Name", .{filter}) orelse return true;
            if (!call.passes(resource, filter, name)) return false;
        }
        return true;
    }

    fn passes(call: Call, resource: *const Resource, filter: usize, name: []const u8) bool {
        var buffer: Buffer = undefined;
        for (1..limits.list_max + 1) |number_of_value| {
            const value = call.form.get(&buffer, "Filter.{d}.Value.{d}", .{ filter, number_of_value }) orelse return false;
            if (call.has_value(resource, name, value)) return true;
        }
        return false;
    }

    fn has_value(call: Call, resource: *const Resource, name: []const u8, value: []const u8) bool {
        if (is_filter(resource.type.id_filter(), name)) return std.mem.eql(u8, value, resource.id.slice());
        if (std.mem.eql(u8, name, "tag-key")) return resource.tag_value(value) != null;
        if (std.mem.eql(u8, name, "association.subnet-id")) return if (resource.type == .@"network-acl") ec2_connections.has_subnet(resource, value) else call.ec2.routes.has_subnet(call.index_of(resource), &call.ec2.resources, value);
        if (ec2_connections.element_of(resource.type, name)) |element| return ec2_connections.xml_has(resource.xml.slice(), element, value);
        return std.mem.eql(u8, value, call.filtered(resource, name) orelse return false);
    }

    /// The text of a resource that a filter compares.
    fn filtered(call: Call, resource: *const Resource, name: []const u8) ?[]const u8 {
        if (std.mem.cutPrefix(u8, name, "tag:")) |key| return resource.tag_value(key);
        return call.ec2.resources[resource.vpc orelse return null].id.slice();
    }

    fn filters_known(call: Call, resource_type: ResourceType) bool {
        var buffer: Buffer = undefined;
        for (1..limits.list_max + 1) |filter| {
            const name = call.form.get(&buffer, "Filter.{d}.Name", .{filter}) orelse return true;
            if (ec2_connections.element_of(resource_type, name) != null) continue;
            if (!ec2_connections.has_tag_filter(resource_type)) return false;
            const is_tag = std.mem.startsWith(u8, name, "tag:") or std.mem.eql(u8, name, "tag-key");
            const is_id = is_filter(resource_type.id_filter(), name) or is_filter(resource_type.vpc_filter(), name);
            const is_association = (resource_type == .@"route-table" or resource_type == .@"network-acl") and std.mem.eql(u8, name, "association.subnet-id");
            if (!is_tag and !is_id and !is_association) return false;
        }
        return true;
    }

    fn is_filter(filter: ?[]const u8, name: []const u8) bool {
        return std.mem.eql(u8, filter orelse return false, name);
    }

    pub fn write(call: Call, resource: *const Resource) Writer.Error!void {
        const vpc: ?*const Resource = if (resource.vpc) |index| &call.ec2.resources[index] else null;
        switch (resource.type) {
            .@"route-table" => try ec2_routes.write_table(call, resource, vpc.?),
            .instance => return ec2_instances.write_reservation(call, resource),
            .@"elastic-ip" => try ec2_instances.write_address(call, resource),
            .natgateway => try ec2_routes.write_nat_gateway(call, resource),
            .@"network-interface" => try ec2_network_interfaces.write_network_interface(call, resource),
            .volume => try ec2_volumes.write_volume(call, resource),
            .@"security-group" => try ec2_security_groups.write_group(call.writer, resource, vpc.?),
            .vpc, .subnet, .@"internet-gateway" => try xml.write_network(call.writer, resource, vpc),
            else => try ec2_connections.write_connection(call.writer, resource),
        }
        try xml.write_tags(call.writer, resource);
    }

    pub fn add(call: Call, resource_type: ResourceType) ?*Resource {
        return call.ec2.add(resource_type);
    }

    /// Gives a new resource its tags, and writes it.
    pub fn finish_create(call: Call, resource: *Resource, element: []const u8) Result {
        if (call.add_tags(resource)) |code| return code;
        try call.writer.print("<{s}>", .{element});
        try call.write(resource);
        try call.writer.print("</{s}>", .{element});
        return null;
    }

    /// Gives a new resource its tags. AWS creates no resource when a tag is wrong.
    pub fn add_tags(call: Call, resource: *Resource) ?[]const u8 {
        const refusal = if (call.is_valid_tag_specification(resource.type)) call.set_tags(resource, "TagSpecification.1.Tag.{d}") else "InvalidParameterValue";
        if (refusal != null) call.ec2.resources_len -= 1;
        return refusal;
    }

    /// The one specification must name the type of the new resource.
    fn is_valid_tag_specification(call: Call, wanted: ResourceType) bool {
        var buffer: Buffer = undefined;
        if (call.form.get(&buffer, "TagSpecification.2.ResourceType", .{}) != null) return false;
        const name = call.form.get(&buffer, "TagSpecification.1.ResourceType", .{}) orelse return call.form.get(&buffer, "TagSpecification.1.Tag.1.Key", .{}) == null;
        return std.mem.eql(u8, name, @tagName(wanted));
    }

    fn set_tags(call: Call, resource: *Resource, comptime name: []const u8) ?[]const u8 {
        for (1..limits.tags_max + 2) |number_of_tag| {
            var key_buffer: Buffer = undefined;
            var value_buffer: Buffer = undefined;
            const key = call.form.get(&key_buffer, name ++ ".Key", .{number_of_tag}) orelse return null;
            const value = call.form.get(&value_buffer, name ++ ".Value", .{number_of_tag}) orelse "";
            if (std.mem.startsWith(u8, key, "aws:")) return "InvalidParameterValue";
            if (!resource.set_tag(key, value)) return "TagLimitExceeded";
        }
        return "TagLimitExceeded";
    }

    pub fn succeed(call: Call) Result {
        try call.writer.writeAll("<return>true</return>");
        return null;
    }

    pub fn find(call: Call, comptime name: []const u8, resource_type: ResourceType) ?*Resource {
        var buffer: Buffer = undefined;
        const resource = call.ec2.find(call.form.get(&buffer, name, .{}) orelse return null) orelse return null;
        return if (resource.type == resource_type) resource else null;
    }

    pub fn index_of(call: Call, resource: *const Resource) usize {
        return resource - @as([*]const Resource, &call.ec2.resources);
    }

    pub fn flag(call: Call, comptime name: []const u8) ?bool {
        var buffer: Buffer = undefined;
        const value = call.form.get(&buffer, name, .{}) orelse return null;
        return std.mem.eql(u8, value, "true");
    }

    /// The port of a permission, or -1, which means all ports, when the request has none.
    pub fn port(call: Call, comptime name: []const u8, number_of_permission: usize) i32 {
        var buffer: Buffer = undefined;
        return std.fmt.parseInt(i32, call.form.get(&buffer, name, .{number_of_permission}) orelse return -1, 10) catch -1;
    }

    pub fn number(call: Call, comptime name: []const u8) ?usize {
        var buffer: Buffer = undefined;
        return std.fmt.parseInt(usize, call.form.get(&buffer, name, .{}) orelse return null, 10) catch null;
    }
};
