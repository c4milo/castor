//! Writes the start of an ISO 9660 image that has one file, an EFI system partition, and an El Torito catalog that names
//! it. Firmware reads the catalog, and never the file system.
//!
//! The format is in ECMA-119. The catalog is in the El Torito specification, and in section 13.3.2 of the UEFI
//! specification.
const std = @import("std");

const Writer = std.Io.Writer;

pub const sector_size = 2048;
/// The first sectors, which ISO 9660 leaves to other formats. castor has the partition table there.
pub const system_area_bytes = 16 * sector_size;
/// The sector where the partition starts. It is a multiple of 4096 bytes.
pub const partition_sector = 32;

const catalog_sector = 19;
const little_path_table_sector = 20;
const big_path_table_sector = 21;
const root_sector = 22;
const path_table_bytes = 10;
const identifier = "CD001";
const partition_name = "EFIBOOT.IMG;1";

pub const Image = struct {
    /// Of the whole image.
    sectors: u32,
    /// In bytes.
    partition_size: u32,

    /// Writes all sectors between the system area and the partition.
    pub fn write(image: Image, out: *Writer) Writer.Error!void {
        try out.writeAll(&image.primary_descriptor());
        try out.writeAll(&boot_record());
        try out.writeAll(&descriptor(255));
        try out.writeAll(&catalog());
        try out.writeAll(&path_table(.little));
        try out.writeAll(&path_table(.big));
        try out.writeAll(&image.root_folder());
        try out.splatByteAll(0, (partition_sector - root_sector - 1) * sector_size);
    }

    fn primary_descriptor(image: Image) [sector_size]u8 {
        var sector = descriptor(1);
        @memset(sector[8..72], ' ');
        sector[40..46].* = "CASTOR".*;
        put_both(u32, &sector, 80, image.sectors);
        put_both(u16, &sector, 120, 1); // the volumes of the set
        put_both(u16, &sector, 124, 1); // the number of this one
        put_both(u16, &sector, 128, sector_size);
        put_both(u32, &sector, 132, path_table_bytes);
        std.mem.writeInt(u32, sector[140..144], little_path_table_sector, .little);
        std.mem.writeInt(u32, sector[148..152], big_path_table_sector, .big);
        _ = write_record(sector[156..190], .{ .name = "\x00", .sector = root_sector, .size = sector_size, .is_folder = true });
        // The names of the publisher and others, and then four times. A time of zeros says that there is none.
        @memset(sector[190..813], ' ');
        for ([_]usize{ 813, 830, 847, 864 }) |time| @memset(sector[time..][0..16], '0');
        sector[881] = 1;
        return sector;
    }

    fn root_folder(image: Image) [sector_size]u8 {
        var sector: [sector_size]u8 = @splat(0);
        // A folder starts with itself and the folder above it. For the root folder, both are the same.
        var end: usize = 0;
        for ([_][]const u8{ "\x00", "\x01" }) |name| end += write_record(sector[end..], .{ .name = name, .sector = root_sector, .size = sector_size, .is_folder = true });
        _ = write_record(sector[end..], .{ .name = partition_name, .sector = partition_sector, .size = image.partition_size, .is_folder = false });
        return sector;
    }
};

fn descriptor(kind: u8) [sector_size]u8 {
    var sector: [sector_size]u8 = @splat(0);
    sector[0] = kind;
    sector[1..6].* = identifier.*;
    sector[6] = 1;
    return sector;
}

/// Says where the catalog is.
fn boot_record() [sector_size]u8 {
    var sector = descriptor(0);
    sector[7..30].* = "EL TORITO SPECIFICATION".*;
    std.mem.writeInt(u32, sector[71..75], catalog_sector, .little);
    return sector;
}

fn catalog() [sector_size]u8 {
    var sector: [sector_size]u8 = @splat(0);
    // The validation entry, for the platform EFI. All its words together must give zero.
    sector[0] = 1;
    sector[1] = 0xef;
    sector[30..32].* = .{ 0x55, 0xaa };
    var sum: u16 = 0;
    for (0..16) |index| sum +%= std.mem.readInt(u16, sector[2 * index ..][0..2], .little);
    std.mem.writeInt(u16, sector[28..30], 0 -% sum, .little);
    // The entry of the partition, without the emulation of a floppy disk. The size stays zero: it has only 16 bits, and zero
    // means that the partition goes on to the end of the medium.
    sector[32] = 0x88;
    std.mem.writeInt(u32, sector[40..44], partition_sector, .little);
    return sector;
}

/// Has the root folder only.
fn path_table(endian: std.builtin.Endian) [sector_size]u8 {
    var sector: [sector_size]u8 = @splat(0);
    sector[0] = 1;
    std.mem.writeInt(u32, sector[2..6], root_sector, endian);
    std.mem.writeInt(u16, sector[6..8], 1, endian);
    return sector;
}

const Record = struct { name: []const u8, sector: u32, size: u32, is_folder: bool };

/// Writes the record of a file or a folder, and returns its length.
fn write_record(bytes: []u8, record: Record) usize {
    const start_bytes = 33;
    const length = std.mem.alignForward(usize, start_bytes + record.name.len, 2);
    @memset(bytes[0..length], 0);
    bytes[0] = @intCast(length);
    put_both(u32, bytes, 2, record.sector);
    put_both(u32, bytes, 10, record.size);
    bytes[18..21].* = .{ 80, 1, 1 }; // 1980-01-01, as in the FAT32 volume
    bytes[25] = if (record.is_folder) 2 else 0;
    put_both(u16, bytes, 28, 1);
    bytes[32] = @intCast(record.name.len);
    @memcpy(bytes[start_bytes..][0..record.name.len], record.name);
    return length;
}

/// Writes a number twice: first with its least significant byte first, and then with its most significant.
fn put_both(comptime Int: type, bytes: []u8, offset: usize, value: Int) void {
    const size = @sizeOf(Int);
    std.mem.writeInt(Int, bytes[offset..][0..size], value, .little);
    std.mem.writeInt(Int, bytes[offset + size ..][0..size], value, .big);
}

test "the partition comes after the image that names it" {
    var memory: [partition_sector * sector_size - system_area_bytes]u8 = undefined;
    var out: Writer = .fixed(&memory);
    try (Image{ .sectors = 0x01020304, .partition_size = 5 }).write(&out);
    try std.testing.expectEqual(memory.len, out.buffered().len);
    try std.testing.expectEqualSlices(u8, &.{ 4, 3, 2, 1, 1, 2, 3, 4 }, memory[80..88]);
    var sum: u16 = 0;
    const entries = memory[(catalog_sector - 16) * sector_size ..];
    for (0..16) |index| sum +%= std.mem.readInt(u16, entries[2 * index ..][0..2], .little);
    try std.testing.expectEqual(0, sum);
    try std.testing.expectEqual(partition_sector, std.mem.readInt(u32, entries[40..44], .little));
}
