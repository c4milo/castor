//! The resources of the fake EC2 that castor only reads, such as peering connections, network ACLs, flow logs and AMIs. A test puts
//! their XML in the memory of the service.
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
    .{ "DescribeImages", describe_images },
    .{ "DescribeSnapshots", describe_snapshots },
    .{ "DescribeNetworkAcls", describe_network_acls },
    .{ "DescribeDhcpOptions", describe_dhcp_options },
    .{ "DescribeFlowLogs", describe_flow_logs },
    .{ "DescribeEgressOnlyInternetGateways", describe_egress_only_gateways },
    .{ "DescribeVpcPeeringConnections", describe_peering_connections },
    .{ "DescribeTransitGateways", describe_transit_gateways },
    .{ "DescribeTransitGatewayVpcAttachments", describe_vpc_attachments },
    .{ "DescribeTransitGatewayAttachments", describe_attachments },
    .{ "DescribeTransitGatewayRouteTables", describe_transit_gateway_route_tables },
    .{ "GetTransitGatewayRouteTablePropagations", get_propagations },
    .{ "SearchTransitGatewayRoutes", search_routes },
    .{ "DescribeCustomerGateways", describe_customer_gateways },
    .{ "DescribeVpnGateways", describe_vpn_gateways },
    .{ "DescribeVpnConnections", describe_vpn_connections },
    .{ "DescribeManagedPrefixLists", describe_prefix_lists },
    .{ "GetManagedPrefixListEntries", get_prefix_list_entries },
    .{ "DescribeVpcEndpoints", describe_endpoints },
    .{ "DescribeVpcEndpointServiceConfigurations", describe_services },
    .{ "DescribeVpcEndpointServicePermissions", describe_permissions },
};

/// The entries of the prefix lists, the principals of the endpoint services, and the propagations and routes of the route tables
/// of transit gateways.
pub const ListMembers = struct {
    items: [limits.resources_max]Member = undefined,
    len: usize = 0,

    /// `resource` is the index of the list, the service or the table in `Ec2.resources`.
    const Member = struct { resource: usize, xml: Text };

    pub fn add(all: *ListMembers, resource: usize, xml: []const u8) void {
        all.items[all.len] = .{ .resource = resource, .xml = .from(xml) };
        all.len += 1;
    }
};

/// Whether the API reference has a filter for the tags of a type. It is not clear about transit gateways.
pub fn has_tag_filter(resource_type: ResourceType) bool {
    return switch (resource_type) {
        .@"transit-gateway", .@"transit-gateway-attachment", .@"transit-gateway-route-table", .@"prefix-list" => false,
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
        .@"customer-gateway" => "customerGatewayId",
        .@"vpn-gateway" => "vpnGatewayId",
        .@"vpn-connection" => "vpnConnectionId",
        .@"transit-gateway-route-table" => "transitGatewayRouteTableId",
        .image => "imageId",
        .snapshot => "snapshotId",
        else => unreachable,
    };
    try writer.print("<{s}>{s}</{s}>{s}", .{ element, resource.id.slice(), element, resource.xml.slice() });
}

/// The filters that look at the XML of a resource or of a member: the type, the name of the filter, and the element.
const element_filters = [_]struct { ResourceType, []const u8, []const u8 }{
    .{ .@"vpn-gateway", "attachment.vpc-id", "vpcId" },
    .{ .@"vpc-endpoint", "vpc-endpoint-type", "vpcEndpointType" },
    .{ .@"transit-gateway-route-table", "route-search.exact-match", "destinationCidrBlock" },
    .{ .@"transit-gateway-route-table", "type", "type" },
};

/// The element that a filter compares, or null when the filter is not one of `element_filters`.
pub fn element_of(resource_type: ResourceType, filter: []const u8) ?[]const u8 {
    for (element_filters) |known| {
        if (known[0] == resource_type and std.mem.eql(u8, known[1], filter)) return known[2];
    }
    return null;
}

/// Whether the XML has the element with this value.
pub fn xml_has(xml: []const u8, element: []const u8, value: []const u8) bool {
    var buffer: [256]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "<{s}>{s}</{s}>", .{ element, value, element }) catch return false;
    return std.mem.find(u8, xml, text) != null;
}

