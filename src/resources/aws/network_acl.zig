//! Network ACLs: `aws.network_acl`, `aws.network_acl_entry` and `aws.subnet_network_acl_association`. An ACL filters the
//! traffic of whole subnets, and a security group that of network interfaces.
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");
const security_group = @import("security_group.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const IpProtocol = security_group.IpProtocol;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS::EC2::NetworkAcl. Without entries, it denies all traffic.
pub const NetworkAcl = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"vpc"};
};

pub const RuleAction = enum { allow, deny };

/// AWS::EC2::NetworkAclEntry. An ACL does not remember connections, so the answers need an entry in the other direction.
pub const NetworkAclEntry = struct {
    network_acl: Handle(NetworkAcl),
    /// AWS starts with the lowest number, and the first entry that fits the traffic decides.
    rule_number: u16,
    protocol: IpProtocol,
    rule_action: RuleAction,
    /// Whether the entry is for the traffic that leaves the subnets.
    egress: bool = false,
    cidr_block: ?[]const u8 = null,
    ipv6_cidr_block: ?[]const u8 = null,
    /// For ICMP, the type of the message, or -1 for all types.
    from_port: ?i32 = null,
    /// For ICMP, the code of the message, or -1 for all codes.
    to_port: ?i32 = null,

    pub const rules = .{
        .rule_number = Rule{ .range = limits.network_acl_rule_number },
        .cidr_block = Rule.custom,
        .ipv6_cidr_block = Rule.custom,
        .from_port = Rule.custom,
        .to_port = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{ "network_acl", "egress", "rule_number" } };
    pub const parent = "network_acl";

    pub fn check(entry: NetworkAclEntry, scope: Scope) Error!void {
        if ((entry.cidr_block == null) == (entry.ipv6_cidr_block == null)) return scope.fail("the entry needs exactly one of cidr_block and ipv6_cidr_block", .{});
        if (entry.cidr_block) |text| _ = try checks.check_block(scope, "cidr_block", text);
        if (entry.ipv6_cidr_block) |text| _ = try checks.check_ipv6_block(scope, "ipv6_cidr_block", text);
        try entry.check_ports(scope);
        try entry.check_count(scope);
    }

    fn check_ports(entry: NetworkAclEntry, scope: Scope) Error!void {
        if (entry.protocol == .@"-1") {
            // AWS ignores the ports then, and the entry is for all of them.
            if (entry.from_port != null or entry.to_port != null) return scope.fail("protocol = \"-1\" takes no ports", .{});
            return;
        }
        // AWS ignores the type and the code of ICMPv6 beside an IPv4 block.
        if (entry.protocol == .icmpv6 and entry.cidr_block != null) return scope.refuse("protocol", "\"icmpv6\" needs ipv6_cidr_block", .{});
        const from_port = entry.from_port orelse return scope.fail("{t} needs from_port and to_port", .{entry.protocol});
        const to_port = entry.to_port orelse return scope.fail("{t} needs from_port and to_port", .{entry.protocol});
        try security_group.check_port_range(scope, entry.protocol, from_port, to_port);
    }

    fn check_count(entry: NetworkAclEntry, scope: Scope) Error!void {
        var count: usize = 1;
        var entries = scope.resources.all(NetworkAclEntry);
        while (entries.next()) |other| count += @intFromBool(other.network_acl.index == entry.network_acl.index and other.egress == entry.egress);
        if (count > limits.network_acl_entries_max) return scope.fail("{s} has more than {d} entries with egress = {s}", .{ scope.resources.get(entry.network_acl).name, limits.network_acl_entries_max, if (entry.egress) "True" else "False" });
    }
};

/// AWS::EC2::SubnetNetworkAclAssociation. It replaces the default ACL of the VPC for the subnet.
pub const SubnetNetworkAclAssociation = struct {
    subnet: Handle(network.Subnet),
    network_acl: Handle(NetworkAcl),

    pub const key: Key = .{ .fields = &.{"subnet"} };
    pub const parent = "subnet";

    pub fn check(association: SubnetNetworkAclAssociation, scope: Scope) Error!void {
        try data_source.refuse_change(scope, "subnet", association.subnet);
        try checks.check_same_vpc(scope, association, "network_acl", association.network_acl);
    }
};
