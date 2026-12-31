//! The GUID partition table of a disk with one partition, the EFI system partition. The format is in chapter 5 of the UEFI
//! specification.
const std = @import("std");
const stdx = @import("stdx");

pub const Guid = [16]u8;

/// The bytes of the list of partitions: 128 entries of 128 bytes.
pub const entries_bytes = 128 * 128;

/// C12A7328-F81F-11D2-BA4B-00A0C93EC93B. The first three parts of a GUID have their least significant byte first.
const system_partition_type: Guid = .{ 0x28, 0x73, 0x2a, 0xc1, 0x1f, 0xf8, 0xd2, 0x11, 0xba, 0x4b, 0x00, 0xa0, 0xc9, 0x3e, 0xc9, 0x3b };

/// Makes a GUID of version 8, which RFC 9562 keeps for values of a program's own, from the first bytes of a hash.
pub fn guid_of(hash: *const [32]u8) Guid {
    var guid: Guid = hash[0..16].*;
    guid[7] = 0x80 | (guid[7] & 0x0f);
    guid[8] = 0x80 | (guid[8] & 0x3f);
    return guid;
}

/// The GUID of the partition of a disk, which differs from that of the disk.
pub fn partition_of(disk: Guid) Guid {
    var guid = disk;
    guid[0] ^= 1;
    return guid;
}

pub const Table = struct {
    /// In bytes.
    block_size: u32,
    /// Of the whole disk.
    blocks: u64,
    /// The first and the last block of the partition.
    first_block: u64,
    last_block: u64,
    disk: Guid,

    pub const Copy = enum { primary, backup };

    /// The blocks of the list of partitions.
    pub fn entries_blocks(table: Table) u64 {
        return std.math.divCeil(u64, entries_bytes, table.block_size) catch unreachable;
    }

    /// Where the list of partitions starts.
    pub fn entries_block(table: Table, copy: Copy) u64 {
        return switch (copy) {
            .primary => 2,
            .backup => table.header_block(.backup) - table.entries_blocks(),
        };
    }

    pub fn header_block(table: Table, copy: Copy) u64 {
        return switch (copy) {
            .primary => 1,
            .backup => table.blocks - 1,
        };
    }

    pub fn entries(table: Table) [entries_bytes]u8 {
        var bytes: [entries_bytes]u8 = @splat(0);
        bytes[0..16].* = system_partition_type;
        bytes[16..32].* = partition_of(table.disk);
        put(u64, &bytes, 32, table.first_block);
        put(u64, &bytes, 40, table.last_block);
        // The name is UTF-16.
        for ("EFI system partition", 0..) |byte, index| bytes[56 + 2 * index] = byte;
        return bytes;
    }

    /// The start of the block with the header. The rest of the block is zero.
    pub fn header(table: Table, copy: Copy) [512]u8 {
        const header_bytes = 92;
        const other: Copy = if (copy == .primary) .backup else .primary;
        var bytes: [512]u8 = @splat(0);
        bytes[0..8].* = "EFI PART".*;
        put(u32, &bytes, 8, 0x00010000);
        put(u32, &bytes, 12, header_bytes);
        put(u64, &bytes, 24, table.header_block(copy));
        put(u64, &bytes, 32, table.header_block(other));
        // The blocks that a partition can use.
        put(u64, &bytes, 40, table.entries_block(.primary) + table.entries_blocks());
        put(u64, &bytes, 48, table.entries_block(.backup) - 1);
        bytes[56..72].* = table.disk;
        put(u64, &bytes, 72, table.entries_block(copy));
        put(u32, &bytes, 80, 128);
        put(u32, &bytes, 84, 128);
        put(u32, &bytes, 88, crc32(&table.entries()));
        put(u32, &bytes, 16, crc32(bytes[0..header_bytes]));
        return bytes;
    }

    /// Makes the start of a disk, or its end, with that copy of the table. All other bytes are zero.
    pub fn fill_end(table: Table, copy: Copy, bytes: []u8) void {
        const first_block = if (copy == .primary) 0 else table.blocks - bytes.len / table.block_size;
        @memset(bytes, 0);
        if (copy == .primary) bytes[0..512].* = table.protective_mbr();
        bytes[@intCast((table.header_block(copy) - first_block) * table.block_size)..][0..512].* = table.header(copy);
        bytes[@intCast((table.entries_block(copy) - first_block) * table.block_size)..][0..entries_bytes].* = table.entries();
    }

    /// The start of the first block. It says to a program that does not know the table that the disk is full.
    pub fn protective_mbr(table: Table) [512]u8 {
        var bytes: [512]u8 = @splat(0);
        const record = bytes[446..462];
        record[2] = 2;
        record[4] = 0xee;
        record[5..8].* = @splat(0xff);
        put(u32, record, 8, 1);
        put(u32, record, 12, @intCast(@min(table.blocks - 1, std.math.maxInt(u32))));
        bytes[510..512].* = .{ 0x55, 0xaa };
        return bytes;
    }
};

/// The GUID of a disk, from the start of its block 1. Null when the block has no header.
pub fn disk_of(block: []const u8) ?Guid {
    return if (std.mem.startsWith(u8, block, "EFI PART")) block[56..72].* else null;
}

/// The size of the data is small, so the table is fast enough. It needs no feature of the CPU.
fn crc32(bytes: []const u8) u32 {
    return stdx.hash.crc32(.table, 0, bytes);
}

fn put(comptime Int: type, bytes: []u8, offset: usize, value: Int) void {
    std.mem.writeInt(Int, bytes[offset..][0..@sizeOf(Int)], value, .little);
}

test "the two copies of a table" {
    const expect = std.testing.expectEqual;
    for ([_]u32{ 512, 4096 }) |block_size| {
        const table: Table = .{ .block_size = block_size, .blocks = 100_000, .first_block = 2048, .last_block = 90_000, .disk = guid_of(&@splat(0xff)) };
        for ([_]Table.Copy{ .primary, .backup }) |copy| {
            var header = table.header(copy);
            const sum = std.mem.readInt(u32, header[16..20], .little);
            header[16..20].* = @splat(0);
            try expect(crc32(header[0..92]), sum);
            try expect(table.header_block(copy), std.mem.readInt(u64, header[24..32], .little));
            try expect(table.disk, disk_of(&header).?);
        }
        try expect(99_999 - 16_384 / block_size, table.entries_block(.backup));
        var bytes: [128 << 10]u8 = undefined;
        table.fill_end(.primary, &bytes);
        try expect([2]u8{ 0x55, 0xaa }, bytes[510..512].*);
        try expect(table.disk, disk_of(bytes[block_size..]).?);
        table.fill_end(.backup, &bytes);
        try expect(table.disk, disk_of(bytes[bytes.len - block_size ..]).?);
        try std.testing.expectEqualSlices(u8, &table.entries(), bytes[bytes.len - block_size - entries_bytes ..][0..entries_bytes]);
        try std.testing.expect(!std.mem.eql(u8, &table.disk, &partition_of(table.disk)));
    }
    try expect(null, disk_of(&@as([512]u8, @splat(0))));
}

test "a GUID has a version and a variant" {
    try std.testing.expectEqual(Guid{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x8f, 0xbf, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff }, guid_of(&@splat(0xff)));
}
