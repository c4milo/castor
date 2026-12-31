//! The volumes of the fake EC2, and their attachments.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const resource_module = @import("resource.zig");

const Call = ec2_module.Call;
const Resource = resource_module.Resource;
const ResourceType = resource_module.ResourceType;
const Text = resource_module.Text;
const Writer = std.Io.Writer;

/// What a volume has besides the fields of `Resource`.
pub const Volume = struct {
    size: usize,
    type: Text,
    iops: usize,
    /// Only a gp3 volume has it.
    throughput: ?usize,
    encrypted: bool,
    device: Text = .{},
    attachment_state: []const u8 = "attached",
    /// Another instance that has the volume at the same time. An answer has it first.
    other_instance: ?usize = null,
};

pub fn create_volume(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    var type_buffer: Call.Buffer = undefined;
    const zone = call.form.get(&buffer, "AvailabilityZone", .{}) orelse return "MissingParameter";
    const volume_type = call.form.get(&type_buffer, "VolumeType", .{}) orelse "gp2";
    const is_gp3 = std.mem.eql(u8, volume_type, "gp3");
    const size = call.number("Size") orelse return "MissingParameter";
    const resource = call.add(.volume) orelse return "VolumeLimitExceeded";
    resource.availability_zone = .from(zone);
    call.ec2.volumes[call.index_of(resource)] = .{
        .size = size,
        .type = .from(volume_type),
        // AWS computes the IOPS of a gp2 volume from its size.
        .iops = call.number("Iops") orelse if (is_gp3) 3000 else @max(100, 3 * size),
        .throughput = if (is_gp3) call.number("Throughput") orelse 125 else null,
        .encrypted = call.flag("Encrypted") orelse false,
    };
    if (call.add_tags(resource)) |code| return code;
    try call.write(resource);
    return null;
}

pub fn attach_volume(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const resource = call.find("VolumeId", .volume) orelse return ResourceType.volume.not_found_code();
    const instance = call.find("InstanceId", .instance) orelse return ResourceType.instance.not_found_code();
    const device = call.form.get(&buffer, "Device", .{}) orelse return "MissingParameter";
    if (resource.instance != null) return "VolumeInUse";
    const subnet = call.ec2.instances[call.index_of(instance)].subnet;
    if (!std.mem.eql(u8, resource.availability_zone.slice(), call.ec2.resources[subnet].availability_zone.slice())) return "InvalidVolume.ZoneMismatch";
    resource.instance = call.index_of(instance);
    resource.state = "in-use";
    call.ec2.volumes[call.index_of(resource)].device = .from(device);
    try write_attachment(call, resource, resource.instance.?);
    return null;
}

pub fn describe_volumes(call: Call) Call.Result {
    return call.describe(.volume, "volumeSet", "VolumeId.{d}");
}

/// Writes what a volume has besides its tags.
pub fn write_volume(call: Call, resource: *const Resource) Writer.Error!void {
    const writer = call.writer;
    const volume = &call.ec2.volumes[call.index_of(resource)];
    try writer.print("<volumeId>{s}</volumeId><size>{d}</size><snapshotId/>", .{ resource.id.slice(), volume.size });
    try writer.print("<availabilityZone>{s}</availabilityZone><status>{s}</status>", .{ resource.availability_zone.slice(), resource.state.? });
    try writer.print("<volumeType>{s}</volumeType><iops>{d}</iops><encrypted>{}</encrypted>", .{ volume.type.slice(), volume.iops, volume.encrypted });
    if (volume.throughput) |throughput| try writer.print("<throughput>{d}</throughput>", .{throughput});
    if (resource.instance == null) return writer.writeAll("<attachmentSet/>");
    try writer.writeAll("<attachmentSet>");
    if (volume.other_instance) |instance| {
        try writer.writeAll("<item>");
        try write_attachment(call, resource, instance);
        try writer.writeAll("</item>");
    }
    try writer.writeAll("<item>");
    try write_attachment(call, resource, resource.instance.?);
    try writer.writeAll("</item></attachmentSet>");
}

fn write_attachment(call: Call, resource: *const Resource, instance: usize) Writer.Error!void {
    const volume = &call.ec2.volumes[call.index_of(resource)];
    const instance_id = call.ec2.resources[instance].id.slice();
    try call.writer.print("<volumeId>{s}</volumeId><instanceId>{s}</instanceId><device>{s}</device><status>{s}</status>", .{ resource.id.slice(), instance_id, volume.device.slice(), volume.attachment_state });
}
