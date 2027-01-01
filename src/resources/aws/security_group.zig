//! Security groups: `aws.security_group`, and its rules `Ingress` and `Egress`.
const checks = @import("checks.zig");
const cidr = @import("../../builtin/cidr.zig");
const data_source = @import("data_source.zig");
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const prefix_list = @import("prefix_list.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const VpcPeeringConnection = @import("vpc_peering_connection.zig").VpcPeeringConnection;

/// What AWS allows in a name and in a description, besides letters and digits.
const description_characters = "._-:/()#,@[]+=&;{}!$* ";

const description_rule: Rule = .{ .text = .{ .characters_max = limits.security_group_characters_max, .other_characters = description_characters } };

/// `-1` is AWS's word for every protocol.
pub const IpProtocol = enum { tcp, udp, icmp, icmpv6, @"-1" };

/// Lets traffic in. Exactly one of the fields between `to_port` and `description` says from where.
pub const Ingress = struct {
    /// Null means `tcp`.
    ip_protocol: ?IpProtocol = null,
    /// For ICMP, the type of the message, or -1 for all types.
    from_port: ?i32 = null,
    /// For ICMP, the code of the message, or -1 for all codes.
    to_port: ?i32 = null,
    cidr_ip: ?[]const u8 = null,
    cidr_ipv6: ?[]const u8 = null,
    source_security_group: ?Handle(SecurityGroup) = null,
    source_prefix_list: ?Handle(prefix_list.PrefixList) = null,
    /// The ID of a list that no file declares, such as those of AWS.
    source_prefix_list_id: ?[]const u8 = null,
    /// The instances of the group itself.
    self: bool = false,
    description: ?[]const u8 = null,

    pub const rules = .{
        .from_port = Rule.custom,
        .to_port = Rule.custom,
        .cidr_ip = Rule.custom,
        .cidr_ipv6 = Rule.custom,
        .source_prefix_list_id = prefix_list.id_rule,
        .description = description_rule,
    };
    pub const group_field = "source_security_group";
    pub const list_field = "source_prefix_list";
};

/// Lets traffic out. Exactly one of the fields between `to_port` and `description` says to where.
pub const Egress = struct {
    /// Null means `tcp` when the rule has ports, and otherwise every protocol.
    ip_protocol: ?IpProtocol = null,
    /// For ICMP, the type of the message, or -1 for all types.
    from_port: ?i32 = null,
    /// For ICMP, the code of the message, or -1 for all codes.
    to_port: ?i32 = null,
    cidr_ip: ?[]const u8 = null,
    cidr_ipv6: ?[]const u8 = null,
    destination_security_group: ?Handle(SecurityGroup) = null,
    destination_prefix_list: ?Handle(prefix_list.PrefixList) = null,
    /// The ID of a list that no file declares, such as those of AWS.
    destination_prefix_list_id: ?[]const u8 = null,
    /// The instances of the group itself.
    self: bool = false,
    description: ?[]const u8 = null,

    pub const rules = .{
        .from_port = Rule.custom,
        .to_port = Rule.custom,
        .cidr_ip = Rule.custom,
        .cidr_ipv6 = Rule.custom,
        .destination_prefix_list_id = prefix_list.id_rule,
        .description = description_rule,
    };
    pub const group_field = "destination_security_group";
    pub const list_field = "destination_prefix_list";
};

/// AWS::EC2::SecurityGroup
pub const SecurityGroup = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    description: []const u8,
    ingress: []const Ingress,
    /// It has no default, because AWS opens all outgoing traffic of a group without this list.
    egress: []const Egress,
    tags: Tags = scope_module.no_tags,

    pub const Known = data_source.KnownSecurityGroup;
    pub const rules = .{
        .name = description_rule,
        .description = description_rule,
    };

    pub const id_rule = checks.id_rule("sg-");
    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };
    pub const parent = "vpc";

    pub fn check(group: SecurityGroup, scope: Scope) Error!void {
        if (std.ascii.eqlIgnoreCase(group.name, "default")) return scope.refuse("name", "each VPC already has a group with the name default", .{});
        if (std.ascii.startsWithIgnoreCase(group.name, "sg-")) return scope.refuse("name", "AWS keeps the names that start with sg-", .{});
        // AWS drops the spaces at the end, and castor would not find the group again.
        if (std.mem.endsWith(u8, group.name, " ")) return scope.refuse("name", "\"{s}\" ends with a space", .{group.name});
        for (group.ingress, 0..) |rule, index| {
            const element = scope.at(.{ .list = "ingress", .index = index });
            // Without this, a rule that forgets its ports would open every port.
            if (rule.from_port == null and rule.ip_protocol != .@"-1") {
                return element.fail("the rule needs from_port and to_port, or ip_protocol = \"-1\" for all traffic", .{});
            }
            try check_rule(group, element, rule, group.ingress[0..index]);
        }
        for (group.egress, 0..) |rule, index| try check_rule(group, scope.at(.{ .list = "egress", .index = index }), rule, group.egress[0..index]);
    }

    fn check_rule(group: SecurityGroup, scope: Scope, rule: anytype, earlier: []const @TypeOf(rule)) Error!void {
        const group_field = @TypeOf(rule).group_field;
        const list_field = @TypeOf(rule).list_field;
        try check_ports(scope, rule);
        const peers = [_]bool{ rule.cidr_ip != null, rule.cidr_ipv6 != null, @field(rule, group_field) != null, @field(rule, list_field) != null, @field(rule, list_field ++ "_id") != null, rule.self };
        if (std.mem.countScalar(bool, &peers, true) != 1) return scope.fail("the rule needs exactly one of cidr_ip, cidr_ipv6, " ++ group_field ++ ", " ++ list_field ++ ", " ++ list_field ++ "_id and self", .{});
        if (rule.cidr_ip) |text| _ = try checks.check_block(scope, "cidr_ip", text);
        if (rule.cidr_ipv6) |text| _ = try checks.check_ipv6_block(scope, "cidr_ipv6", text);
        if (@field(rule, group_field)) |other| try group.check_peer(scope, group_field, other);
        if (@field(rule, list_field)) |list| try checks.check_same_location(scope, group, list_field, list);
        for (earlier, 0..) |other, index| {
            if (allows_same(rule, other)) return scope.fail("{s}[{d}] allows the same", .{ scope.element.?.list, index });
        }
    }

    /// Refuses a group of another VPC, but not when a peering connection joins the two VPCs in one region.
    fn check_peer(group: SecurityGroup, scope: Scope, parameter: []const u8, handle: Handle(SecurityGroup)) Error!void {
        const other = scope.resources.get(handle);
        const is_same = data_source.is_same_vpc(scope.resources, group.vpc, other.vpc) orelse return data_source.wait_for_vpc(scope, parameter, group.vpc, other.vpc);
        if (is_same) return;
        const vpc = scope.resources.get(group.vpc);
        const other_vpc = scope.resources.get(other.vpc);
        const region = location.region_name_of(scope, group);
        const other_region = location.region_name_of(scope, other);
        const position = data_source.position_of(other.vpc) orelse data_source.position_of(group.vpc);
        if (VpcPeeringConnection.find(scope, group.vpc, other.vpc)) |connection| {
            scope.depend_on(connection);
        } else if (position == null or std.mem.eql(u8, region, other_region)) {
            if (position) |known| return scope.leave_unchecked(parameter, known, "vpc_peering_connection", .not_read);
            return scope.refuse(parameter, "{s} is in the VPC {s}, and the rule needs an earlier call of aws.vpc_peering_connection between {s} and {s}", .{ other.name, other_vpc.name, vpc.name, other_vpc.name });
        }
        if (!std.mem.eql(u8, region, other_region)) return scope.refuse(parameter, "{s} is in {s}, and a rule can name a group of a peer VPC only in {s}, the region of its own group", .{ other.name, other_region, region });
    }
};

