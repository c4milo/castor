//! Writes a FAT32 volume with the folders of an EFI system partition: `/` and `/EFI/BOOT`. Each file has its clusters in a
//! row, so the volume needs no second pass.
//!
//! The format is in Microsoft's "FAT File System Specification", which section 13.3 of the UEFI specification refers to.
const std = @import("std");

const Writer = std.Io.Writer;

/// Volumes with fewer clusters are FAT12 or FAT16.
const clusters_min = 65_525;
/// Some systems count a few clusters more or less, so a volume stays away from the smallest number.
const spare_clusters = 64;
/// Larger clusters make the table smaller. More bytes do not help, because the files here are few.
const cluster_bytes_max = 4096;
const reserved_sectors = 32;
const table_count = 2;
const first_cluster = 2;
const end_of_chain = 0x0fffffff;
const entry_bytes = 32;
/// The folders `/`, `/EFI` and `/EFI/BOOT` take one cluster each.
const folder_count = 3;
const boot_cluster = first_cluster + 2;

/// A name of 8 characters and an extension of 3, with spaces after each: `BOOTX64 EFI`.
pub const Name = [11]u8;

pub const File = struct {
    folder: enum { root, boot },
    name: *const Name,
    /// In bytes.
    size: u32,
};

/// The most files that fit with the entries of a folder in its cluster of 512 bytes.
pub const files_max = 8;

