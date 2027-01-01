//! What `castor adopt` takes from the security groups of AWS. network_adoption.zig says what each type declares.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const draft_module = @import("../../adopt/draft.zig");
const security_group = @import("security_group.zig");
const security_group_comparison = @import("security_group_comparison.zig");

const Argument = draft_module.Argument;
const Draft = draft_module.Draft;
const KnownElement = aws.unknown_elements.KnownElement;
const Resource = draft_module.Resource;
const Rule = comparison.SecurityGroupRule;
const ec2 = aws.ec2;

pub const SecurityGroup = struct {
    pub const Kind = security_group_comparison.SecurityGroup;

    pub const known = [_]KnownElement{
        .{ .path = "groupId" },
        .{ .path = "securityGroupArn" },
        .{ .path = "ownerId" },
        .{ .path = "groupName" },
        .{ .path = "groupDescription" },
        .{ .path = "vpcId" },
        .{ .path = "tagSet" },
        // The requests for the rules give these with more detail.
        .{ .path = "ipPermissions" },
        .{ .path = "ipPermissionsEgress" },
        // The progress of a change of `maxRules`, which castor reports.
        .{ .path = "maxRulesUpdate" },
    };

    const known_of_rules = [_]KnownElement{
        .{ .path = "securityGroupRuleId" },
        .{ .path = "securityGroupRuleArn" },
        .{ .path = "groupId" },
        .{ .path = "groupOwnerId" },
        .{ .path = "isEgress" },
        .{ .path = "ipProtocol" },
        .{ .path = "fromPort" },
        .{ .path = "toPort" },
        .{ .path = "cidrIpv4" },
        .{ .path = "cidrIpv6" },
        .{ .path = "prefixListId" },
        .{ .path = "description" },
        // The ID says all that castor needs.
        .{ .path = "referencedGroupInfo" },
    };

    pub fn fill(reader: anytype, resource: *Resource, actual: anytype) !void {
        const name = actual.group_name orelse return error.IncompleteAnswer;
        resource.name = try reader.keep(name);
        resource.has_fixed_name = true;
        if (std.mem.eql(u8, name, "default")) resource.leave_out(.default_security_group, "");
        resource.add("vpc", .{ .reference = try reader.keep(actual.vpc_id orelse return error.IncompleteAnswer) });
        resource.add("description", .{ .text = try reader.keep(actual.description orelse "") });
    }

    pub fn finish(reader: anytype, resource: *Resource) !void {
        const scratch = reader.comparison;
        scratch.security_group_rules.clearRetainingCapacity();
        scratch.texts.clearRetainingCapacity();
        try reader.each_page(ec2.DescribeSecurityGroupRules{
            .filters = &.{.{ .name = "group-id", .values = &.{resource.id} }},
        }, RulePage(@TypeOf(reader)){ .reader = reader, .resource = reader.draft.index_of(resource) });
        const rules = scratch.security_group_rules.items;
        // AWS gives the rules in any order, and a second run must write the same file.
        std.mem.sort(Rule, rules, {}, is_before);
        const ingress_len = for (rules, 0..) |rule, index| {
            if (rule.is_egress) break index;
        } else rules.len;
        try add_rules(reader.draft, resource, security_group.Ingress, "ingress", rules[0..ingress_len]);
        try add_rules(reader.draft, resource, security_group.Egress, "egress", rules[ingress_len..]);
    }
};

fn RulePage(comptime Reader: type) type {
    return struct {
        reader: Reader,
        /// The position of the group in the draft.
        resource: u32,

        pub fn take(page: @This(), output: ec2.DescribeSecurityGroupRules.Output) !void {
            const rules: security_group_comparison.RulePage = .{ .comparison = page.reader.comparison };
            try rules.take(output);
            const list = &page.reader.memory.page;
            list.clearRetainingCapacity();
            list.appendNTimesBounded(page.resource, output.security_group_rules.len) catch return error.TooManyResults;
            try page.reader.report_unknown(ec2.DescribeSecurityGroupRules.Output, "security_group_rules", &SecurityGroup.known_of_rules, list.items, "securityGroupRuleSet.");
        }
    };
}

fn is_before(_: void, a: Rule, b: Rule) bool {
    if (a.is_egress != b.is_egress) return b.is_egress;
    const protocols = std.mem.order(u8, a.ip_protocol, b.ip_protocol);
    if (protocols != .eq) return protocols == .lt;
    const a_ports = .{ a.from_port orelse -1, a.to_port orelse -1 };
    const b_ports = .{ b.from_port orelse -1, b.to_port orelse -1 };
    if (a_ports[0] != b_ports[0]) return a_ports[0] < b_ports[0];
    if (a_ports[1] != b_ports[1]) return a_ports[1] < b_ports[1];
    return std.mem.lessThan(u8, a.peer.text(), b.peer.text());
}

fn add_rules(draft: *Draft, resource: *Resource, comptime Type: type, parameter: []const u8, rules: []const Rule) !void {
    const start = draft.records.items.len;
    for (rules) |rule| {
        const protocol = std.meta.stringToEnum(security_group.IpProtocol, rule.ip_protocol) orelse
            return resource.leave_out(.not_supported, try draft.print("It has a rule for the protocol {s}, and castor has only tcp, udp, icmp, icmpv6 and -1", .{rule.ip_protocol}));
        const arguments_start = draft.arguments.items.len;
        try add_arguments(draft, resource, Type, protocol, rule);
        draft.records.appendBounded(.{ .function = if (Type == security_group.Ingress) "Ingress" else "Egress", .arguments = draft.arguments.items[arguments_start..] }) catch return error.TooManyResults;
    }
    resource.add(parameter, .{ .records = draft.records.items[start..] });
}

fn add_arguments(draft: *Draft, resource: *const Resource, comptime Type: type, protocol: security_group.IpProtocol, rule: Rule) !void {
    // A rule without a protocol is for TCP when it has ports, and for all traffic when it has none.
    if (protocol != .tcp and protocol != .@"-1") try add_argument(draft, "ip_protocol", .{ .text = @tagName(protocol) });
    if (protocol != .@"-1") {
        try add_argument(draft, "from_port", .{ .number = rule.from_port orelse -1 });
        try add_argument(draft, "to_port", .{ .number = rule.to_port orelse -1 });
    }
    switch (rule.peer) {
        .cidr_ip => |block| try add_argument(draft, "cidr_ip", .{ .text = try draft.copy(block) }),
        .cidr_ipv6 => |block| try add_argument(draft, "cidr_ipv6", .{ .text = try draft.copy(block) }),
        .prefix_list_id => |id| try add_argument(draft, Type.list_field ++ "_id", .{ .text = try draft.copy(id) }),
        .security_group_id => |id| if (std.mem.eql(u8, id, resource.id)) try add_argument(draft, "self", .{ .boolean = true }) else try add_argument(draft, Type.group_field, .{ .reference = try draft.copy(id) }),
    }
    if (rule.description.len > 0) try add_argument(draft, "description", .{ .text = try draft.copy(rule.description) });
}

fn add_argument(draft: *Draft, name: []const u8, value: draft_module.Value) !void {
    draft.arguments.appendBounded(Argument{ .name = name, .value = value }) catch return error.TooManyResults;
}
