//! Security groups: `aws_security_group`, and its rules `Ingress` and `Egress`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../limits.zig");
const network = @import("network.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// What AWS allows in a name and in a description, besides letters and digits.
const description_characters = "._-:/()#,@[]+=&;{}!$* ";

const description_rule: Rule = .{ .text = .{ .characters_max = limits.security_group_characters_max, .other_characters = description_characters } };
/// For `Ingress` and `Egress`.
const traffic_rules = .{
    // Port 0 is valid: a rule for all ports starts there.
    .from_port = Rule.custom,
    .to_port = Rule.custom,
    .cidr_ip = Rule.custom,
    .description = description_rule,
};

/// `-1` is AWS's word for every protocol.
pub const IpProtocol = enum { tcp, udp, @"-1" };

/// Lets traffic in. Exactly one of `cidr_ip`, `source_security_group` and `self` says from where.
pub const Ingress = struct {
    /// Null means `tcp`.
    ip_protocol: ?IpProtocol = null,
    from_port: ?u16 = null,
    to_port: ?u16 = null,
    cidr_ip: ?[]const u8 = null,
    source_security_group: ?Handle(SecurityGroup) = null,
    /// The instances of the group itself.
    self: bool = false,
    description: ?[]const u8 = null,

    pub const rules = traffic_rules;
    pub const group_field = "source_security_group";
};

/// Lets traffic out. Exactly one of `cidr_ip`, `destination_security_group` and `self` says to where.
pub const Egress = struct {
    /// Null means `tcp` when the rule has ports, and otherwise every protocol.
    ip_protocol: ?IpProtocol = null,
    from_port: ?u16 = null,
    to_port: ?u16 = null,
    cidr_ip: ?[]const u8 = null,
    destination_security_group: ?Handle(SecurityGroup) = null,
    /// The instances of the group itself.
    self: bool = false,
    description: ?[]const u8 = null,

    pub const rules = traffic_rules;
    pub const group_field = "destination_security_group";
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

    pub const rules = .{
        .name = description_rule,
        .description = description_rule,
    };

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
        try check_ports(scope, rule);
        const peer: ?Handle(SecurityGroup) = @field(rule, group_field);
        const peers = @as(u8, @intFromBool(rule.cidr_ip != null)) + @intFromBool(peer != null) + @intFromBool(rule.self);
        if (peers != 1) return scope.fail("the rule needs exactly one of cidr_ip, " ++ group_field ++ " and self", .{});
        if (rule.cidr_ip) |text| _ = try scope.check_block("cidr_ip", text);
        if (peer) |other| try scope.check_same_vpc(group, group_field, other);
        for (earlier, 0..) |other, index| {
            if (allows_same(rule, other)) return scope.fail("{s}[{d}] allows the same", .{ scope.element.?.list, index });
        }
    }
};

/// Whether AWS takes two rules for the same one. Their descriptions can differ.
fn allows_same(a: anytype, b: @TypeOf(a)) bool {
    if (protocol_of(a) != protocol_of(b) or a.from_port != b.from_port or a.to_port != b.to_port or a.self != b.self) return false;
    if (a.cidr_ip) |block| return std.mem.eql(u8, block, b.cidr_ip orelse return false);
    const group_field = @TypeOf(a).group_field;
    return std.meta.eql(@field(a, group_field), @field(b, group_field));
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
    if (from_port > rule.to_port.?) return scope.fail("from_port {d} is after to_port {d}", .{ from_port, rule.to_port.? });
}
