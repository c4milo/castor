//! The security groups of the fake EC2, with their rules.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");
const resource_module = @import("resource.zig");
const xml = @import("ec2_xml.zig");

const Call = ec2_module.Call;
const Resource = resource_module.Resource;
const ResourceType = resource_module.ResourceType;
const Text = resource_module.Text;
const Writer = std.Io.Writer;

pub const Rule = struct {
    /// The index of the group in `Ec2.resources`.
    group: usize,
    is_egress: bool,
    protocol: Text,
    from_port: i32,
    to_port: i32,
    peer: Peer,
    /// Empty when the rule has none.
    description: Text = .{},

    pub const Peer = union(enum) { block: Text, block_ipv6: Text, group: Text, prefix_list: Text };
};

pub const Rules = struct {
    rules: [limits.resources_max]Rule = undefined,
    len: usize = 0,

    pub fn add(all: *Rules, rule: Rule) bool {
        if (all.len == all.rules.len) return false;
        all.rules[all.len] = rule;
        all.len += 1;
        return true;
    }

    /// Removes the rules for outgoing traffic, as `RevokeSecurityGroupEgress` does.
    pub fn remove_egress(all: *Rules, group: usize) void {
        var kept: usize = 0;
        for (all.rules[0..all.len]) |rule| {
            if (rule.group == group and rule.is_egress) continue;
            all.rules[kept] = rule;
            kept += 1;
        }
        all.len = kept;
    }
};

pub fn create_security_group(call: Call) Call.Result {
    const vpc_index = call.index_of(call.find("VpcId", .vpc) orelse return ResourceType.vpc.not_found_code());
    var name_buffer: Call.Buffer = undefined;
    const name = call.form.get(&name_buffer, "GroupName", .{}) orelse return "MissingParameter";
    var description_buffer: Call.Buffer = undefined;
    const description = call.form.get(&description_buffer, "GroupDescription", .{}) orelse return "MissingParameter";
    const group = call.add(.@"security-group") orelse return "SecurityGroupLimitExceeded";
    group.vpc = vpc_index;
    group.group_name = .from(name);
    group.description = .from(description);
    if (call.add_tags(group)) |code| return code;
    // AWS opens all outgoing traffic of a new group.
    if (!call.ec2.rules.add(.{ .group = call.index_of(group), .is_egress = true, .protocol = .from("-1"), .from_port = -1, .to_port = -1, .peer = .{ .block = .from("0.0.0.0/0") } })) return "RulesPerSecurityGroupLimitExceeded";
    try call.writer.print("<return>true</return><groupId>{s}</groupId>", .{group.id.slice()});
    return null;
}

pub fn authorize_ingress(call: Call) Call.Result {
    return authorize(call, false);
}

pub fn authorize_egress(call: Call) Call.Result {
    return authorize(call, true);
}

/// Adds the first peer of each permission.
fn authorize(call: Call, is_egress: bool) Call.Result {
    const group = call.index_of(call.find("GroupId", .@"security-group") orelse return ResourceType.@"security-group".not_found_code());
    const rules = &call.ec2.rules;
    const first = rules.len;
    for (1..limits.list_max + 1) |number| {
        var protocol_buffer: Call.Buffer = undefined;
        const protocol = call.form.get(&protocol_buffer, "IpPermissions.{d}.IpProtocol", .{number}) orelse break;
        var peer_buffer: Call.Buffer = undefined;
        const block = call.form.get(&peer_buffer, "IpPermissions.{d}.IpRanges.1.CidrIp", .{number});
        const peer: Rule.Peer = if (block) |text| .{ .block = .from(text) } else .{ .group = .from(call.form.get(&peer_buffer, "IpPermissions.{d}.Groups.1.GroupId", .{number}) orelse return "MissingParameter") };
        const name = if (block == null) "Groups" else "IpRanges";
        var description_buffer: Call.Buffer = undefined;
        const description = call.form.get(&description_buffer, "IpPermissions.{d}.{s}.1.Description", .{ number, name }) orelse "";
        const is_added = rules.add(.{
            .group = group,
            .is_egress = is_egress,
            .protocol = .from(protocol),
            .from_port = call.port("IpPermissions.{d}.FromPort", number),
            .to_port = call.port("IpPermissions.{d}.ToPort", number),
            .peer = peer,
            .description = .from(description),
        });
        if (!is_added) return "RulesPerSecurityGroupLimitExceeded";
    }
    try call.writer.writeAll("<return>true</return><securityGroupRuleSet>");
    for (first..rules.len) |index| try write_rule(call, index);
    try call.writer.writeAll("</securityGroupRuleSet>");
    return null;
}