pub const Volume = struct {
    /// In bytes: 512 or 4096.
    sector_size: u32,
    sectors_per_cluster: u32,
    clusters: u32,
    table_sectors: u32,
    files: []const File,

    /// Plans a volume that holds the files. It keeps `files`.
    pub fn init(sector_size: u32, files: []const File) Volume {
        std.debug.assert(files.len <= files_max);
        var volume: Volume = .{ .sector_size = sector_size, .sectors_per_cluster = 1, .clusters = undefined, .table_sectors = undefined, .files = files };
        while (volume.cluster_bytes() < cluster_bytes_max and volume.used_clusters() > 2 * (clusters_min + spare_clusters)) volume.sectors_per_cluster *= 2;
        volume.clusters = @max(clusters_min, volume.used_clusters()) + spare_clusters;
        volume.table_sectors = divide_up((volume.clusters + first_cluster) * @sizeOf(u32), sector_size);
        return volume;
    }

    pub fn sectors(volume: Volume) u32 {
        return reserved_sectors + table_count * volume.table_sectors + volume.clusters * volume.sectors_per_cluster;
    }

    /// Where the first file starts.
    pub fn first_file_sector(volume: Volume) u32 {
        return reserved_sectors + table_count * volume.table_sectors + folder_count * volume.sectors_per_cluster;
    }

    fn cluster_bytes(volume: Volume) u32 {
        return volume.sector_size * volume.sectors_per_cluster;
    }

    fn clusters_of(volume: Volume, file: File) u32 {
        return divide_up(file.size, volume.cluster_bytes());
    }

    fn used_clusters(volume: Volume) u32 {
        var used: u32 = folder_count;
        for (volume.files) |file| used += volume.clusters_of(file);
        return used;
    }

    /// Writes all that comes before the bytes of the first file. After it, write each file and call `end_file`, and then
    /// call `end`. `hidden_sectors` is where the partition starts.
    pub fn start(volume: Volume, out: *Writer, serial: u32, hidden_sectors: u32) Writer.Error!void {
        for (0..reserved_sectors) |index| {
            var sector: [512]u8 = @splat(0);
            switch (index) {
                // The second copies are where the boot sector says.
                0, 6 => sector = volume.boot_sector(serial, hidden_sectors),
                1, 7 => sector = information_sector(),
                else => {},
            }
            try out.writeAll(&sector);
            try out.splatByteAll(0, volume.sector_size - sector.len);
        }
        for (0..table_count) |_| try volume.write_table(out);
        try volume.write_folders(out);
    }

    /// Fills the last cluster of the file.
    pub fn end_file(volume: Volume, out: *Writer, file: File) Writer.Error!void {
        try out.splatByteAll(0, @as(u64, volume.clusters_of(file)) * volume.cluster_bytes() - file.size);
    }

    /// Fills the clusters that no file uses.
    pub fn end(volume: Volume, out: *Writer) Writer.Error!void {
        try out.splatByteAll(0, @as(u64, volume.clusters - volume.used_clusters()) * volume.cluster_bytes());
    }

    fn boot_sector(volume: Volume, serial: u32, hidden_sectors: u32) [512]u8 {
        var sector: [512]u8 = @splat(0);
        sector[0..3].* = .{ 0xeb, 0x58, 0x90 };
        sector[3..11].* = "CASTOR  ".*;
        put(u16, &sector, 11, @intCast(volume.sector_size));
        sector[13] = @intCast(volume.sectors_per_cluster);
        put(u16, &sector, 14, reserved_sectors);
        sector[16] = table_count;
        sector[21] = 0xf8; // a disk
        put(u16, &sector, 24, 63); // the sectors of a track and the heads, which nothing uses
        put(u16, &sector, 26, 255);
        put(u32, &sector, 28, hidden_sectors);
        put(u32, &sector, 32, volume.sectors());
        put(u32, &sector, 36, volume.table_sectors);
        put(u32, &sector, 44, first_cluster); // the root folder
        put(u16, &sector, 48, 1); // the information sector
        put(u16, &sector, 50, 6); // the second boot sector
        sector[64] = 0x80;
        sector[66] = 0x29;
        put(u32, &sector, 67, serial);
        sector[71..82].* = "CASTOR     ".*;
        sector[82..90].* = "FAT32   ".*;
        sector[510..512].* = .{ 0x55, 0xaa };
        return sector;
    }

    fn write_table(volume: Volume, out: *Writer) Writer.Error!void {
        try out.writeInt(u32, 0x0ffffff8, .little);
        try out.writeInt(u32, end_of_chain, .little);
        for (0..folder_count) |_| try out.writeInt(u32, end_of_chain, .little);
        var next: u32 = first_cluster + folder_count;
        for (volume.files) |file| {
            const file_end = next + volume.clusters_of(file);
            while (next < file_end) {
                next += 1;
                try out.writeInt(u32, if (next == file_end) end_of_chain else next, .little);
            }
        }
        try out.splatByteAll(0, volume.table_sectors * volume.sector_size - next * @sizeOf(u32));
    }

    fn write_folders(volume: Volume, out: *Writer) Writer.Error!void {
        // The root folder has the cluster 0 in the entry `..`.
        const efi = [_][entry_bytes]u8{ folder_entry(".          ", first_cluster + 1), folder_entry("..         ", 0), folder_entry("BOOT       ", boot_cluster) };
        const boot = [_][entry_bytes]u8{ folder_entry(".          ", boot_cluster), folder_entry("..         ", first_cluster + 1) };
        try volume.write_folder(out, .root, &.{folder_entry("EFI        ", first_cluster + 1)});
        try volume.write_folder(out, null, &efi);
        try volume.write_folder(out, .boot, &boot);
    }

    /// Writes the entries of the folders, and then those of the files in `folder`.
    fn write_folder(volume: Volume, out: *Writer, folder: ?@FieldType(File, "folder"), folders: []const [entry_bytes]u8) Writer.Error!void {
        var written: u32 = 0;
        for (folders) |entry| {
            try out.writeAll(&entry);
            written += entry.len;
        }
        var cluster: u32 = first_cluster + folder_count;
        for (volume.files) |file| {
            if (file.folder == folder) {
                try out.writeAll(&entry_of(file.name, 0x20, cluster, file.size));
                written += entry_bytes;
            }
            cluster += volume.clusters_of(file);
        }
        try out.splatByteAll(0, volume.cluster_bytes() - written);
    }
};

