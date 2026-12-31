//! EBS volumes: `aws_volume` and `aws_volume_attachment`. An `aws_volume` stays when AWS terminates its instance.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ec2_instance = @import("ec2_instance.zig");
const limits = @import("../limits.zig");
const location = @import("location.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Range = dique.Range;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

pub const VolumeType = enum { gp2, gp3, io1, io2, st1, sc1, standard };

/// What AWS allows for a type of volume.
const Allowed = struct {
    /// In GiB.
    size: Range,
    /// Null when the type does not take the argument `iops`.
    iops: ?Iops = null,
};

const Iops = struct {
    range: Range,
    /// The most for each GiB. A small volume can have `range.min` in any case.
    per_gib: u32,
    is_required: bool = false,
};

const allowed: std.EnumArray(VolumeType, Allowed) = .init(.{
    .gp2 = .{ .size = .{ .min = 1, .max = 16_384 } },
    .gp3 = .{ .size = .{ .min = 1, .max = 65_536 }, .iops = .{ .range = .{ .min = 3_000, .max = 80_000 }, .per_gib = 500 } },
    .io1 = .{ .size = .{ .min = 4, .max = 16_384 }, .iops = .{ .range = .{ .min = 100, .max = 64_000 }, .per_gib = 50, .is_required = true } },
    .io2 = .{ .size = .{ .min = 4, .max = 65_536 }, .iops = .{ .range = .{ .min = 100, .max = 256_000 }, .per_gib = 1_000, .is_required = true } },
    .st1 = .{ .size = .{ .min = 125, .max = 16_384 } },
    .sc1 = .{ .size = .{ .min = 125, .max = 16_384 } },
    .standard = .{ .size = .{ .min = 1, .max = 1_024 } },
});

/// What AWS allows for the throughput of a gp3 volume, in MiB per second.
const throughput_range: Range = .{ .min = 125, .max = 2_000 };
/// The IOPS that a gp3 volume needs for each MiB per second.
const iops_per_throughput: u32 = 4;

const device_folder = "/dev/";
/// The names in `/dev/` that AWS keeps for the root volume of an instance.
const root_devices = [_][]const u8{ "sda1", "xvda" };
/// The last number that a device name such as `sdf15` can have at AWS.
const partition_number_max: u32 = 15;

/// AWS::EC2::Volume
pub const Volume = struct {
    name: []const u8,
    region: Handle(location.Region),
    availability_zone: []const u8,
    /// In GiB.
    size: u32,
    /// AWS's own default is `gp2`, the generation before it.
    volume_type: VolumeType = .gp3,
    iops: ?u32 = null,
    /// In MiB per second.
    throughput: ?u32 = null,
    encrypted: bool = true,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = scope_module.tag_name_rule,
        .availability_zone = Rule.custom,
        .size = Rule.custom,
        .iops = Rule.custom,
        .throughput = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    /// What AWS gives the volume, with its default for a gp3 volume. Null when the type does not take the argument `iops`.
    pub fn provisioned_iops(volume: Volume) ?u32 {
        const of_type = allowed.get(volume.volume_type).iops orelse return null;
        return volume.iops orelse of_type.range.min;
    }

    /// As `provisioned_iops`, for the argument `throughput`.
    pub fn provisioned_throughput(volume: Volume) ?u32 {
        if (volume.volume_type != .gp3) return null;
        return volume.throughput orelse throughput_range.min;
    }

    pub fn check(volume: Volume, scope: Scope) Error!void {
        try scope.check_zone(volume, volume.availability_zone);
        try dique.check_range(scope, "size", volume.size, allowed.get(volume.volume_type).size);
        try volume.check_iops(scope);
        try volume.check_throughput(scope);
    }

    fn check_iops(volume: Volume, scope: Scope) Error!void {
        const of_type = allowed.get(volume.volume_type).iops orelse {
            if (volume.iops == null) return;
            return scope.refuse("iops", "the type {t} does not take it", .{volume.volume_type});
        };
        const iops = volume.iops orelse {
            if (!of_type.is_required) return;
            return scope.fail("missing argument for iops, which the type {t} needs", .{volume.volume_type});
        };
        try dique.check_range(scope, "iops", iops, of_type.range);
        const most = @max(of_type.range.min, volume.size * of_type.per_gib);
        if (iops > most) return scope.refuse("iops", "{d} is more than {d}, the most for {d} GiB of {t}", .{ iops, most, volume.size, volume.volume_type });
    }

    fn check_throughput(volume: Volume, scope: Scope) Error!void {
        const throughput = volume.throughput orelse return;
        if (volume.volume_type != .gp3) return scope.refuse("throughput", "only the type gp3 takes it", .{});
        try dique.check_range(scope, "throughput", throughput, throughput_range);
        const iops = volume.provisioned_iops().?;
        const needed = throughput * iops_per_throughput;
        if (iops < needed) return scope.refuse("throughput", "{d} needs an iops of {d} or more, and the volume has {d}", .{ throughput, needed, iops });
    }
};

/// AWS::EC2::VolumeAttachment
pub const VolumeAttachment = struct {
    volume: Handle(Volume),
    instance: Handle(ec2_instance.Instance),
    device: []const u8,

    pub const rules = .{
        .device = Rule{ .format = .{ .is_valid = is_device, .description = "a name such as /dev/sdf" } },
    };

    /// castor attaches a volume to one instance only, and does not offer Multi-Attach.
    pub const key: Key = .{ .fields = &.{"volume"} };
    pub const parent = "volume";

    pub fn check(attachment: VolumeAttachment, scope: Scope) Error!void {
        const volume = scope.resources.get(attachment.volume);
        const instance = scope.resources.get(attachment.instance);
        try scope.check_same_location(attachment, "instance", attachment.instance);
        const subnet = scope.resources.get(instance.subnet);
        if (!std.mem.eql(u8, volume.availability_zone, subnet.availability_zone)) {
            return scope.refuse("instance", "{s} is in {s}, and the volume {s} is in {s}", .{ instance.name, subnet.availability_zone, volume.name, volume.availability_zone });
        }
        try check_not_root(scope, attachment.device);
        var attachments = scope.resources.all(VolumeAttachment);
        while (attachments.next()) |other| {
            if (other.instance.index != attachment.instance.index or !std.mem.eql(u8, device_suffix(other.device), device_suffix(attachment.device))) continue;
            const other_volume = scope.resources.get(other.volume).name;
            if (std.mem.eql(u8, other.device, attachment.device)) return scope.refuse("device", "{s} of {s} is the volume {s} already", .{ other.device, instance.name, other_volume });
            return scope.refuse("device", "{s} is the same device as {s}, and {s} of {s} is the volume {s} already", .{ attachment.device, other.device, other.device, instance.name, other_volume });
        }
    }
};

/// What tells the devices of an instance apart. `/dev/sdf` and `/dev/xvdf` are one device, because Linux can rename the first
/// to the second.
fn device_suffix(device: []const u8) []const u8 {
    const name = device[device_folder.len..];
    return std.mem.cutPrefix(u8, name, "xvd") orelse name["sd".len..];
}

fn is_device(text: []const u8) bool {
    return is_device_name(std.mem.cutPrefix(u8, text, device_folder) orelse return false);
}

fn check_not_root(scope: Scope, device: []const u8) Error!void {
    const name = device[device_folder.len..];
    for (root_devices) |root| {
        if (std.mem.eql(u8, name, root)) return scope.refuse("device", "AWS keeps {s} for the root volume of the instance", .{device});
    }
}

/// Whether the text has the form `sd<letter>`, with a number up to 15 or without one, or `xvd<letter>`. After `xvda` to
/// `xvdd` there can be a second letter, and `xvddx` is the last name.
fn is_device_name(name: []const u8) bool {
    if (std.mem.cutPrefix(u8, name, "sd")) |rest| {
        if (rest.len == 0 or !std.ascii.isLower(rest[0])) return false;
        return rest.len == 1 or is_partition_number(rest[1..]);
    }
    const letters = std.mem.cutPrefix(u8, name, "xvd") orelse return false;
    if (letters.len == 0 or !std.ascii.isLower(letters[0])) return false;
    if (letters.len == 1) return true;
    const last: u8 = if (letters[0] == 'd') 'x' else 'z';
    return letters.len == 2 and letters[0] <= 'd' and letters[1] >= 'a' and letters[1] <= last;
}

fn is_partition_number(text: []const u8) bool {
    const number = text_module.parse_number(text, partition_number_max) orelse return false;
    return number > 0;
}

test "device names" {
    for ([_][]const u8{ "sdf", "sdz", "sdf1", "sdf15", "xvdf", "xvdba", "xvdcz", "xvddx" }) |name| try std.testing.expect(is_device_name(name));
    for ([_][]const u8{ "", "null", "sd", "sd1", "sdf0", "sdf16", "sdf1_", "sdf1_0", "sdfa", "xvd", "xvdea", "xvddy", "xvdaaa", "xvdF" }) |name| try std.testing.expect(!is_device_name(name));
}

test "the devices that are one for an instance" {
    try std.testing.expectEqualStrings(device_suffix("/dev/sdd"), device_suffix("/dev/xvdd"));
    try std.testing.expectEqualStrings("cd", device_suffix("/dev/xvdcd"));
}
