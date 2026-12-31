//! The disk that gets a system. castor writes a block only when it has zeros, or the same bytes already from an installation
//! that stopped early. So it never overwrites data.
const std = @import("std");
const disk_formats = @import("disk");
const firmware = @import("firmware.zig");

const allocate = firmware.allocate;
const BlockIo = uefi.protocol.BlockIo;
const gpt = disk_formats.gpt;
const Sha256 = std.crypto.hash.sha2.Sha256;
const uefi = std.os.uefi;

pub const chunk_bytes = 1 << 20;
/// At each end of a disk. Partition tables, most file systems and RAID have a mark there.
pub const checked_bytes = 1 << 20;
/// The partition starts after the first MiB, so that an installation that stopped early leaves this MiB empty.
pub const partition_offset = checked_bytes;

pub const Disk = struct {
    blocks: *BlockIo,
    path: *const uefi.protocol.DevicePath,
    /// Whether castor changed the disk.
    is_changed: bool = false,

    pub fn block_size(disk: *const Disk) u32 {
        return disk.blocks.media.block_size;
    }

    /// In bytes.
    pub fn size(disk: *const Disk) u64 {
        return (disk.blocks.media.last_block + 1) * disk.block_size();
    }

    /// A table with one partition of the given blocks.
    pub fn table(disk: *const Disk, partition_blocks: u32, guid: gpt.Guid) gpt.Table {
        const first_block = partition_offset / disk.block_size();
        return .{ .block_size = disk.block_size(), .blocks = disk.blocks.media.last_block + 1, .first_block = first_block, .last_block = first_block + partition_blocks - 1, .disk = guid };
    }

    fn read(disk: *const Disk, block: u64, bytes: []u8) !void {
        try disk.blocks.readBlocks(disk.blocks.media.media_id, block, bytes);
    }

    /// Writes whole blocks. `old` has the same length, for the bytes that the disk has now.
    fn write(disk: *Disk, block: u64, bytes: []const u8, old: []u8) !void {
        try disk.read(block, old);
        if (!can_overwrite(old, bytes, disk.block_size())) return error.DiskHasData;
        disk.is_changed = true;
        try disk.blocks.writeBlocks(disk.blocks.media.media_id, block, bytes);
    }

    /// The GUID in its partition table, or null when it has none.
    pub fn read_guid(disk: *const Disk) !?gpt.Guid {
        const block = try allocate(disk.block_size());
        defer firmware.free(block);
        try disk.read(1, block);
        return gpt.disk_of(block);
    }

    /// Whether both ends have only zeros, or already the bytes of the table. It finds most disks with data before the first
    /// write.
    pub fn has_free_ends(disk: *const Disk, partitions: gpt.Table) !bool {
        const old = try allocate(checked_bytes);
        const new = try allocate(checked_bytes);
        defer firmware.free(old);
        defer firmware.free(new);
        for ([_]gpt.Table.Copy{ .primary, .backup }) |copy| {
            partitions.fill_end(copy, new);
            try disk.read(disk.first_block_of(copy), old);
            if (!can_overwrite(old, new, disk.block_size())) return false;
        }
        return true;
    }

    /// Where the end of the disk with that copy of the table starts.
    fn first_block_of(disk: *const Disk, copy: gpt.Table.Copy) u64 {
        return if (copy == .primary) 0 else disk.blocks.media.last_block + 1 - checked_bytes / disk.block_size();
    }

    /// Reads the bytes from a block on, and compares their digest.
    pub fn check_digest(disk: *const Disk, first_block: u64, length: u64, digest: *const [32]u8) !void {
        const chunk = try allocate(chunk_bytes);
        defer firmware.free(chunk);
        var sha256: Sha256 = .init(.{});
        var done: u64 = 0;
        while (done < length) {
            const part: usize = @intCast(@min(chunk.len, length - done));
            try disk.read(first_block + done / disk.block_size(), chunk[0..std.mem.alignForward(usize, part, disk.block_size())]);
            sha256.update(chunk[0..part]);
            done += part;
        }
        if (!std.mem.eql(u8, &sha256.finalResult(), digest)) return error.DiskIsDamaged;
    }

    /// Makes the disk keep all earlier writes, also when it loses power.
    pub fn flush(disk: *const Disk) !void {
        try disk.blocks.flushBlocks();
    }

    /// Writes both copies. Each one makes the disk a system, because some firmware repairs the first copy from the second. So
    /// the partition must be complete before this.
    pub fn write_table(disk: *Disk, partitions: gpt.Table) !void {
        const block = disk.block_size();
        const old = try allocate(checked_bytes);
        const new = try allocate(checked_bytes);
        partitions.fill_end(.backup, new);
        try disk.write(disk.first_block_of(.backup), new, old);
        partitions.fill_end(.primary, new);
        try disk.write(0, new[0..block], old[0..block]);
        // Some disks need memory at the start of a page, so each part moves there.
        const header = try allocate(block);
        @memcpy(header, new[block..][0..block]);
        const rest = new[2 * block ..];
        @memmove(new[0..rest.len], rest);
        try disk.write(2, new[0..rest.len], old[0..rest.len]);
        try disk.flush();
        try disk.write(1, header, old[0..block]);
        try disk.flush();
    }
};

fn can_overwrite(old: []const u8, new: []const u8, block_size: usize) bool {
    if (std.mem.allEqual(u8, old, 0)) return true;
    var start: usize = 0;
    while (start < old.len) : (start += block_size) {
        const block = old[start..][0..block_size];
        if (!std.mem.allEqual(u8, block, 0) and !std.mem.eql(u8, block, new[start..][0..block_size])) return false;
    }
    return true;
}

/// Writes a disk from one block on.
pub const DiskWriter = struct {
    disk: *Disk,
    /// The next block to write.
    block: u64,
    /// For the bytes that the disk has now.
    old: []u8,
    interface: std.Io.Writer,
    /// Why `interface` gave `error.WriteFailed`.
    failure: ?anyerror = null,

    pub fn init(disk: *Disk, block: u64) !DiskWriter {
        return .{ .disk = disk, .block = block, .old = try allocate(chunk_bytes), .interface = .{ .vtable = &.{ .drain = drain }, .buffer = try allocate(chunk_bytes) } };
    }

    /// Takes as much of the first text as the buffer can, and writes a buffer that is full.
    fn drain(interface: *std.Io.Writer, data: []const []const u8, splat: usize) std.Io.Writer.Error!usize {
        const writer: *DiskWriter = @alignCast(@fieldParentPtr("interface", interface));
        const text = if (data.len > 1 or splat > 0) data[0] else "";
        const length = @min(text.len, interface.buffer.len - interface.end);
        @memcpy(interface.buffer[interface.end..][0..length], text[0..length]);
        interface.end += length;
        if (interface.end == interface.buffer.len) writer.write_buffer(interface.end) catch |err| {
            writer.failure = err;
            return error.WriteFailed;
        };
        return length;
    }

    fn write_buffer(writer: *DiskWriter, length: usize) !void {
        try writer.disk.write(writer.block, writer.interface.buffer[0..length], writer.old[0..length]);
        writer.block += length / writer.disk.block_size();
        writer.interface.end = 0;
    }

    /// Writes the last blocks.
    pub fn end(writer: *DiskWriter) !void {
        const buffer = writer.interface.buffer;
        const length = std.mem.alignForward(usize, writer.interface.end, writer.disk.block_size());
        @memset(buffer[writer.interface.end..length], 0);
        if (length > 0) try writer.write_buffer(length);
    }
};