/// Whether the ACL has an association with the subnet of this ID, for the filter `association.subnet-id`.
pub fn has_subnet(acl: *const Resource, subnet_id: []const u8) bool {
    return xml_has(acl.xml.slice(), "subnetId", subnet_id);
}

/// Without an owner, AWS gives the public AMIs of all accounts too. Without `IncludeDisabled`, it leaves out those that are
/// disabled.
fn describe_images(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const owner = call.form.get(&buffer, "Owner.1", .{}) orelse return "InvalidParameterValue";
    if (!std.mem.eql(u8, owner, "self")) return "InvalidUserID.Malformed";
    const include_disabled = call.form.get(&buffer, "IncludeDisabled", .{}) orelse "false";
    if (!std.mem.eql(u8, include_disabled, "true")) return "InvalidParameterValue";
    return call.describe(.image, "imagesSet", "ImageId.{d}");
}

/// Without an owner, AWS gives the public snapshots of all accounts too.
fn describe_snapshots(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const owner = call.form.get(&buffer, "Owner.1", .{}) orelse return "InvalidParameterValue";
    if (!std.mem.eql(u8, owner, "self")) return "InvalidUserID.Malformed";
    return call.describe(.snapshot, "snapshotSet", "SnapshotId.{d}");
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

fn describe_vpc_attachments(call: Call) Call.Result {
    return call.describe(.@"transit-gateway-attachment", "transitGatewayVpcAttachments", "TransitGatewayAttachmentIds.{d}");
}

fn describe_attachments(call: Call) Call.Result {
    return call.describe(.@"transit-gateway-attachment", "transitGatewayAttachments", "TransitGatewayAttachmentIds.{d}");
}

fn describe_transit_gateway_route_tables(call: Call) Call.Result {
    return call.describe(.@"transit-gateway-route-table", "transitGatewayRouteTables", "TransitGatewayRouteTableIds.{d}");
}

fn get_propagations(call: Call) Call.Result {
    return write_members(call, find_table(call) orelse return ResourceType.@"transit-gateway-route-table".not_found_code(), "transitGatewayRouteTablePropagations");
}

/// AWS refuses a request without a filter.
fn search_routes(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    if (call.form.get(&buffer, "Filter.1.Name", .{}) == null) return "MissingParameter";
    return write_members(call, find_table(call) orelse return ResourceType.@"transit-gateway-route-table".not_found_code(), "routeSet");
}

fn find_table(call: Call) ?*const Resource {
    return call.find("TransitGatewayRouteTableId", .@"transit-gateway-route-table");
}

fn describe_customer_gateways(call: Call) Call.Result {
    return call.describe(.@"customer-gateway", "customerGatewaySet", "CustomerGatewayId.{d}");
}

fn describe_vpn_gateways(call: Call) Call.Result {
    return call.describe(.@"vpn-gateway", "vpnGatewaySet", "VpnGatewayId.{d}");
}

fn describe_vpn_connections(call: Call) Call.Result {
    return call.describe(.@"vpn-connection", "vpnConnectionSet", "VpnConnectionId.{d}");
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
        if (all.items[place].resource != call.index_of(resource) or !passes_filters(call, resource.type, &all.items[place].xml)) continue;
        // A table of a transit gateway has two lists.
        const is_route = std.mem.find(u8, all.items[place].xml.slice(), "<destinationCidrBlock>") != null;
        if (is_route != std.mem.eql(u8, set, "routeSet")) continue;
        try call.writer.print("<item>{s}</item>", .{all.items[place].xml.slice()});
        written += 1;
    }
    try call.writer.print("</{s}>", .{set});
    if (place < all.len) try call.writer.print("<nextToken>{d}</nextToken>", .{place});
    return null;
}

/// Whether the member has the value of each filter. A filter that the service does not know lets nothing through.
fn passes_filters(call: Call, resource_type: ResourceType, member: *const Text) bool {
    for (1..limits.list_max + 1) |filter| {
        var name_buffer: Call.Buffer = undefined;
        var value_buffer: Call.Buffer = undefined;
        const name = call.form.get(&name_buffer, "Filter.{d}.Name", .{filter}) orelse return true;
        const value = call.form.get(&value_buffer, "Filter.{d}.Value.1", .{filter}) orelse return false;
        if (!xml_has(member.slice(), element_of(resource_type, name) orelse return false, value)) return false;
    }
    return true;
}
