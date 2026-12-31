//! The network interfaces of the fake EC2, and their attachments.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");
const resource_module = @import("resource.zig");

const Call = ec2_module.Call;
const Resource = resource_module.Resource;
const ResourceType = resource_module.ResourceType;
const Text = resource_module.Text;
const Writer = std.Io.Writer;

/// What a network interface has besides the fields of `Resource`.
pub const NetworkInterface = struct {
    /// The index in `Ec2.resources`.
    subnet: usize,
    private_ip_address: Text,
    security_groups: [limits.instance_groups_max]Text = undefined,
    security_groups_len: usize = 0,
    source_dest_check: bool = true,
    device_index: usize = 0,
    /// The API of AWS keeps the interface by default. CloudFormation does not.
    delete_on_termination: bool = false,
    attachment_status: []const u8 = "attached",
};

pub fn create_network_interface(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const subnet = call.find("SubnetId", .subnet) orelse return ResourceType.subnet.not_found_code();
    var interface: NetworkInterface = .{
        .subnet = call.index_of(subnet),
        .private_ip_address = .from(call.form.get(&buffer, "PrivateIpAddress", .{}) orelse "10.0.0.200"),
    };
    for (&interface.security_groups, 1..) |*group, number| {
        const id = call.form.get(&buffer, "SecurityGroupId.{d}", .{number}) orelse break;
        const known = call.ec2.find(id) orelse return ResourceType.@"security-group".not_found_code();
        if (known.vpc != subnet.vpc) return "InvalidParameterValue";
        group.* = .from(id);
        interface.security_groups_len = number;
    }
    const resource = call.add(.@"network-interface") orelse return "NetworkInterfaceLimitExceeded";
    resource.vpc = subnet.vpc;
    resource.description = .from(call.form.get(&buffer, "Description", .{}) orelse "");
    call.ec2.network_interfaces[call.index_of(resource)] = interface;
    return call.finish_create(resource, "networkInterface");
}

pub fn attach_network_interface(call: Call) Call.Result {
    const resource = call.find("NetworkInterfaceId", .@"network-interface") orelse return ResourceType.@"network-interface".not_found_code();
    const instance = call.find("InstanceId", .instance) orelse return ResourceType.instance.not_found_code();
    if (resource.instance != null) return "InvalidNetworkInterface.InUse";
    resource.instance = call.index_of(instance);
    resource.state = "in-use";
    call.ec2.network_interfaces[call.index_of(resource)].device_index = call.number("DeviceIndex") orelse return "MissingParameter";
    try call.writer.writeAll("<attachmentId>eni-attach-1</attachmentId>");
    return null;
}

pub fn describe_network_interfaces(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    if (std.mem.eql(u8, call.form.get(&buffer, "NetworkInterfaceId.{d}", .{1}) orelse "", "eni-first")) {
        // The network interface that AWS makes with an instance.
        try call.writer.writeAll("<networkInterfaceSet><item><networkInterfaceId>eni-first</networkInterfaceId><status>in-use</status>");
        try call.writer.writeAll("<attachment><attachmentId>eni-attach-first</attachmentId><deviceIndex>0</deviceIndex><status>attached</status></attachment></item></networkInterfaceSet>");
        return null;
    }
    return call.describe(.@"network-interface", "networkInterfaceSet", "NetworkInterfaceId.{d}");
}

/// Writes what a network interface has besides its tags.
pub fn write_network_interface(call: Call, resource: *const Resource) Writer.Error!void {
    const writer = call.writer;
    const resources = &call.ec2.resources;
    const interface = &call.ec2.network_interfaces[call.index_of(resource)];
    try writer.print("<networkInterfaceId>{s}</networkInterfaceId><status>{s}</status>", .{ resource.id.slice(), resource.state.? });
    try writer.print("<subnetId>{s}</subnetId><vpcId>{s}</vpcId>", .{ resources[interface.subnet].id.slice(), resources[resource.vpc.?].id.slice() });
    try writer.print("<description>{s}</description><privateIpAddress>{s}</privateIpAddress>", .{ resource.description.slice(), interface.private_ip_address.slice() });
    try writer.print("<sourceDestCheck>{}</sourceDestCheck><groupSet>", .{interface.source_dest_check});
    for (interface.security_groups[0..interface.security_groups_len]) |*group| {
        try writer.print("<item><groupId>{s}</groupId><groupName>group</groupName></item>", .{group.slice()});
    }
    try writer.writeAll("</groupSet>");
    const instance = resource.instance orelse return;
    try writer.print("<attachment><attachmentId>eni-attach-1</attachmentId><instanceId>{s}</instanceId>", .{resources[instance].id.slice()});
    try writer.print("<deviceIndex>{d}</deviceIndex><status>{s}</status>", .{ interface.device_index, interface.attachment_status });
    try writer.print("<deleteOnTermination>{}</deleteOnTermination></attachment>", .{interface.delete_on_termination});
}
