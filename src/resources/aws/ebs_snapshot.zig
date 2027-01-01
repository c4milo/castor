//! `aws.ebs_snapshot`: an EBS snapshot that holds a disk image of the files. `aws.image` makes an AMI from it.
const alondra = @import("alondra");
const checks = @import("checks.zig");
const dique = @import("dique");
const disk_image = @import("../../disk_image.zig");
const location = @import("location.zig");
const oci = @import("oci");
const ResourceList = @import("../resource_list.zig").ResourceList;
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// A `Snapshot` in the API of EC2. Nobody can change what a snapshot holds, so another disk needs a new snapshot.
pub const EbsSnapshot = struct {
    name: []const u8,
    region: Handle(location.Region),
    disk_image: disk_image.DiskImage,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{ .name = checks.tag_name_rule, .disk_image = Rule.custom };

    pub const key: Key = .{ .fields = &.{"name"} };
    /// The output shows the result of `computed_text` as a field with this name.
    pub const computed_field = "description";

    pub fn check(snapshot: EbsSnapshot, scope: Scope) Error!void {
        const disks = scope.resources.disks;
        const disk = disks.find(snapshot.disk_image) orelse return scope.refuse("disk_image", "it is not the result of a call of disk_image", .{});
        if (disks.find_contents(snapshot.disk_image, null) != null) return;
        // The list has a disk only when there is a reader.
        const reader = disks.images.reader.?;
        switch (reader.hash_disk(reader.context, disk)) {
            .descriptor => |descriptor| disks.keep_contents(.{ .disk = snapshot.disk_image, .uefi_data = null, .digest = descriptor.digest }),
            .refused => |refusal| return scope.refuse_file("disk_image", refusal.path, refusal.reason),
        }
    }

    /// The description at AWS: the digest of the disk. AWS sets it when it makes the snapshot, and has no request that
    /// changes it. This is only for a snapshot of the list.
    pub fn computed_text(snapshot: EbsSnapshot, resources: *const ResourceList) Description {
        return .{ .text = resources.disks.find_contents(snapshot.disk_image, null).?.text() };
    }
};

/// The digest of a disk, such as `sha256:7aa1...`.
pub const Description = struct {
    text: [oci.Digest.text_len]u8,

    pub fn slice(description: *const Description) []const u8 {
        return &description.text;
    }
};
