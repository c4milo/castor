//! The instances of the fake EC2, and its elastic IPs.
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

/// What an instance has besides the fields of `Resource`.
pub const Instance = struct {
    image_id: Text,
    type: Text,
    /// The index in `Ec2.resources`.
    subnet: usize,
    security_groups: [limits.instance_groups_max]Text = undefined,
    security_groups_len: usize = 0,
    profile_arn: ?Text = null,
    /// In base64, as the request has it.
    user_data: ?Text = null,
    /// Whether an answer about the user data has an empty element when there is none.
    has_empty_user_data: bool = true,
    disable_api_termination: bool = false,
};

pub fn run_instances(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const subnet = call.find("SubnetId", .subnet) orelse return ResourceType.subnet.not_found_code();
    const subnet_index = call.index_of(subnet);
    var instance: Instance = .{
        .image_id = .from(call.form.get(&buffer, "ImageId", .{}) orelse return "MissingParameter"),
        .type = .from(call.form.get(&buffer, "InstanceType", .{}) orelse return "MissingParameter"),
        .subnet = subnet_index,
        .disable_api_termination = call.flag("DisableApiTermination") orelse false,
    };
    for (&instance.security_groups, 1..) |*group, number| {
        const id = call.form.get(&buffer, "SecurityGroupId.{d}", .{number}) orelse break;
        const known = call.ec2.find(id) orelse return ResourceType.@"security-group".not_found_code();
        if (known.vpc != subnet.vpc) return "InvalidParameter";
        group.* = .from(id);
        instance.security_groups_len = number;
    }
    if (call.form.get(&buffer, "IamInstanceProfile.Name", .{})) |name| {
        var arn: [256]u8 = undefined;
        instance.profile_arn = .from(std.fmt.bufPrint(&arn, "arn:aws:iam::111122223333:instance-profile/{s}", .{name}) catch return "InvalidParameterValue");
    }
    if (call.form.get(&buffer, "UserData", .{})) |text| instance.user_data = .from(text);
    const resource = call.add(.instance) orelse return "InstanceLimitExceeded";
    resource.vpc = subnet.vpc;
    resource.state = "running";
    call.ec2.instances[call.index_of(resource)] = instance;
    if (call.add_tags(resource)) |code| return code;
    try write_reservation(call, resource);
    return null;
}

pub fn describe_instances(call: Call) Call.Result {
    return call.describe(.instance, "reservationSet", "InstanceId.{d}");
}

pub fn describe_instance_attribute(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const resource = call.find("InstanceId", .instance) orelse return ResourceType.instance.not_found_code();
    const instance = &call.ec2.instances[call.index_of(resource)];
    const attribute = call.form.get(&buffer, "Attribute", .{}) orelse return "MissingParameter";
    try call.writer.print("<instanceId>{s}</instanceId>", .{resource.id.slice()});
    if (std.mem.eql(u8, attribute, "disableApiTermination")) {
        try call.writer.print("<disableApiTermination><value>{}</value></disableApiTermination>", .{instance.disable_api_termination});
    } else if (!std.mem.eql(u8, attribute, "userData")) {
        return "InvalidParameterValue";
    } else if (instance.user_data) |*text| {
        try call.writer.print("<userData><value>{s}</value></userData>", .{text.slice()});
    } else if (instance.has_empty_user_data) try call.writer.writeAll("<userData/>");
    return null;
}

