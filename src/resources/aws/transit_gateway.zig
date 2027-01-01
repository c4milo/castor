//! Transit gateways: `aws.transit_gateway`, and `aws.transit_gateway_attachment` for each VPC that it connects.
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Range = dique.Range;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// Whether AWS uses the default route table of a transit gateway for each new attachment.
pub const DefaultRouteTableValue = enum { enable, disable };

/// AWS::EC2::TransitGateway. With its defaults, AWS makes one route table for it, and puts each attachment and its routes in
/// that table.
pub const TransitGateway = struct {
    name: []const u8,
    region: Handle(location.Region),
    description: ?[]const u8 = null,
    /// The private number of the gateway for BGP, the protocol that a VPN uses to exchange routes. This default is AWS's.
    amazon_side_asn: u32 = limits.amazon_side_asn_16_bits.min,
    /// `enable` makes each attachment follow the routes of the default route table.
    default_route_table_association: DefaultRouteTableValue = .enable,
    /// `enable` puts the routes to each attachment in the default route table.
    default_route_table_propagation: DefaultRouteTableValue = .enable,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .description = Rule{ .text = .{ .characters_max = limits.transit_gateway_description_characters_max } },
        .amazon_side_asn = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(gateway: TransitGateway, scope: Scope) Error!void {
        try check_amazon_side_asn(scope, gateway.amazon_side_asn);
    }
};

/// Refuses a public number for a gateway of AWS.
pub fn check_amazon_side_asn(scope: Scope, number: u32) Error!void {
    const short = limits.amazon_side_asn_16_bits;
    const long = limits.amazon_side_asn_32_bits;
    for ([_]Range{ short, long }) |range| {
        if (number >= range.min and number <= range.max) return;
    }
    return scope.refuse("amazon_side_asn", "{d} is not between {d} and {d}, or between {d} and {d}", .{ number, short.min, short.max, long.min, long.max });
}

/// AWS::EC2::TransitGatewayAttachment, of a VPC in the account and the region of the gateway.
pub const TransitGatewayAttachment = struct {
    name: []const u8,
    transit_gateway: Handle(TransitGateway),
    vpc: Handle(network.Vpc),
    /// One subnet for each zone whose resources use the gateway.
    subnets: []const Handle(network.Subnet),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .subnets = Rule{ .non_empty = "the attachment needs a subnet" },
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"vpc"};

    pub fn check(attachment: TransitGatewayAttachment, scope: Scope) Error!void {
        try checks.check_same_location(scope, attachment, "transit_gateway", attachment.transit_gateway);
        try checks.check_list_in_vpc(scope, attachment, "subnets", attachment.subnets);
        try network.check_one_subnet_per_zone(scope, "subnets", attachment.subnets);
        for (attachment.subnets, 0..) |handle, index| {
            const subnet = scope.resources.get(handle);
            const element = scope.at(.{ .list = "subnets", .index = index });
            const zone = try data_source.value_of(element, null, handle, "availability_zone") orelse continue;
            if (!network.is_in_availability_zone(scope, subnet, zone)) return element.fail("the subnet {s} is in {s}, and a transit gateway takes no subnet of a local zone or a Wavelength zone", .{ subnet.name, zone });
        }
        if (find(scope, attachment.transit_gateway, attachment.vpc)) |other| return scope.refuse("vpc", "{s} attaches the VPC to this gateway already", .{scope.resources.get(other).name});
    }

    /// The attachment of a VPC to a gateway, or null when no earlier call makes it.
    pub fn find(scope: Scope, gateway: Handle(TransitGateway), vpc: Handle(network.Vpc)) ?Handle(TransitGatewayAttachment) {
        var attachments = scope.resources.all(TransitGatewayAttachment);
        while (attachments.next()) |attachment| {
            if (attachment.transit_gateway.index == gateway.index and attachment.vpc.index == vpc.index) return attachments.handle();
        }
        return null;
    }
};
