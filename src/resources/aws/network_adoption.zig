//! What `castor adopt` takes from the VPCs, the subnets, the gateways to the internet and the elastic IPs of AWS.
//!
//! Each type has these declarations, for adoption_reader.zig:
//!
//! - `Kind`: the type in the comparison, which says how to read it.
//! - `known`: the elements of the answer that the draft has, or that are facts and not settings, such as a state. castor
//!   reports every other element that has a value.
//! - `fn fill(reader, resource: *Resource, actual) !void`: adds the arguments, and the parts such as an attachment.
//! - `fn finish(reader, resource: *Resource) !void`, if the type needs more requests. It runs after the last page.
//! - `fn select_in_vpcs(reader) !void`, if no filter leads from a VPC to the resources.
const std = @import("std");
const aws = @import("aws");
const cidr = @import("../../builtin/cidr.zig");
const comparison = @import("comparison.zig");
const resource_state = @import("resource_state.zig");
const draft_module = @import("../../adopt/draft.zig");
const eip_comparison = @import("eip_comparison.zig");
const network_comparison = @import("network_comparison.zig");

const KnownElement = aws.unknown_elements.KnownElement;
const Resource = draft_module.Resource;
const ec2 = aws.ec2;

pub const Vpc = struct {
    pub const Kind = network_comparison.Vpc;

    pub const known = [_]KnownElement{
        .{ .path = "vpcId" },
        .{ .path = "ownerId" },
        .{ .path = "state" },
        .{ .path = "cidrBlock" },
        .{ .path = "isDefault", .default = "false" },
        .{ .path = "tagSet" },
        .{ .path = "cidrBlockAssociationSet.associationId" },
        .{ .path = "cidrBlockAssociationSet.cidrBlock" },
        .{ .path = "cidrBlockAssociationSet.cidrBlockState" },
        .{ .path = "ipv6CidrBlockAssociationSet.associationId" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6CidrBlock" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6CidrBlockState" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6Pool" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6AddressAttribute", .default = "public" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipSource", .default = "amazon" },
        .{ .path = "instanceTenancy", .default = "default" },
        .{ .path = "blockPublicAccessStates.internetGatewayBlockMode", .default = "off" },
        // `finish` compares it with the options that AWS gives a region.
        .{ .path = "dhcpOptionsId" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        if (actual.is_default orelse false and !reader.options.names_id(resource.id)) resource.leave_out(.default_vpc, "");
        const cidr_block = actual.cidr_block orelse return error.IncompleteAnswer;
        resource.add("region", .region);
        resource.add("cidr_block", .{ .text = try reader.keep(cidr_block) });
        if (actual.dhcp_options_id) |id| try reader.draft.add_undeclared_setting(resource, dhcp_setting, id);
        try add_blocks(reader, resource, actual, cidr_block);
        try add_ipv6_blocks(reader, resource, actual);
    }

    /// Adds each IPv4 block but the first one, which the VPC itself declares.
    fn add_blocks(reader: anytype, resource: *const Resource, actual: anytype, cidr_block: []const u8) !void {
        for (actual.cidr_block_association_set) |association| {
            const block = association.cidr_block orelse continue;
            if (!resource_state.is_in_use(association.cidr_block_state) or std.mem.eql(u8, block, cidr_block)) continue;
            const part = try reader.add_part("aws.vpc_cidr_block", try reader.draft.print("{s} {s}", .{ resource.id, block }));
            part.add("vpc", .{ .reference = resource.id });
            part.add("cidr_block", .{ .text = try reader.keep(block) });
        }
    }

    /// Adds each IPv6 block. The code can have only the first one that AWS chose, which is also the one that castor compares.
    fn add_ipv6_blocks(reader: anytype, resource: *const Resource, actual: anytype) !void {
        var has_block = false;
        for (actual.ipv6_cidr_block_association_set) |association| {
            if (!resource_state.is_in_use(association.ipv6_cidr_block_state)) continue;
            const part = try reader.add_part(ipv6_function, try reader.draft.print("{s} {s}", .{ resource.id, association.ipv6_cidr_block orelse "" }));
            part.add("vpc", .{ .reference = resource.id });
            part.add("amazon_provided_ipv6_cidr_block", .{ .boolean = true });
            const pool = association.ipv6_pool orelse "Amazon";
            const is_of_amazon = std.mem.eql(u8, pool, "Amazon");
            if (!is_of_amazon) part.leave_out(.not_supported, try reader.draft.print("Its block is from the pool {s}, and castor has only blocks that AWS chooses", .{pool}));
            if (is_of_amazon and has_block) part.leave_out(.not_supported, "The VPC has another IPv6 block from AWS, and castor gives a VPC only one");
            has_block = has_block or is_of_amazon;
        }
    }

    const ipv6_function = "aws.vpc_cidr_block";

    /// Whether the block is a part of the IPv6 block that the code gives the VPC. A VPC can also have blocks that castor cannot
    /// declare. castor does not know the blocks of a VPC that it did not search. For one that the code looks up, a
    /// check of the code finds a wrong block.
    fn has_ipv6_block(reader: anytype, vpc_id: []const u8, block: cidr.Block) bool {
        if (reader.draft.find(vpc_id) == null) return true;
        for (reader.draft.resources.items) |*part| {
            if (part.left_out != null or !std.mem.eql(u8, part.function, ipv6_function)) continue;
            const id, const text = std.mem.cutScalar(u8, part.id, ' ').?;
            const outer = cidr.Block.parse_ipv6(text) catch continue;
            if (std.mem.eql(u8, id, vpc_id) and outer.contains(block)) return true;
        }
        return false;
    }

    /// The ID of the DHCP options, or `default` for a VPC without any.
    const dhcp_setting = "dhcpOptionsId";

    pub fn finish(reader: anytype, resource: *Resource) !void {
        const support = try Kind.describe_attribute(reader, reader.region_name(), resource.id, .enableDnsSupport);
        resource.add_boolean("enable_dns_support", Kind.value_of(support.enable_dns_support) orelse true, true);
        const hostnames = try Kind.describe_attribute(reader, reader.region_name(), resource.id, .enableDnsHostnames);
        resource.add_boolean("enable_dns_hostnames", Kind.value_of(hostnames.enable_dns_hostnames) orelse false, false);
        const metrics = try Kind.describe_attribute(reader, reader.region_name(), resource.id, .enableNetworkAddressUsageMetrics);
        if (Kind.value_of(metrics.enable_network_address_usage_metrics) orelse false) try reader.draft.add_undeclared_setting(resource, "enableNetworkAddressUsageMetrics", "true");
        try drop_default_dhcp_options(reader, resource);
    }

    /// Forgets the DHCP options of a VPC when they have what AWS gives each region at first.
    fn drop_default_dhcp_options(reader: anytype, resource: *const Resource) !void {
        const settings = &reader.draft.undeclared_settings;
        const index = reader.draft.index_of(resource);
        const position = for (settings.items, 0..) |setting, position| {
            if (setting.resource == index and std.mem.eql(u8, setting.name, dhcp_setting)) break position;
        } else return;
        if (std.mem.eql(u8, settings.items[position].value, "default")) return;
        const output = try reader.call(reader.region_name(), ec2.DescribeDhcpOptions{
            .filters = &.{.{ .name = "dhcp-options-id", .values = &.{settings.items[position].value} }},
        }, reader.comparison.resource_answer);
        if (output.dhcp_options.len == 1 and try has_default_options(reader, output.dhcp_options[0])) _ = settings.orderedRemove(position);
    }

    /// The two options that https://docs.aws.amazon.com/vpc/latest/userguide/DHCPOptionSetConcepts.html gives for a default set.
    fn has_default_options(reader: anytype, options: anytype) !bool {
        const region = reader.region_name();
        const domain = if (std.mem.eql(u8, region, "us-east-1")) "ec2.internal" else try reader.draft.print("{s}.compute.internal", .{region});
        for (options.dhcp_configurations) |configuration| {
            const default = if (std.mem.eql(u8, configuration.key, "domain-name")) domain else if (std.mem.eql(u8, configuration.key, "domain-name-servers")) "AmazonProvidedDNS" else return false;
            if (configuration.values.len != 1 or !std.mem.eql(u8, configuration.values[0].value orelse "", default)) return false;
        }
        return options.dhcp_configurations.len == 2;
    }
};

pub const Subnet = struct {
    pub const Kind = network_comparison.Subnet;

    pub const known = [_]KnownElement{
        .{ .path = "subnetId" },
        .{ .path = "subnetArn" },
        .{ .path = "ownerId" },
        .{ .path = "state" },
        .{ .path = "vpcId" },
        .{ .path = "cidrBlock" },
        .{ .path = "availabilityZone" },
        .{ .path = "availabilityZoneId" },
        .{ .path = "availableIpAddressCount" },
        .{ .path = "defaultForAz", .default = "false" },
        .{ .path = "mapPublicIpOnLaunch" },
        .{ .path = "assignIpv6AddressOnCreation" },
        .{ .path = "tagSet" },
        .{ .path = "ipv6CidrBlockAssociationSet.associationId" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6CidrBlock" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6CidrBlockState" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipv6AddressAttribute", .default = "public" },
        .{ .path = "ipv6CidrBlockAssociationSet.ipSource", .default = "amazon" },
        .{ .path = "mapCustomerOwnedIpOnLaunch", .default = "false" },
        .{ .path = "enableDns64", .default = "false" },
        .{ .path = "ipv6Native", .default = "false" },
        .{ .path = "privateDnsNameOptionsOnLaunch.hostnameType", .default = "ip-name" },
        .{ .path = "privateDnsNameOptionsOnLaunch.enableResourceNameDnsARecord", .default = "false" },
        .{ .path = "privateDnsNameOptionsOnLaunch.enableResourceNameDnsAAAARecord", .default = "false" },
        .{ .path = "blockPublicAccessStates.internetGatewayBlockMode", .default = "off" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        const vpc_id = try reader.keep(actual.vpc_id orelse return error.IncompleteAnswer);
        resource.add("vpc", .{ .reference = vpc_id });
        const is_named = reader.options.names_id(resource.id) or reader.options.names_id(vpc_id);
        if (actual.default_for_az orelse false and !is_named) resource.leave_out(.default_vpc, "");
        const cidr_block = actual.cidr_block orelse "";
        if (cidr_block.len == 0) resource.leave_out(.not_supported, "It has no IPv4 block, and castor has no subnet for IPv6 alone");
        resource.add("cidr_block", .{ .text = try reader.keep(cidr_block) });
        resource.add("availability_zone", .{ .text = try reader.keep(actual.availability_zone orelse return error.IncompleteAnswer) });
        resource.add_boolean("map_public_ip_on_launch", actual.map_public_ip_on_launch orelse false, false);
        if (Kind.find_ipv6_block(actual)) |text| try add_ipv6_block(reader, resource, vpc_id, text);
        resource.add_boolean("assign_ipv6_address_on_creation", actual.assign_ipv6_address_on_creation orelse false, false);
    }

    fn add_ipv6_block(reader: anytype, resource: *Resource, vpc_id: []const u8, text: []const u8) !void {
        const block = cidr.Block.parse_ipv6(text) catch return error.IncompleteAnswer;
        if (block.prefix_length != 64) return resource.leave_out(.not_supported, try reader.draft.print("Its IPv6 block is {s}, and castor has only /64 blocks", .{text}));
        // The code has the position in the block that AWS chose for the VPC, so another block has no position.
        if (!Vpc.has_ipv6_block(reader, vpc_id, block)) return resource.leave_out(.not_supported, try reader.draft.print("Its IPv6 block {s} is not in the IPv6 block that the code gives the VPC", .{text}));
        resource.add("ipv6_cidr_block_index", .{ .number = Kind.index_of(block) });
    }
};

pub const InternetGateway = struct {
    pub const Kind = network_comparison.InternetGateway;

    pub const known = [_]KnownElement{
        .{ .path = "internetGatewayId" },
        .{ .path = "ownerId" },
        .{ .path = "tagSet" },
        .{ .path = "attachmentSet.vpcId" },
        .{ .path = "attachmentSet.state" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        resource.add("region", .region);
        const vpc_id = network_comparison.attached_vpc_id(actual.attachments) orelse return;
        const part = try reader.add_part("aws.vpc_gateway_attachment", try reader.draft.print("{s} {s}", .{ resource.id, vpc_id }));
        part.add("vpc", .{ .reference = try reader.keep(vpc_id) });
        part.add("internet_gateway", .{ .reference = resource.id });
    }
};

pub const EgressOnlyInternetGateway = struct {
    pub const Kind = network_comparison.EgressOnlyInternetGateway;

    pub const known = [_]KnownElement{
        .{ .path = "egressOnlyInternetGatewayId" },
        .{ .path = "tagSet" },
        .{ .path = "attachmentSet.vpcId" },
        .{ .path = "attachmentSet.state" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        const vpc_id = Kind.vpc_id_of(actual) orelse return resource.leave_out(.not_supported, "It has no VPC, and castor needs one");
        resource.add("vpc", .{ .reference = try reader.keep(vpc_id) });
    }
};

pub const Eip = struct {
    pub const Kind = eip_comparison.Eip;

    pub const known = [_]KnownElement{
        .{ .path = "allocationId" },
        .{ .path = "publicIp" },
        .{ .path = "tagSet" },
        .{ .path = "serviceManaged" },
        // What has the address. `fill` reports it.
        .{ .path = "associationId" },
        .{ .path = "instanceId" },
        .{ .path = "networkInterfaceId" },
        .{ .path = "networkInterfaceOwnerId" },
        .{ .path = "privateIpAddress" },
        .{ .path = "subnetId" },
        .{ .path = "domain", .default = "vpc" },
        .{ .path = "publicIpv4Pool", .default = "amazon" },
        // adoption_reader.zig knows the `networkBorderGroup` of each region.
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        resource.add("region", .region);
        if (eip_comparison.text_or_null(actual.service_managed)) |service| resource.leave_out(.other_owner, try reader.draft.print("the service {s} of AWS", .{service}));
        if (eip_comparison.text_or_null(actual.instance_id)) |id| resource.leave_out(.not_supported, try reader.draft.print("The instance {s} has it, and castor does not adopt instances yet", .{id}));
        const interface_id = eip_comparison.text_or_null(actual.network_interface_id) orelse return;
        if (!is_of_nat_gateway(reader, resource.id)) try reader.draft.add_undeclared_setting(resource, "networkInterfaceId", interface_id);
    }

    /// Takes the addresses of the NAT gateways in the draft, because no filter leads from a VPC to its addresses.
    pub fn select_in_vpcs(reader: anytype) !void {
        for (reader.draft.resources.items) |*resource| {
            const id = address_of(reader, resource) orelse continue;
            reader.memory.selectors.appendAssumeCapacity(.{ .id = id });
        }
    }

    fn is_of_nat_gateway(reader: anytype, id: []const u8) bool {
        for (reader.draft.resources.items) |*resource| {
            if (std.mem.eql(u8, address_of(reader, resource) orelse continue, id)) return true;
        }
        return false;
    }

    /// The address of a NAT gateway in the region, or null for another resource.
    fn address_of(reader: anytype, resource: *const Resource) ?[]const u8 {
        if (resource.region != reader.region or !std.mem.eql(u8, resource.function, "aws.nat_gateway")) return null;
        for (resource.arguments[0..resource.arguments_len]) |argument| {
            if (std.mem.eql(u8, argument.name, "eip")) return argument.value.reference;
        }
        return null;
    }
};
