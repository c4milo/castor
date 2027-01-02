//! Where `castor apply` gets the bytes of a disk image from. `TemporaryDisks` in `src/io/` implements it, because it reads files of
//! this computer.
const std = @import("std");
const aws = @import("aws");
const Disk = @import("../../disk_image.zig").Disk;
const Comparison = @import("comparison.zig").Comparison;
const limits = @import("../../limits.zig");
const ResourceList = @import("../resource_list.zig").ResourceList;

pub const block_bytes = aws.ebs.block_bytes;

pub const DiskSource = struct {
    context: *anyopaque,
    shape: *const fn (context: *anyopaque, disk: *const Disk) Shape,
    /// Returns the first block at `index` or after it that has other bytes than zeros. Null when there is none.
    next_block: *const fn (context: *anyopaque, disk: *const Disk, index: u32) Error!?Block,
    /// Why the last call gave `error.DiskRefused`, as a sentence without its full stop.
    refusal: *const fn (context: *anyopaque) []const u8,

    pub const Error = error{DiskRefused};

    pub const Shape = struct {
        /// In bytes. It is a whole number of GiB.
        size: u64,
        /// The blocks with other bytes than zeros.
        data_blocks: u32,
    };

    pub const Block = struct {
        index: u32,
        /// It stays valid until the next call.
        bytes: *const [block_bytes]u8,
    };
};

pub const DiskMemory = [limits.images_max]*const Disk;

/// The disks that castor must send: those of the snapshots that AWS does not have, or that an earlier run did not complete.
pub fn find_needed(resources: *const ResourceList, comparison: *const Comparison, memory: *DiskMemory) []*const Disk {
    var len: usize = 0;
    for (resources.entries.items, comparison.states.items) |entry, state| {
        const snapshot = switch (entry.resource) {
            .@"aws.ebs_snapshot" => |snapshot| snapshot,
            else => continue,
        };
        if (state == .found and !state.found.is_pending) continue;
        const disk = resources.disks.find(snapshot.disk_image).?;
        if (std.mem.findScalar(*const Disk, memory[0..len], disk) != null) continue;
        memory[len] = disk;
        len += 1;
    }
    return memory[0..len];
}
