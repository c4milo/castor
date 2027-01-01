//! Compares the peering connections, the transit gateways and their attachments with those of AWS.
const aws = @import("aws");
const comparison = @import("comparison.zig");
const transit_gateway = @import("transit_gateway.zig");
const vpc_peering_connection = @import("vpc_peering_connection.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(VpcPeeringConnection);
    try reader.compare_tagged(TransitGateway);
    try reader.compare_tagged(TransitGatewayAttachment);
}

const VpcPeeringConnection = struct {
    pub const Declared = vpc_peering_connection.VpcPeeringConnection;
    pub const Describe = ec2.DescribeVpcPeeringConnections;
    pub const list = "vpc_peering_connections";
    pub const id = "vpc_peering_connection_id";
    pub const id_prefix = .pcx;
    pub const failed_states: []const []const u8 = &.{ "failed", "expired", "rejected" };

    pub fn state_of(actual: anytype) []const u8 {
        return actual.status.code;
    }

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        const requester = actual.requester_vpc_info orelse return error.IncompleteAnswer;
        const accepter = actual.accepter_vpc_info orelse return error.IncompleteAnswer;
        try differences.check_id("vpc", reader.id_of(declared.vpc), requester.vpc_id, .replacement);
        try differences.check_id("peer_vpc", reader.id_of(declared.peer_vpc), accepter.vpc_id, .replacement);
    }
};

const TransitGateway = struct {
    pub const Declared = transit_gateway.TransitGateway;
    pub const Describe = ec2.DescribeTransitGateways;
    // The API reference names a filter `tag-key`, but describes it as one for a key with its value.
    pub const has_tag_filter = false;
    pub const list = "transit_gateways";
    pub const id = "transit_gateway_id";
    pub const id_prefix = .tgw;

    pub fn compare(_: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        const options = actual.options orelse return error.IncompleteAnswer;
        try differences.check_text("description", declared.description orelse "", actual.description orelse "", .in_place);
        // AWS changes the number only when the gateway has no attachments.
        try differences.check_number("amazon_side_asn", declared.amazon_side_asn, options.amazon_side_asn, .replacement);
        inline for (.{ "default_route_table_association", "default_route_table_propagation" }) |field| {
            try differences.check_text(field, @tagName(@field(declared, field)), @field(options, field), .in_place);
        }
    }
};

const TransitGatewayAttachment = struct {
    pub const Declared = transit_gateway.TransitGatewayAttachment;
    pub const Describe = ec2.DescribeTransitGatewayVpcAttachments;
    pub const has_tag_filter = false;
    pub const list = "transit_gateway_vpc_attachments";
    pub const id = "transit_gateway_attachment_id";
    pub const id_prefix = .@"tgw-attach";
    pub const failed_states: []const []const u8 = &.{ "failed", "failing", "rejected", "rejecting" };

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_id("transit_gateway", reader.id_of(declared.transit_gateway), actual.transit_gateway_id, .replacement);
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
        try differences.check_ids(reader, "subnets", declared.subnets, actual.subnet_ids, .in_place);
    }
};
