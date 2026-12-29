//! Compares the volumes of volume.zig and their attachments with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const volume = @import("volume.zig");

const Differences = comparison.Differences;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    reader.set_missing(volume.VolumeAttachment);
    try reader.compare_tagged(Volume);
}

const Volume = struct {
    pub const Declared = volume.Volume;
    pub const Describe = aws.ec2.DescribeVolumes;
    pub const list = "volumes";
    pub const id = "volume_id";
    /// The hardware of the volume failed, and its data is lost.
    pub const failed_state = "error";

    pub fn compare(_: anytype, differences: Differences, declared: volume.Volume, actual: anytype) !void {
        try differences.check_text("availability_zone", declared.availability_zone, actual.availability_zone, .replacement);
        // AWS can make a volume larger, but not smaller.
        const is_too_large = (actual.size orelse return error.IncompleteAnswer) > declared.size;
        try differences.check_number("size", declared.size, actual.size, if (is_too_large) .replacement else .in_place);
        try differences.check_text("volume_type", @tagName(declared.volume_type), actual.volume_type, .in_place);
        // AWS also gives the IOPS of types that take none in a file, such as gp2.
        if (declared.provisioned_iops()) |iops| try differences.check_number("iops", iops, actual.iops, .in_place);
        if (declared.provisioned_throughput()) |throughput| try differences.check_number("throughput", throughput, actual.throughput, .in_place);
        try differences.check_boolean("encrypted", declared.encrypted, actual.encrypted, .replacement);
    }

    /// Compares the attachment that the files declare for the volume.
    pub fn compare_parts(reader: anytype, index: usize, actual: anytype) !void {
        for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
            const declared = entry.as(volume.VolumeAttachment) orelse continue;
            if (declared.volume.index != index) continue;
            const instance_id = reader.id_of(declared.instance);
            const attachment = find_attachment(actual.attachments, instance_id orelse "") orelse return;
            const differences = reader.comparison.new_differences();
            try differences.check_optional_id("instance", instance_id, attachment.instance_id, .replacement);
            try differences.check_text("device", declared.device, attachment.device orelse "", .replacement);
            state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
            return;
        }
    }
};

/// The attachment to the instance, or else the first one. castor makes no volume that can have two, but a person can change
/// a volume so that it does.
fn find_attachment(attachments: anytype, instance_id: []const u8) ?aws.ec2.AttachVolume.Output {
    var first: ?aws.ec2.AttachVolume.Output = null;
    for (attachments) |attachment| {
        if (is_removed(attachment.state)) continue;
        if (std.mem.eql(u8, attachment.instance_id orelse "", instance_id)) return attachment;
        if (first == null) first = attachment;
    }
    return first;
}

/// Whether AWS has removed the attachment, or is about to. It is `busy` while the instance still uses the volume.
fn is_removed(state: []const u8) bool {
    for ([_][]const u8{ "busy", "detaching", "detached" }) |removed| {
        if (std.mem.eql(u8, state, removed)) return true;
    }
    return false;
}
