//! Compares the security groups of security_group.zig, and their rules, with those of AWS.
const cidr = @import("../../builtin/cidr.zig");
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const grouped_reader = @import("grouped_reader.zig");
const limits = @import("../../limits.zig");
const security_group = @import("security_group.zig");

const Actual = comparison.SecurityGroupRule;
const Comparison = comparison.Comparison;
const Differences = comparison.Differences;
const ec2 = aws.ec2;
const Region = grouped_reader.Region;
const State = comparison.State;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(SecurityGroup);
    // A rule can name another group, so castor needs the IDs of all groups first.
    try grouped_reader.each_group(reader, security_group.SecurityGroup, groups_max, RuleGroups(@TypeOf(reader)){ .reader = reader });
}

/// The security groups that one request asks for. A group has at most 60 rules for each direction, unless AWS raised the quota.
const groups_max = limits.different_security_group_rules_max / limits.list_elements_max;

pub const SecurityGroup = struct {
    pub const Declared = security_group.SecurityGroup;
    pub const Describe = ec2.DescribeSecurityGroups;
    pub const list = "security_groups";
    pub const id = "group_id";
    pub const id_prefix = .sg;
    pub const id_filter = "group-id";
    pub const vpc_filter = "vpc-id";

    pub fn own_name(actual: anytype) ?[]const u8 {
        return actual.group_name;
    }

    pub fn compare(reader: anytype, differences: Differences, declared: security_group.SecurityGroup, actual: anytype) !void {
        try differences.check_text("name", declared.name, actual.group_name, .replacement);
        try differences.check_text("description", declared.description, actual.description, .replacement);
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
    }
};

/// Reads and compares the rules of several groups.
fn RuleGroups(comptime Reader: type) type {
    return struct {
        reader: Reader,

        pub fn id_of(_: @This(), _: security_group.SecurityGroup, state: State) ?[]const u8 {
            return if (state == .found) state.found.id else null;
        }

        /// Groups with very many rules can need more pages or more memory than one list can have. Then it asks for each half of them.
        pub fn read(groups: @This(), region: Region, group_ids: []const []const u8) anyerror!void {
            const results = groups.reader.comparison;
            const start = results.security_group_rules.items.len;
            const texts_start = results.texts.items.len;
            return groups.read_at_once(region, group_ids) catch |err| {
                if (err != error.TooManyPages and err != error.TooManyResults) return err;
                if (group_ids.len == 1) return err;
                results.security_group_rules.shrinkRetainingCapacity(start);
                results.texts.shrinkRetainingCapacity(texts_start);
                const half = group_ids.len / 2;
                try groups.read(region, group_ids[0..half]);
                try groups.read(region, group_ids[half..]);
            };
        }

        fn read_at_once(groups: @This(), region: Region, group_ids: []const []const u8) !void {
            const reader = groups.reader;
            const results = reader.comparison;
            const start = results.security_group_rules.items.len;
            const texts_start = results.texts.items.len;
            try reader.each_page(region, ec2.DescribeSecurityGroupRules{
                .filters = &.{.{ .name = "group-id", .values = group_ids }},
            }, RulePage{ .comparison = results });
            const differences_start = results.differences.items.len;
            const kept = try compare_groups(reader, region, group_ids, results.security_group_rules.items[start..]);
            // No result uses the other rules, so the next groups can use their memory.
            results.security_group_rules.shrinkRetainingCapacity(start + kept);
            if (results.differences.items.len == differences_start) results.texts.shrinkRetainingCapacity(texts_start);
        }
    };
}

/// Moves the rules of the groups that differ to the start of `rules`, and returns how many there are.
fn compare_groups(reader: anytype, region: Region, group_ids: []const []const u8, rules: []Actual) !usize {
    std.mem.sort(Actual, rules, {}, is_before);
    var sorted_ids: [groups_max][]const u8 = undefined;
    @memcpy(sorted_ids[0..group_ids.len], group_ids);
    std.mem.sort([]const u8, sorted_ids[0..group_ids.len], {}, is_text_before);
    var kept: usize = 0;
    var next: usize = 0;
    for (sorted_ids[0..group_ids.len]) |group_id| {
        const first = next;
        while (next < rules.len and std.mem.eql(u8, rules[next].group_id, group_id)) next += 1;
        const index = find_group(reader, region, group_id);
        const declared = reader.resources.entries.items[index].as(security_group.SecurityGroup).?;
        const same = compare_rules(reader, group_id, declared, rules[first..next]);
        if (same.ingress and same.egress) continue;
        // `kept` is never after `first`, so this overwrites no group that comes later.
        const moved = rules[kept..][0 .. next - first];
        @memmove(moved, rules[first..next]);
        kept += moved.len;
        try add_differences(reader.comparison, &reader.comparison.states.items[index].found, same, moved);
    }
    // AWS gave a rule of a group that the request does not name.
    if (next != rules.len) return error.IncompleteAnswer;
    return kept;
}