/// Whether AWS takes two rules for the same one. Their descriptions can differ. Each rule has exactly one peer.
fn allows_same(a: anytype, b: @TypeOf(a)) bool {
    if (protocol_of(a) != protocol_of(b) or a.from_port != b.from_port or a.to_port != b.to_port or a.self != b.self) return false;
    if (a.cidr_ip) |block| return std.mem.eql(u8, block, b.cidr_ip orelse return false);
    if (a.cidr_ipv6) |block| return cidr.is_same_ipv6(block, b.cidr_ipv6 orelse return false);
    const group_field = @TypeOf(a).group_field;
    const list_field = @TypeOf(a).list_field;
    const id_field = list_field ++ "_id";
    if (@field(a, id_field)) |id| return std.mem.eql(u8, id, @field(b, id_field) orelse return false);
    return std.meta.eql(@field(a, group_field), @field(b, group_field)) and std.meta.eql(@field(a, list_field), @field(b, list_field));
}

/// The protocol of an `Ingress` or an `Egress`, with the default when it names none.
pub fn protocol_of(rule: anytype) IpProtocol {
    return rule.ip_protocol orelse if (rule.from_port == null) .@"-1" else .tcp;
}

fn check_ports(scope: Scope, rule: anytype) Error!void {
    if ((rule.from_port == null) != (rule.to_port == null)) return scope.fail("the rule needs both from_port and to_port", .{});
    const is_all = rule.ip_protocol == .@"-1";
    const from_port = rule.from_port orelse {
        if (rule.ip_protocol == null or is_all) return;
        return scope.fail("{t} needs from_port and to_port", .{rule.ip_protocol.?});
    };
    // AWS ignores the ports then, and opens all of them.
    if (is_all) return scope.fail("ip_protocol = \"-1\" takes no ports", .{});
    try check_port_range(scope, protocol_of(rule), from_port, rule.to_port.?);
}

/// Checks the ports of TCP and UDP, or the type and the code of ICMP. The caller refuses ports for all protocols.
pub fn check_port_range(scope: Scope, protocol: IpProtocol, from_port: i32, to_port: i32) Error!void {
    switch (protocol) {
        .icmp, .icmpv6 => return check_icmp(scope, from_port, to_port),
        .tcp, .udp, .@"-1" => {},
    }
    for ([_]i32{ from_port, to_port }, [_][]const u8{ "from_port", "to_port" }) |port, name| {
        if (port < 0 or port > limits.port.max) return scope.refuse(name, "{d} is not between 0 and {d}", .{ port, limits.port.max });
    }
    if (from_port > to_port) return scope.fail("from_port {d} is after to_port {d}", .{ from_port, to_port });
}

/// The two ports of a rule for ICMP are the type and the code of the messages.
fn check_icmp(scope: Scope, icmp_type: i32, icmp_code: i32) Error!void {
    if (icmp_type < -1 or icmp_type > limits.icmp_number_max) return scope.refuse("from_port", "{d} is not an ICMP type between 0 and {d}, or -1 for all types", .{ icmp_type, limits.icmp_number_max });
    if (icmp_code < -1 or icmp_code > limits.icmp_number_max) return scope.refuse("to_port", "{d} is not an ICMP code between 0 and {d}, or -1 for all codes", .{ icmp_code, limits.icmp_number_max });
    if (icmp_type == -1 and icmp_code != -1) return scope.refuse("to_port", "from_port = -1 is for all ICMP types, and needs to_port = -1", .{});
}