/// Says that nobody counted the free clusters.
fn information_sector() [512]u8 {
    var sector: [512]u8 = @splat(0);
    put(u32, &sector, 0, 0x41615252);
    put(u32, &sector, 484, 0x61417272);
    put(u32, &sector, 488, 0xffffffff);
    put(u32, &sector, 492, 0xffffffff);
    put(u32, &sector, 508, 0xaa550000);
    return sector;
}

fn folder_entry(name: *const Name, cluster: u32) [entry_bytes]u8 {
    return entry_of(name, 0x10, cluster, 0);
}

fn entry_of(name: *const Name, attributes: u8, cluster: u32, size: u32) [entry_bytes]u8 {
    // The first day that FAT can hold, so that the volume depends on no clock.
    const date = 1 << 5 | 1;
    var entry: [entry_bytes]u8 = @splat(0);
    entry[0..11].* = name.*;
    entry[11] = attributes;
    put(u16, &entry, 16, date);
    put(u16, &entry, 18, date);
    put(u16, &entry, 20, @intCast(cluster >> 16));
    put(u16, &entry, 24, date);
    put(u16, &entry, 26, @truncate(cluster));
    put(u32, &entry, 28, size);
    return entry;
}

fn put(comptime Int: type, bytes: []u8, offset: usize, value: Int) void {
    std.mem.writeInt(Int, bytes[offset..][0..@sizeOf(Int)], value, .little);
}

fn divide_up(size: u32, unit: u32) u32 {
    return std.math.divCeil(u32, size, unit) catch unreachable;
}

const testing = std.testing;

fn written_size(volume: Volume) !u64 {
    var buffer: [512]u8 = undefined;
    var discarding: Writer.Discarding = .init(&buffer);
    const out = &discarding.writer;
    try volume.start(out, 1, 64);
    for (volume.files) |file| {
        try out.splatByteAll(1, file.size);
        try volume.end_file(out, file);
    }
    try volume.end(out);
    return discarding.fullCount();
}

test "a volume is FAT32, and has the size that it says" {
    for ([_]u32{ 512, 4096 }) |sector_size| {
        for ([_]u32{ 1, 511, 512, 4097, 40 << 20, 300 << 20, 1 << 30 }) |size| {
            const files = [_]File{ .{ .folder = .boot, .name = "BOOTX64 EFI", .size = size }, .{ .folder = .root, .name = "CASTOR  CER", .size = 700 } };
            const volume: Volume = .init(sector_size, &files);
            try testing.expect(volume.clusters >= clusters_min);
            try testing.expect(volume.used_clusters() <= volume.clusters);
            try testing.expect(volume.cluster_bytes() <= cluster_bytes_max);
            try testing.expectEqual(@as(u64, volume.sectors()) * sector_size, try written_size(volume));
        }
    }
}

test "the clusters of a file" {
    const files = [_]File{ .{ .folder = .boot, .name = "A          ", .size = 1025 }, .{ .folder = .root, .name = "B          ", .size = 1 } };
    const volume: Volume = .init(512, &files);
    const memory = try testing.allocator.alignedAlloc(u8, .of(u32), volume.table_sectors * 512);
    defer testing.allocator.free(memory);
    var out: Writer = .fixed(memory);
    try volume.write_table(&out);
    const table = std.mem.bytesAsSlice(u32, memory[0 .. 10 * 4]);
    try testing.expectEqualSlices(u32, &.{ 0x0ffffff8, end_of_chain, end_of_chain, end_of_chain, end_of_chain, 6, 7, end_of_chain, end_of_chain, 0 }, table);
    var folders: [3 * 512]u8 = undefined;
    out = .fixed(&folders);
    try volume.write_folders(&out);
    try testing.expectEqualStrings("EFI        ", folders[0..11]);
    try testing.expectEqualStrings("B          ", folders[32..43]);
    try testing.expectEqual(8, std.mem.readInt(u16, folders[32 + 26 ..][0..2], .little));
    try testing.expectEqualStrings("A          ", folders[2 * 512 + 64 ..][0..11]);
    try testing.expectEqual(1025, std.mem.readInt(u32, folders[2 * 512 + 64 + 28 ..][0..4], .little));
}