/// Writes a reservation with one instance.
pub fn write_reservation(call: Call, resource: *const Resource) Writer.Error!void {
    const writer = call.writer;
    const instance = &call.ec2.instances[call.index_of(resource)];
    try writer.print("<reservationId>r-1</reservationId><ownerId>111122223333</ownerId><groupSet/><instancesSet><item><instanceId>{s}</instanceId>", .{resource.id.slice()});
    try writer.print("<imageId>{s}</imageId><instanceState><code>16</code><name>{s}</name></instanceState>", .{ instance.image_id.slice(), resource.state.? });
    try writer.print("<instanceType>{s}</instanceType>", .{instance.type.slice()});
    // A terminated instance has no network.
    if (!std.mem.eql(u8, resource.state.?, "terminated")) {
        const resources = &call.ec2.resources;
        try writer.print("<subnetId>{s}</subnetId><vpcId>{s}</vpcId><groupSet>", .{ resources[instance.subnet].id.slice(), resources[resource.vpc.?].id.slice() });
        for (instance.security_groups[0..instance.security_groups_len]) |*group| {
            try writer.print("<item><groupId>{s}</groupId><groupName>group</groupName></item>", .{group.slice()});
        }
        try writer.writeAll("</groupSet>");
        // AWS makes the first network interface with the instance. The other one is on a second network card, and comes first here.
        try writer.writeAll("<networkInterfaceSet><item><networkInterfaceId>eni-second-card</networkInterfaceId><attachment><deviceIndex>0</deviceIndex><networkCardIndex>1</networkCardIndex></attachment></item><item><networkInterfaceId>eni-first</networkInterfaceId><attachment><deviceIndex>0</deviceIndex><networkCardIndex>0</networkCardIndex></attachment></item></networkInterfaceSet>");
    }
    if (instance.profile_arn) |*arn| try writer.print("<iamInstanceProfile><arn>{s}</arn><id>AIPA1</id></iamInstanceProfile>", .{arn.slice()});
    try xml.write_tags(writer, resource);
    try writer.writeAll("</item></instancesSet>");
}

pub fn allocate_address(call: Call) Call.Result {
    const address = call.add(.@"elastic-ip") orelse return "AddressLimitExceeded";
    if (call.add_tags(address)) |code| return code;
    try call.writer.print("<publicIp>198.51.100.1</publicIp><domain>vpc</domain><allocationId>{s}</allocationId>", .{address.id.slice()});
    return null;
}

pub fn associate_address(call: Call) Call.Result {
    const address = call.find("AllocationId", .@"elastic-ip") orelse return ResourceType.@"elastic-ip".not_found_code();
    const instance = call.find("InstanceId", .instance);
    const interface = call.find("NetworkInterfaceId", .@"network-interface");
    if ((instance == null) == (interface == null)) return "InvalidParameterCombination";
    if ((address.instance != null or address.network_interface != null) and !(call.flag("AllowReassociation") orelse true)) return "Resource.AlreadyAssociated";
    address.instance = if (instance) |resource| call.index_of(resource) else null;
    address.network_interface = if (interface) |resource| call.index_of(resource) else null;
    try call.writer.writeAll("<return>true</return><associationId>eipassoc-1</associationId>");
    return null;
}

pub fn describe_addresses(call: Call) Call.Result {
    // AWS has no pages for this list.
    if (call.number("MaxResults") != null) return "UnknownParameter";
    return call.describe(.@"elastic-ip", "addressesSet", "AllocationId.{d}");
}

/// Writes what an elastic IP has besides its tags.
pub fn write_address(call: Call, address: *const Resource) Writer.Error!void {
    try call.writer.print("<publicIp>198.51.100.1</publicIp><allocationId>{s}</allocationId><domain>vpc</domain>{s}", .{ address.id.slice(), address.xml.slice() });
    const resources = &call.ec2.resources;
    const instance = if (address.network_interface) |interface| resources[interface].instance else address.instance;
    if (instance) |index| try call.writer.print("<instanceId>{s}</instanceId>", .{resources[index].id.slice()}) else try call.writer.writeAll("<instanceId/>");
    if (address.instance == null and address.network_interface == null) return;
    const interface_id = if (address.network_interface) |interface| resources[interface].id.slice() else "eni-first";
    try call.writer.print("<networkInterfaceId>{s}</networkInterfaceId><associationId>eipassoc-1</associationId>", .{interface_id});
}