pub fn describe_security_groups(call: Call) Call.Result {
    return call.describe(.@"security-group", "securityGroupInfo", "GroupId.{d}");
}

/// Takes the filter `group-id` with one value. The token of the next page is the index of a rule.
pub fn describe_security_group_rules(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const name = call.form.get(&buffer, "Filter.1.Name", .{}) orelse return "MissingParameter";
    if (!std.mem.eql(u8, name, "group-id")) return "InvalidParameterValue";
    if (call.form.get(&buffer, "Filter.1.Value.1", .{}) == null) return "MissingParameter";
    const max_results = @min(call.number("MaxResults") orelse limits.page_max, call.ec2.page_max);
    var place = call.number("NextToken") orelse 0;
    var written: usize = 0;
    const rules = &call.ec2.rules;
    try call.writer.writeAll("<securityGroupRuleSet>");
    while (place < rules.len and written < max_results) : (place += 1) {
        if (!is_wanted_group(call, rules.rules[place].group)) continue;
        try write_rule(call, place);
        written += 1;
    }
    try call.writer.writeAll("</securityGroupRuleSet>");
    if (place < rules.len) try call.writer.print("<nextToken>{d}</nextToken>", .{place});
    return null;
}

/// Whether the filter of the request has the ID of the group at this index of `Ec2.resources`. An unknown ID is no error.
fn is_wanted_group(call: Call, group: usize) bool {
    var buffer: Call.Buffer = undefined;
    for (1..limits.list_max + 1) |number| {
        const id = call.form.get(&buffer, "Filter.1.Value.{d}", .{number}) orelse return false;
        if (std.mem.eql(u8, id, call.ec2.resources[group].id.slice())) return true;
    }
    return false;
}

/// Writes what a group has besides its tags. `vpc` is its VPC.
pub fn write_group(writer: *Writer, group: *const Resource, vpc: *const Resource) Writer.Error!void {
    try writer.print("<ownerId>111122223333</ownerId><groupId>{s}</groupId><groupName>", .{group.id.slice()});
    try xml.write_text(writer, group.group_name.slice());
    try writer.writeAll("</groupName><groupDescription>");
    try xml.write_text(writer, group.description.slice());
    try writer.print("</groupDescription><vpcId>{s}</vpcId><ipPermissions/><ipPermissionsEgress/>", .{vpc.id.slice()});
}

fn write_rule(call: Call, index: usize) Writer.Error!void {
    const rule = &call.ec2.rules.rules[index];
    const writer = call.writer;
    const group_id = call.ec2.resources[rule.group].id.slice();
    try writer.print("<item><securityGroupRuleId>sgr-{x:0>17}</securityGroupRuleId><groupId>{s}</groupId><groupOwnerId>111122223333</groupOwnerId><isEgress>{}</isEgress>", .{ index + 1, group_id, rule.is_egress });
    try writer.print("<ipProtocol>{s}</ipProtocol><fromPort>{d}</fromPort><toPort>{d}</toPort>", .{ rule.protocol.slice(), rule.from_port, rule.to_port });
    switch (rule.peer) {
        .block => |*text| try writer.print("<cidrIpv4>{s}</cidrIpv4>", .{text.slice()}),
        .block_ipv6 => |*text| try writer.print("<cidrIpv6>{s}</cidrIpv6>", .{text.slice()}),
        .group => |*text| try writer.print("<referencedGroupInfo><groupId>{s}</groupId><userId>111122223333</userId></referencedGroupInfo>", .{text.slice()}),
        .prefix_list => |*text| try writer.print("<prefixListId>{s}</prefixListId>", .{text.slice()}),
    }
    if (rule.description.len > 0) {
        try writer.writeAll("<description>");
        try xml.write_text(writer, rule.description.slice());
        try writer.writeAll("</description>");
    }
    try writer.writeAll("<tagSet/></item>");
}
