//! What castor sends to AWS to create a snapshot with a disk image, and an AMI from it. network_creation.zig says what each type
//! declares.
const std = @import("std");
const aws = @import("aws");
const Disk = @import("../../disk_image.zig").Disk;
const DiskSource = @import("disk_source.zig").DiskSource;
const ebs_snapshot = @import("ebs_snapshot.zig");
const ebs_snapshot_comparison = @import("ebs_snapshot_comparison.zig");
const ec2_image = @import("ec2_image.zig");
const ec2_image_comparison = @import("ec2_image_comparison.zig");
const New = @import("creation.zig").New;
const stdx = @import("stdx");
const Work = @import("creation.zig").Work;

const ebs = aws.ebs;
const ec2 = aws.ec2;
const Sha256 = stdx.crypto.hash.Sha256;

/// How far the upload of a disk is.
pub const Upload = struct {
    /// Where castor looks for the next block.
    next_index: u32 = 0,
    sent: u32 = 0,
    /// The blocks that castor must send.
    total: u32,
    /// Hashes the checksums of the blocks.
    checksums: Sha256,
};

pub const EbsSnapshot = struct {
    pub const Declared = ebs_snapshot.EbsSnapshot;
    pub const Kind = ebs_snapshot_comparison.Snapshot;
    pub const is_slow = {};

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const source = creator.work_list.disks.?;
        const shape = source.shape(source.context, disk_of(creator, declared));
        const description = declared.computed_text(creator.reader.resources);
        var tags: [aws.limits.ebs_tags_max]ebs.Tag = undefined;
        for (new.tags, tags[0..new.tags.len]) |tag, *own| own.* = .{ .key = tag.key, .value = tag.value.? };
        const output = try creator.send(declared, ebs.StartSnapshot{
            .volume_size = @intCast(@divExact(shape.size, 1 << 30)),
            .description = description.slice(),
            .client_token = new.client_token,
            .tags = tags[0..new.tags.len],
        });
        return output.snapshot_id;
    }

    /// Sends one block, or ends the snapshot after the last one. Returns whether the upload is complete. After an error, the next call
    /// sends the same request again. An earlier run can have sent some blocks, but castor does not know which, so it sends all of them.
    pub fn upload(creator: anytype, declared: Declared, id: []const u8, work: *Work) !bool {
        const source = creator.work_list.disks.?;
        const disk = disk_of(creator, declared);
        if (work.upload == null) {
            const shape = source.shape(source.context, disk);
            // A hash fails only for a CPU that chapulin does not know, and stdx detects the CPU.
            work.upload = .{ .total = shape.data_blocks, .checksums = Sha256.init(creator.crypto) catch unreachable };
        }
        const progress = &work.upload.?;
        const block = try source.next_block(source.context, disk, progress.next_index) orelse {
            // A copy, because castor can need it again.
            var checksums = progress.checksums;
            var checksum: ebs.Checksum = undefined;
            checksums.final(&checksum);
            try creator.send(declared, ebs.CompleteSnapshot{ .snapshot_id = id, .changed_blocks_count = progress.sent, .checksum = checksum });
            return true;
        };
        var checksum: ebs.Checksum = undefined;
        creator.crypto.hash.sha256(&checksum, block.bytes) catch unreachable;
        try creator.send(declared, ebs.PutSnapshotBlock{ .snapshot_id = id, .block_index = block.index, .block_data = block.bytes, .checksum = checksum });
        progress.checksums.update(&checksum);
        progress.sent += 1;
        progress.next_index = block.index + 1;
        return false;
    }

    fn disk_of(creator: anytype, declared: Declared) *const Disk {
        // `check` of the resource found it.
        return creator.reader.resources.disks.find(declared.disk_image).?;
    }
};

pub const Image = struct {
    pub const Declared = ec2_image.Image;
    pub const Kind = ec2_image_comparison.Image;

    /// The name of the first disk. Linux finds its files without it.
    const root_device_name = "/dev/xvda";

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const resources = creator.reader.resources;
        const disk = resources.disks.find(resources.get(declared.snapshot).disk_image).?;
        const name = declared.computed_text(resources);
        const output = try creator.send(declared, ec2.RegisterImage{
            .name = name.slice(),
            .architecture = switch (disk.system.image.declaration.architecture) {
                .amd64 => .x86_64,
                .arm64 => .arm64,
            },
            .root_device_name = root_device_name,
            .block_device_mappings = &.{.{ .device_name = root_device_name, .ebs = .{
                .snapshot_id = creator.id_of(declared.snapshot),
                .volume_type = .gp3,
                .delete_on_termination = true,
            } }},
            .virtualization_type = "hvm",
            .boot_mode = .uefi,
            .ena_support = true,
            .imds_support = .@"v2.0",
            .uefi_data = try declared.read_keys(resources),
            .tag_specifications = &.{new.tags_for(.image)},
        });
        return output.image_id;
    }
};
