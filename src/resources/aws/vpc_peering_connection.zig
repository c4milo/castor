//! VPC peering: `aws.vpc_peering_connection`, which joins two VPCs.
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
const vpc_cidr_block = @import("vpc_cidr_block.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS::EC2::VPCPeeringConnection. The connection and its tags belong to the account and the region of `vpc`, which asks for
/// the connection. `peer_vpc` can be in another account and in another region.
pub const VpcPeeringConnection = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    peer_vpc: Handle(network.Vpc),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{ "vpc", "peer_vpc" };

    pub fn check(connection: VpcPeeringConnection, scope: Scope) Error!void {
        if (connection.vpc.index == connection.peer_vpc.index) return scope.refuse("peer_vpc", "it is the same VPC as vpc", .{});
        try connection.check_blocks(scope);
        // The connection gets the blocks that each VPC has at that time.
        for ([_]Handle(network.Vpc){ connection.vpc, connection.peer_vpc }) |vpc| scope.depend_on_all(vpc_cidr_block.VpcCidrBlock, "vpc", vpc);
        if (find(scope, connection.vpc, connection.peer_vpc)) |other| return scope.refuse("peer_vpc", "{s} connects the two VPCs already", .{scope.resources.get(other).name});
    }

    fn check_blocks(connection: VpcPeeringConnection, scope: Scope) Error!void {
        const vpc = scope.resources.get(connection.vpc);
        const peer = scope.resources.get(connection.peer_vpc);
        var peer_blocks: vpc_cidr_block.BlockIterator = .init(scope, connection.peer_vpc);
        while (peer_blocks.next()) |peer_block| {
            const block = vpc_cidr_block.find_overlap(scope, connection.vpc, network.parse_checked(peer_block)) orelse continue;
            return scope.refuse("peer_vpc", "{s}, the block of the VPC {s}, overlaps {s}, the block of the VPC {s}", .{ peer_block, peer.name, block, vpc.name });
        }
        inline for (.{ "vpc", "peer_vpc" }) |field| {
            try data_source.wait_for_blocks(scope, field, @field(connection, field));
        }
    }

    /// Null when castor needs the read of a data source to know.
    pub fn has_vpc(connection: VpcPeeringConnection, scope: Scope, vpc: Handle(network.Vpc)) ?bool {
        const is_first = data_source.is_same_vpc(scope.resources, connection.vpc, vpc);
        const is_second = data_source.is_same_vpc(scope.resources, connection.peer_vpc, vpc);
        if (is_first == true or is_second == true) return true;
        return if (is_first == null or is_second == null) null else false;
    }

    /// The connection between two VPCs, or null when no earlier call makes it. Either one can be the one that asks.
    pub fn find(scope: Scope, a: Handle(network.Vpc), b: Handle(network.Vpc)) ?Handle(VpcPeeringConnection) {
        var connections = scope.resources.all(VpcPeeringConnection);
        while (connections.next()) |connection| {
            if (connection.has_vpc(scope, a) == true and connection.has_vpc(scope, b) == true) return connections.handle();
        }
        return null;
    }
};
