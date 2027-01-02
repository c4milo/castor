//! Compares the snapshots of ebs_snapshot.zig with those of AWS.
const aws = @import("aws");
const comparison = @import("comparison.zig");
const ebs_snapshot = @import("ebs_snapshot.zig");
const oci = @import("oci");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(Snapshot);
}

pub const Snapshot = struct {
    pub const Declared = ebs_snapshot.EbsSnapshot;
    pub const Describe = ec2.DescribeSnapshots;
    /// castor compares only the snapshots that the account owns.
    pub const request: Describe = .{ .owner_ids = &.{"self"} };
    pub const list = "snapshots";
    pub const id = "snapshot_id";
    pub const id_prefix = .snap;
    pub const ready_state = "completed";
    pub const failed_states: []const []const u8 = &.{"error"};

    /// AWS Backup can copy the tags of a volume to its snapshots. Only a snapshot of a disk image has a
    /// digest as its description.
    pub fn is_from_castor(actual: anytype) bool {
        return oci.Digest.is_text(actual.description orelse return false);
    }

    pub fn compare(reader: anytype, differences: Differences, declared: ebs_snapshot.EbsSnapshot, actual: anytype) !void {
        const description = declared.computed_text(reader.resources);
        try differences.check_text(Declared.computed_field, description.slice(), actual.description, .replacement);
    }
};
