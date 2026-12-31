//! Compares the body of each request for VPN connections and transit gateway route tables with the parameters that botocore
//! 1.45.11 writes.
const ec2 = @import("ec2.zig");
const expect_body = @import("../test_body.zig").expect_body;

test "VPN connections" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeCustomerGateways" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "CustomerGatewayId.1", .value = "cgw-1" },
            .{ .name = "Filter.1.Name", .value = "tag:Name" },
            .{ .name = "Filter.1.Value.1", .value = "office" },
        },
        ec2.DescribeCustomerGateways{ .customer_gateway_ids = &.{"cgw-1"}, .filters = &.{.{ .name = "tag:Name", .values = &.{"office"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeVpnGateways" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "attachment.vpc-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpc-1" },
            .{ .name = "VpnGatewayId.1", .value = "vgw-1" },
        },
        ec2.DescribeVpnGateways{ .vpn_gateway_ids = &.{"vgw-1"}, .filters = &.{.{ .name = "attachment.vpc-id", .values = &.{"vpc-1"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeVpnConnections" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "Filter.1.Name", .value = "tag:Name" },
            .{ .name = "Filter.1.Value.1", .value = "office" },
            .{ .name = "VpnConnectionId.1", .value = "vpn-1" },
        },
        ec2.DescribeVpnConnections{ .vpn_connection_ids = &.{"vpn-1"}, .filters = &.{.{ .name = "tag:Name", .values = &.{"office"} }} },
    );
}

test "transit gateway route tables" {
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeTransitGatewayAttachments" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TransitGatewayAttachmentIds.1", .value = "tgw-attach-1" },
            .{ .name = "Filter.1.Name", .value = "resource-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpn-1" },
        },
        ec2.DescribeTransitGatewayAttachments{ .transit_gateway_attachment_ids = &.{"tgw-attach-1"}, .filters = &.{.{ .name = "resource-id", .values = &.{"vpn-1"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "DescribeTransitGatewayRouteTables" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TransitGatewayRouteTableIds.1", .value = "tgw-rtb-1" },
            .{ .name = "Filter.1.Name", .value = "transit-gateway-id" },
            .{ .name = "Filter.1.Value.1", .value = "tgw-1" },
        },
        ec2.DescribeTransitGatewayRouteTables{ .transit_gateway_route_table_ids = &.{"tgw-rtb-1"}, .filters = &.{.{ .name = "transit-gateway-id", .values = &.{"tgw-1"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "GetTransitGatewayRouteTablePropagations" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TransitGatewayRouteTableId", .value = "tgw-rtb-1" },
            .{ .name = "Filter.1.Name", .value = "resource-id" },
            .{ .name = "Filter.1.Value.1", .value = "vpn-1" },
        },
        ec2.GetTransitGatewayRouteTablePropagations{ .transit_gateway_route_table_id = "tgw-rtb-1", .filters = &.{.{ .name = "resource-id", .values = &.{"vpn-1"} }} },
    );
    try expect_body(
        &.{
            .{ .name = "Action", .value = "SearchTransitGatewayRoutes" },
            .{ .name = "Version", .value = "2016-11-15" },
            .{ .name = "TransitGatewayRouteTableId", .value = "tgw-rtb-1" },
            .{ .name = "Filter.1.Name", .value = "type" },
            .{ .name = "Filter.1.Value.1", .value = "static" },
        },
        ec2.SearchTransitGatewayRoutes{ .transit_gateway_route_table_id = "tgw-rtb-1", .filters = &.{.{ .name = "type", .values = &.{"static"} }} },
    );
}