/// The position in the `ResourceList` of the group that has the ID.
fn find_group(reader: anytype, region: Region, group_id: []const u8) usize {
    for (reader.resources.entries.items, reader.comparison.states.items, 0..) |*entry, state, index| {
        const declared = entry.as(security_group.SecurityGroup) orelse continue;
        if (state != .found or reader.region_of(declared).index != region.index) continue;
        if (std.mem.eql(u8, state.found.id.?, group_id)) return index;
    }
    // The ID comes from the same list.
    unreachable;
}

/// Whether AWS has the declared rules, for each direction.
const Same = struct { ingress: bool, egress: bool };

fn compare_rules(reader: anytype, group_id: []const u8, declared: security_group.SecurityGroup, rules: []const Actual) Same {
    const ingress_len = count_ingress(rules);
    return .{
        .ingress = has_same_rules(reader, group_id, declared.ingress, rules[0..ingress_len]),
        .egress = has_same_rules(reader, group_id, declared.egress, rules[ingress_len..]),
    };
}

fn add_differences(results: *Comparison, found: *State.Found, same: Same, rules: []const Actual) !void {
    const ingress_len = count_ingress(rules);
    const differences = try results.continue_differences(found.*);
    if (!same.ingress) try differences.add("ingress", .{ .security_group_rules = rules[0..ingress_len] }, .in_place);
    if (!same.egress) try differences.add("egress", .{ .security_group_rules = rules[ingress_len..] }, .in_place);
    found.differences = differences.all();
}

/// The rules of a group are in the order of `is_before`.
fn count_ingress(rules: []const Actual) usize {
    return for (rules, 0..) |rule, index| {
        if (rule.is_egress) break index;
    } else rules.len;
}

/// Copies the rules of a page out of the answer.
pub const RulePage = struct {
    comparison: *Comparison,

    pub fn take(page: RulePage, output: ec2.DescribeSecurityGroupRules.Output) !void {
        const results = page.comparison;
        for (output.security_group_rules) |rule| {
            results.security_group_rules.appendBounded(.{
                .id = try results.copy(rule.security_group_rule_id),
                .group_id = try results.copy(rule.group_id),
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

/// Puts the rules of a group together, with those for the incoming traffic first.
fn is_before(_: void, a: Actual, b: Actual) bool {
    return switch (std.mem.order(u8, a.group_id, b.group_id)) {
        .lt => true,
        .gt => false,
        .eq => !a.is_egress and b.is_egress,
    };
}

fn is_text_before(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// Whether AWS has the declared rules and no others. AWS has no two rules that allow the same, so the counts and one search
/// for each of its rules are enough. Two declared rules can be for one prefix list, which one of them names by its ID.
fn has_same_rules(reader: anytype, group_id: []const u8, declared: anytype, actual: []const Actual) bool {
    if (declared.len != actual.len) return false;
    for (actual) |candidate| {
        for (declared) |rule| {
            const peer = peer_of(reader, group_id, rule) orelse return false;
            if (is_same_rule(rule, peer, candidate)) break;
        } else return false;
    }
    return true;
}

/// Where the traffic of a rule comes from or goes to, or null when AWS does not have the group or the list.
pub fn peer_of(reader: anytype, group_id: []const u8, rule: anytype) ?Actual.Peer {
    const list_field = @TypeOf(rule).list_field;
    if (rule.self) return .{ .security_group_id = group_id };
    if (rule.cidr_ip) |block| return .{ .cidr_ip = block };
    if (rule.cidr_ipv6) |block| return .{ .cidr_ipv6 = block };
    if (@field(rule, list_field ++ "_id")) |id| return .{ .prefix_list_id = id };
    if (@field(rule, list_field)) |list| return .{ .prefix_list_id = reader.id_of(list) orelse return null };
    return .{ .security_group_id = reader.id_of(@field(rule, @TypeOf(rule).group_field).?) orelse return null };
}

pub fn is_same_rule(rule: anytype, peer: Actual.Peer, actual: Actual) bool {
    const protocol = security_group.protocol_of(rule);
    if (!std.mem.eql(u8, @tagName(protocol), actual.ip_protocol) or !is_same_peer(peer, actual.peer)) return false;
    if (!std.mem.eql(u8, rule.description orelse "", actual.description)) return false;
    // A rule for every protocol is for all ports.
    return protocol == .@"-1" or (rule.from_port.? == actual.from_port orelse -1 and rule.to_port.? == actual.to_port orelse -1);
}

fn is_same_peer(declared: Actual.Peer, actual: Actual.Peer) bool {
    if (std.meta.activeTag(declared) != std.meta.activeTag(actual)) return false;
    if (declared == .cidr_ipv6) return cidr.is_same_ipv6(declared.text(), actual.text());
    return std.mem.eql(u8, declared.text(), actual.text());
}
