//! Compares the security groups of security_group.zig, and their rules, with those of AWS.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const security_group = @import("security_group.zig");

const Actual = comparison.SecurityGroupRule;
const Comparison = comparison.Comparison;
const Differences = comparison.Differences;
const ec2 = aws.ec2;
const Groups = []const alondra.Handle(security_group.SecurityGroup);

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(SecurityGroup);
    // A rule can name another group, so castor needs the IDs of all groups first.
    for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
        const declared = entry.as(security_group.SecurityGroup) orelse continue;
        if (state.* == .found) try compare_rules(reader, declared, &state.found);
    }
}

const SecurityGroup = struct {
    pub const Declared = security_group.SecurityGroup;
    pub const Describe = ec2.DescribeSecurityGroups;
    pub const list = "security_groups";
    pub const id = "group_id";

    pub fn compare(reader: anytype, differences: Differences, declared: security_group.SecurityGroup, actual: anytype) !void {
        try differences.check_text("name", declared.name, actual.group_name, .replacement);
        try differences.check_text("description", declared.description, actual.description, .replacement);
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
    }
};

fn compare_rules(reader: anytype, declared: security_group.SecurityGroup, found: *comparison.State.Found) !void {
    const results = reader.comparison;
    const start = results.security_group_rules.items.len;
    const texts_start = results.texts.items.len;
    const group_id = found.id.?;
    try reader.each_page(reader.region_of(declared), ec2.DescribeSecurityGroupRules{
        .filters = &.{.{ .name = "group-id", .values = &.{group_id} }},
    }, RulePage{ .comparison = results });
    const rules = results.security_group_rules.items[start..];
    std.mem.sort(Actual, rules, {}, is_before);
    const ingress_len = for (rules, 0..) |rule, index| {
        if (rule.is_egress) break index;
    } else rules.len;
    const has_same_ingress = has_same_rules(reader, group_id, declared.ingress, rules[0..ingress_len]);
    const has_same_egress = has_same_rules(reader, group_id, declared.egress, rules[ingress_len..]);
    if (has_same_ingress and has_same_egress) {
        // No result uses these rules, so the next group can use their memory.
        results.security_group_rules.shrinkRetainingCapacity(start);
        results.texts.shrinkRetainingCapacity(texts_start);
        return;
    }
    const differences = try results.continue_differences(found.*);
    if (!has_same_ingress) try differences.add("ingress", .{ .security_group_rules = rules[0..ingress_len] }, .in_place);
    if (!has_same_egress) try differences.add("egress", .{ .security_group_rules = rules[ingress_len..] }, .in_place);
    found.differences = differences.all();
}

/// Copies the rules of a page out of the answer.
const RulePage = struct {
    comparison: *Comparison,

    pub fn take(page: RulePage, output: ec2.DescribeSecurityGroupRules.Output) !void {
        const results = page.comparison;
        for (output.security_group_rules) |rule| {
            results.security_group_rules.appendBounded(.{
                .id = try results.copy(rule.security_group_rule_id),
                .is_egress = rule.is_egress,
                .ip_protocol = try results.copy(rule.ip_protocol),
                .from_port = rule.from_port,
                .to_port = rule.to_port,
                .peer = try copy_peer(results, rule),
                .description = try results.copy(rule.description orelse ""),
            }) catch return error.TooManyResults;
        }
    }
};

fn copy_peer(results: *Comparison, rule: anytype) !Actual.Peer {
    if (rule.cidr_ipv4) |block| return .{ .cidr_ip = try results.copy(block) };
    if (rule.cidr_ipv6) |block| return .{ .cidr_ipv6 = try results.copy(block) };
    if (rule.prefix_list_id) |id| return .{ .prefix_list_id = try results.copy(id) };
    const group = rule.referenced_group_info orelse return error.IncompleteAnswer;
    return .{ .security_group_id = try results.copy(group.group_id orelse return error.IncompleteAnswer) };
}

fn is_before(_: void, a: Actual, b: Actual) bool {
    return !a.is_egress and b.is_egress;
}

/// Whether AWS has the declared rules and no others. Neither side has two rules that allow the same, so the counts and one
/// search for each declared rule are enough.
fn has_same_rules(reader: anytype, group_id: []const u8, declared: anytype, actual: []const Actual) bool {
    if (declared.len != actual.len) return false;
    for (declared) |rule| {
        const peer = peer_of(reader, group_id, rule) orelse return false;
        for (actual) |candidate| {
            if (is_same_rule(rule, peer, candidate)) break;
        } else return false;
    }
    return true;
}

/// The block or the ID of the group in a rule, or null when AWS does not have the group.
fn peer_of(reader: anytype, group_id: []const u8, rule: anytype) ?[]const u8 {
    if (rule.self) return group_id;
    return rule.cidr_ip orelse reader.id_of(@field(rule, @TypeOf(rule).group_field).?);
}

fn is_same_rule(rule: anytype, peer: []const u8, actual: Actual) bool {
    const protocol = security_group.protocol_of(rule);
    if (!std.mem.eql(u8, @tagName(protocol), actual.ip_protocol) or !std.mem.eql(u8, peer, actual.peer.text())) return false;
    if (!std.mem.eql(u8, rule.description orelse "", actual.description)) return false;
    // A rule for every protocol is for all ports.
    return protocol == .@"-1" or (rule.from_port.? == actual.from_port and rule.to_port.? == actual.to_port);
}

/// Compares the groups that a resource names, such as those of an instance.
pub fn check_security_groups(reader: anytype, differences: Differences, declared: Groups, actual: anytype) !void {
    if (try has_same_groups(reader, declared, actual)) return;
    const results = differences.comparison;
    const start = results.ids.items.len;
    for (actual) |group| {
        results.ids.appendBounded(try results.copy(group.group_id.?)) catch return error.TooManyResults;
    }
    try differences.add("security_groups", .{ .ids = results.ids.items[start..] }, .in_place);
}

/// Whether AWS has the declared groups and no others, in any order. Neither side has a group twice.
fn has_same_groups(reader: anytype, declared: Groups, actual: anytype) !bool {
    var known: usize = 0;
    for (actual) |group| {
        const group_id = group.group_id orelse return error.IncompleteAnswer;
        for (declared) |handle| {
            known += @intFromBool(std.mem.eql(u8, reader.id_of(handle) orelse continue, group_id));
        }
    }
    return known == actual.len and known == declared.len;
}
