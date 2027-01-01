//! More blocks for a VPC: `aws.vpc_cidr_block`, for a second IPv4 block, or for an IPv6 block that AWS chooses.
const alondra = @import("alondra");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const resource_list = @import("../resource_list.zig");
const route = @import("route.zig");
const scope_module = @import("../scope.zig");
const vpc_peering_connection = @import("vpc_peering_connection.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Ipv4Block = ipv4_block.Ipv4Block;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

/// The ranges that a VPC can have only when its first block is in the same one: the private ranges of RFC 1918, and one that
/// AWS uses itself.
const exclusive_ranges = [_][]const u8{ "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "198.19.0.0/16" };

/// AWS::EC2::VPCCidrBlock. Exactly one of the fields after `vpc` says which block the VPC gets.
pub const VpcCidrBlock = struct {
    vpc: Handle(network.Vpc),
    cidr_block: ?[]const u8 = null,
    /// A /56 block of IPv6 addresses.
    amazon_provided_ipv6_cidr_block: bool = false,

    pub const rules = .{
        .cidr_block = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{ "vpc", "cidr_block" } };
    pub const parent = "vpc";

    pub fn check(association: VpcCidrBlock, scope: Scope) Error!void {
        try data_source.refuse_change(scope, "vpc", association.vpc);
        if ((association.cidr_block != null) == association.amazon_provided_ipv6_cidr_block) return scope.fail("the call needs exactly one of cidr_block and amazon_provided_ipv6_cidr_block = True", .{});
        // What AWS allows depends on the blocks that the VPC has, and castor checked them in the order of the files.
        scope.depend_on_all(VpcCidrBlock, "vpc", association.vpc);
        const text = association.cidr_block orelse {
            if (find_ipv6_block(scope, association.vpc) == null) return;
            // With two blocks, the index of a subnet would not say which one it means.
            return scope.refuse("amazon_provided_ipv6_cidr_block", "the VPC {s} has an IPv6 block already, and castor offers only one", .{scope.resources.get(association.vpc).name});
        };
        const block = try network.check_vpc_block(scope, text);
        try association.check_count(scope);
        try association.check_free(scope, text, block);
        try association.check_range(scope, text, block);
        try association.check_peers(scope, text, block);
        try association.check_routes(scope, text, block);
    }

    /// The table is in "IPv4 CIDR block association restrictions" of the Amazon VPC User Guide.
    fn check_range(association: VpcCidrBlock, scope: Scope, text: []const u8, block: Ipv4Block) Error!void {
        const vpc = scope.resources.declared(association.vpc);
        const first = network.parse_checked(vpc.cidr_block);
        // The block of the VPC that AWS makes in each region.
        const default_vpc_block = "172.31.0.0/16";
        if (network.parse_checked(default_vpc_block).contains(block)) return scope.refuse("cidr_block", "{s} is inside {s}, which AWS does not allow for a second block", .{ text, default_vpc_block });
        for (exclusive_ranges) |range_text| {
            const range = network.parse_checked(range_text);
            if (range.contains(block) and !range.contains(first)) return scope.refuse("cidr_block", "{s} is in {s}, and AWS allows that only when {s}, the first block of the VPC {s}, is in the same range", .{ text, range_text, vpc.cidr_block, vpc.name });
        }
        if (!network.parse_checked("10.0.0.0/16").contains(block)) return;
        var blocks: BlockIterator = .init(scope, association.vpc);
        while (blocks.next()) |other| {
            if (network.parse_checked("10.0.0.0/15").contains(network.parse_checked(other))) return scope.refuse("cidr_block", "{s} is inside 10.0.0.0/16, and AWS does not allow that when the VPC has {s}, a block inside 10.0.0.0/15", .{ text, other });
        }
    }

    fn check_count(association: VpcCidrBlock, scope: Scope) Error!void {
        var count: usize = 1;
        var blocks: BlockIterator = .init(scope, association.vpc);
        while (blocks.next()) |_| count += 1;
        if (count > limits.vpc_ipv4_blocks_max) return scope.refuse("cidr_block", "the VPC {s} has more than {d} IPv4 blocks", .{ scope.resources.get(association.vpc).name, limits.vpc_ipv4_blocks_max });
    }

    fn check_free(association: VpcCidrBlock, scope: Scope, text: []const u8, block: Ipv4Block) Error!void {
        const other = find_overlap(scope, association.vpc, block) orelse return;
        return scope.refuse("cidr_block", "{s} overlaps {s}, a block that the VPC has already", .{ text, other });
    }

    fn check_peers(association: VpcCidrBlock, scope: Scope, text: []const u8, block: Ipv4Block) Error!void {
        var connections = scope.resources.all(vpc_peering_connection.VpcPeeringConnection);
        while (connections.next()) |connection| {
            if (connection.has_vpc(scope, association.vpc) != true) continue;
            const peer = if (connection.vpc.index == association.vpc.index) connection.peer_vpc else connection.vpc;
            const other = find_overlap(scope, peer, block) orelse {
                try data_source.wait_for_blocks(scope, "cidr_block", peer);
                continue;
            };
            return scope.refuse("cidr_block", "{s} overlaps {s}, a block of the VPC {s}, which {s} connects to this one", .{ text, other, scope.resources.get(peer).name, connection.name });
        }
    }

    /// AWS gives each route table a route for the block, and refuses the block when a table has a route inside it.
    fn check_routes(association: VpcCidrBlock, scope: Scope, text: []const u8, block: Ipv4Block) Error!void {
        var routes = scope.resources.all(route.Route);
        while (routes.next()) |other| {
            const table = scope.resources.get(other.route_table);
            const destination = other.destination_cidr_block orelse continue;
            if (table.vpc.index != association.vpc.index or !block.contains(network.parse_checked(destination))) continue;
            return scope.refuse("cidr_block", "the route table {s} has a route to {s}, which is inside {s}", .{ table.name, destination, text });
        }
    }
};

/// The IPv4 blocks of a VPC from the calls so far, or from AWS. The first is that of `aws.vpc`.
pub const BlockIterator = struct {
    vpc: Handle(network.Vpc),
    first: ?[]const u8,
    /// Those that castor read of a data source. `first` is then null.
    read: []const []const u8,
    associations: resource_list.ResourceList.Iterator(VpcCidrBlock),
    /// The call that gives the VPC the block that `next` returned last. Null for the first block.
    association: ?Handle(VpcCidrBlock) = null,

    pub fn init(scope: Scope, vpc: Handle(network.Vpc)) BlockIterator {
        const read = data_source.blocks_of(scope.resources, vpc) orelse &.{};
        return .{ .vpc = vpc, .first = if (read.len > 0) null else scope.resources.get(vpc).cidr_block, .read = read, .associations = scope.resources.all(VpcCidrBlock) };
    }

    pub fn next(iterator: *BlockIterator) ?[]const u8 {
        if (iterator.first) |first| {
            iterator.first = null;
            return first;
        }
        if (iterator.read.len > 0) {
            defer iterator.read = iterator.read[1..];
            return iterator.read[0];
        }
        while (iterator.associations.next()) |association| {
            if (association.vpc.index != iterator.vpc.index) continue;
            iterator.association = iterator.associations.handle();
            return association.cidr_block orelse continue;
        }
        return null;
    }
};

/// The block of the VPC that has an address in common with `block`, or null when none has.
pub fn find_overlap(scope: Scope, vpc: Handle(network.Vpc), block: Ipv4Block) ?[]const u8 {
    var blocks: BlockIterator = .init(scope, vpc);
    while (blocks.next()) |text| {
        if (network.parse_checked(text).overlaps(block)) return text;
    }
    return null;
}

/// The call that gives the VPC an IPv6 block, or null when no earlier one does.
pub fn find_ipv6_block(scope: Scope, vpc: Handle(network.Vpc)) ?Handle(VpcCidrBlock) {
    var associations = scope.resources.all(VpcCidrBlock);
    while (associations.next()) |association| {
        if (association.vpc.index == vpc.index and association.amazon_provided_ipv6_cidr_block) return associations.handle();
    }
    return null;
}
