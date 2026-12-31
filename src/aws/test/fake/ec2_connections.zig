//! What connects the VPCs of the fake EC2: peering connections, transit gateways, prefix lists, endpoints and endpoint
//! services. It also has the egress-only internet gateways, the network ACLs, the DHCP options and the flow logs. A test puts their XML in the memory of the service, because castor does not make them yet.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");
const resource_module = @import("resource.zig");

const Action = ec2_module.Action;
const Call = ec2_module.Call;
const Resource = resource_module.Resource;
const ResourceType = resource_module.ResourceType;
const Text = resource_module.Text;
const Writer = std.Io.Writer;

pub const actions = [_]Action{
    .{ "DescribeNetworkAcls", describe_network_acls },
    .{ "DescribeDhcpOptions", describe_dhcp_options },
    .{ "DescribeFlowLogs", describe_flow_logs },
    .{ "DescribeEgressOnlyInternetGateways", describe_egress_only_gateways },
    .{ "DescribeVpcPeeringConnections", describe_peering_connections },
    .{ "DescribeTransitGateways", describe_transit_gateways },
    .{ "DescribeTransitGatewayVpcAttachments", describe_attachments },
    .{ "DescribeManagedPrefixLists", describe_prefix_lists },
    .{ "GetManagedPrefixListEntries", get_prefix_list_entries },
    .{ "DescribeVpcEndpoints", describe_endpoints },
    .{ "DescribeVpcEndpointServiceConfigurations", describe_services },
    .{ "DescribeVpcEndpointServicePermissions", describe_permissions },
};

/// The entries of the prefix lists, and the principals of the endpoint services.
pub const ListMembers = struct {
    items: [limits.resources_max]Member = undefined,
    len: usize = 0,

    /// `resource` is the index of the list or the service in `Ec2.resources`.
    const Member = struct { resource: usize, xml: Text };

    pub fn add(all: *ListMembers, resource: usize, xml: []const u8) void {
        all.items[all.len] = .{ .resource = resource, .xml = .from(xml) };
        all.len += 1;
    }
};

/// Whether the API reference has a filter for the tags of a type. It is not clear about transit gateways.
pub fn has_tag_filter(resource_type: ResourceType) bool {
    return switch (resource_type) {
        .@"transit-gateway", .@"transit-gateway-attachment", .@"prefix-list" => false,
        else => true,
    };
}

pub fn write_connection(writer: *Writer, resource: *const Resource) Writer.Error!void {
    const element = switch (resource.type) {
        .@"egress-only-internet-gateway" => "egressOnlyInternetGatewayId",
        .@"vpc-peering-connection" => "vpcPeeringConnectionId",
        .@"transit-gateway" => "transitGatewayId",
        .@"transit-gateway-attachment" => "transitGatewayAttachmentId",
        .@"prefix-list" => "prefixListId",
        .@"vpc-endpoint" => "vpcEndpointId",
        .@"vpc-endpoint-service" => "serviceId",
        .@"network-acl" => "networkAclId",
        .@"dhcp-options" => "dhcpOptionsId",
        .@"vpc-flow-log" => "flowLogId",
        else => unreachable,
    };
    try writer.print("<{s}>{s}</{s}>{s}", .{ element, resource.id.slice(), element, resource.xml.slice() });
}

/// Whether the ACL has an association with the subnet of this ID, for the filter `association.subnet-id`.
pub fn has_subnet(acl: *const Resource, subnet_id: []const u8) bool {
    var buffer: [64]u8 = undefined;
    const element = std.fmt.bufPrint(&buffer, "<subnetId>{s}</subnetId>", .{subnet_id}) catch return false;
    return std.mem.find(u8, acl.xml.slice(), element) != null;
}

fn describe_network_acls(call: Call) Call.Result {
    return call.describe(.@"network-acl", "networkAclSet", "NetworkAclId.{d}");
}

fn describe_dhcp_options(call: Call) Call.Result {
    return call.describe(.@"dhcp-options", "dhcpOptionsSet", "DhcpOptionsId.{d}");
}

fn describe_flow_logs(call: Call) Call.Result {
    return call.describe(.@"vpc-flow-log", "flowLogSet", "FlowLogId.{d}");
}

fn describe_egress_only_gateways(call: Call) Call.Result {
    return call.describe(.@"egress-only-internet-gateway", "egressOnlyInternetGatewaySet", "EgressOnlyInternetGatewayId.{d}");
}

fn describe_peering_connections(call: Call) Call.Result {
    return call.describe(.@"vpc-peering-connection", "vpcPeeringConnectionSet", "VpcPeeringConnectionId.{d}");
}

fn describe_transit_gateways(call: Call) Call.Result {
    return call.describe(.@"transit-gateway", "transitGatewaySet", "TransitGatewayIds.{d}");
}

fn describe_attachments(call: Call) Call.Result {
    return call.describe(.@"transit-gateway-attachment", "transitGatewayVpcAttachments", "TransitGatewayAttachmentIds.{d}");
}

fn describe_prefix_lists(call: Call) Call.Result {
    if ((call.number("MaxResults") orelse 0) > limits.prefix_list_page_max) return "InvalidParameterValue";
    return call.describe(.@"prefix-list", "prefixListSet", "PrefixListId.{d}");
}

fn describe_endpoints(call: Call) Call.Result {
    return call.describe(.@"vpc-endpoint", "vpcEndpointSet", "VpcEndpointId.{d}");
}

fn describe_services(call: Call) Call.Result {
    return call.describe(.@"vpc-endpoint-service", "serviceConfigurationSet", "ServiceId.{d}");
}

fn get_prefix_list_entries(call: Call) Call.Result {
    if ((call.number("MaxResults") orelse 0) > limits.prefix_list_page_max) return "InvalidParameterValue";
    return write_members(call, call.find("PrefixListId", .@"prefix-list") orelse return ResourceType.@"prefix-list".not_found_code(), "entrySet");
}

fn describe_permissions(call: Call) Call.Result {
    return write_members(call, call.find("ServiceId", .@"vpc-endpoint-service") orelse return ResourceType.@"vpc-endpoint-service".not_found_code(), "allowedPrincipals");
}

/// The token of the next page is the index of an item.
fn write_members(call: Call, resource: *const Resource, set: []const u8) Call.Result {
    const all = &call.ec2.list_members;
    const max_results = @min(call.number("MaxResults") orelse limits.page_max, call.ec2.page_max);
    var place = call.number("NextToken") orelse 0;
    var written: usize = 0;
    try call.writer.print("<{s}>", .{set});
    while (place < all.len and written < max_results) : (place += 1) {
        if (all.items[place].resource != call.index_of(resource)) continue;
        try call.writer.print("<item>{s}</item>", .{all.items[place].xml.slice()});
        written += 1;
    }
    try call.writer.print("</{s}>", .{set});
    if (place < all.len) try call.writer.print("<nextToken>{d}</nextToken>", .{place});
    return null;
}
