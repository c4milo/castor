//! Writes a disk image: a disk with one system, for a virtual machine that starts from it.
//!
//! 1. A partition table.
//! 2. The EFI system partition with the unified kernel image, under the name that firmware looks for on each disk.
//! 3. Zeros.
//! 4. The second copy of the partition table, at the end of the disk.
//!
//! The size is a whole number of GiB, because the volumes of a cloud have such sizes. On a larger disk, the second copy of
//! the table would not be at the end.
const std = @import("std");
const disk = @import("disk");
const oci = @import("oci");
const pe = @import("pe.zig");
const Signer = @import("signature.zig").Signer;
const stdx = @import("stdx");
const unified_kernel = @import("unified_kernel.zig");

const Writer = std.Io.Writer;

const block_size = unified_kernel.block_size;
/// Partitions start at 1 MiB on most disks, so that they fit the blocks of each device.
const partition_offset = 1 << 20;
const size_unit = 1 << 30;

pub const Parts = struct {
    crypto: stdx.crypto.Context,
    /// Null for a disk without a signature.
    signer: ?Signer,
    cmdline: []const u8,
    system: unified_kernel.Parts,
};

pub const Image = struct {
    kernel: unified_kernel.UnifiedKernel,
    table: disk.gpt.Table,

    /// Plans the disk, so that each size is known before the first byte.
    pub fn init(parts: Parts) pe.Error!Image {
        const certificate = if (parts.signer) |signer| signer.certificate.bytes else "";
        const kernel: unified_kernel.UnifiedKernel = try .init(parts.crypto, parts.signer, parts.cmdline, parts.system);
        const guid = unified_kernel.disk_guid(parts.crypto, parts.cmdline, certificate, &.{parts.system});
        const volume: disk.fat.Volume = .init(block_size, &.{file_of(kernel)});
        return .{ .kernel = kernel, .table = unified_kernel.partition_table(volume, partition_offset, size_unit, guid) };
    }

    /// Writes the disk up to the end of its partition. `source` is that of `UnifiedKernel.write`.
    ///
    /// Two disks with the same start are the same, because the partition table has the size of the disk.
    pub fn write_start(image: *const Image, out: *Writer, source: anytype) !void {
        const file = file_of(image.kernel);
        const volume: disk.fat.Volume = .init(block_size, &.{file});
        var start: [partition_offset]u8 = undefined;
        image.table.fill_end(.primary, &start);
        try out.writeAll(&start);
        try volume.start(out, std.mem.readInt(u32, image.table.disk[0..4], .little), partition_offset / block_size);
        _ = try image.kernel.write(out, source);
        try volume.end_file(out, file);
        try volume.end(out);
    }

    /// The zeros between what `write_start` and `write_end` write.
    pub fn zeros(image: *const Image) u64 {
        return (image.table.entries_block(.backup) - image.table.last_block - 1) * block_size;
    }

    pub fn write_end(image: *const Image, out: *Writer) Writer.Error!void {
        try out.writeAll(&image.table.entries());
        try out.writeAll(&image.table.header(.backup));
    }

    /// In bytes.
    pub fn size(image: *const Image) u64 {
        return image.table.blocks * block_size;
    }
};

fn file_of(kernel: unified_kernel.UnifiedKernel) disk.fat.File {
    return .{ .folder = .boot, .name = unified_kernel.default_program_name(kernel.parts.architecture), .size = kernel.program.size };
}

const testing = std.testing;
const Certificate = @import("Certificate.zig");
const find_section = unified_kernel.find_section;
const PrivateKey = @import("PrivateKey.zig");
const TestSource = unified_kernel.TestSource;

/// The start of the disk with this system. The caller frees it.
fn write_test_start(image: *const Image, source: TestSource) ![]u8 {
    var output: Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try image.write_start(&output.writer, source);
    return output.toOwnedSlice();
}

test "a disk has one system, in whole GiB" {
    const crypto = oci.test_crypto();
    const source: TestSource = .{ .bytes = "the files" ** 100 };
    for ([_]oci.Architecture{ .amd64, .arm64 }, [_][]const u8{ "BOOTX64 EFI", "BOOTAA64EFI" }) |architecture, name| {
        const program = pe.test_program(architecture);
        const system: unified_kernel.Parts = .{ .architecture = architecture, .stub = &program, .kernel = &program, .initramfs = .of(crypto, source.bytes) };
        const image: Image = try .init(.{ .crypto = crypto, .signer = null, .cmdline = "console=ttyS0", .system = system });
        const start = try write_test_start(&image, source);
        defer testing.allocator.free(start);
        var end_memory: [disk.gpt.entries_bytes + block_size]u8 = undefined;
        var end: Writer = .fixed(&end_memory);
        try image.write_end(&end);
        try testing.expectEqual(1 << 30, image.size());
        try testing.expectEqual(image.size(), start.len + image.zeros() + end.buffered().len);
        try testing.expectEqual(image.table.disk, disk.gpt.disk_of(start[block_size..]).?);
        try testing.expectEqual(image.table.disk, disk.gpt.disk_of(end_memory[disk.gpt.entries_bytes..]).?);
        try testing.expect(std.mem.find(u8, start, name) != null);

        const kernel = start[std.mem.find(u8, start, "MZ").?..][0..image.kernel.program.size];
        try testing.expectEqualStrings("console=ttyS0", find_section(kernel, unified_kernel.cmdline_section));
        try testing.expectEqualStrings(source.bytes, find_section(kernel, unified_kernel.initramfs_section));
        try testing.expectEqualSlices(u8, &program, find_section(kernel, unified_kernel.kernel_section));
        // Without a signer, the program says that it has no signature.
        try testing.expect(std.mem.allEqual(u8, kernel[0x58 + 144 ..][0..8], 0));

        const other: Image = try .init(.{ .crypto = crypto, .signer = null, .cmdline = "console=ttyS1", .system = system });
        try testing.expect(!std.mem.eql(u8, &image.table.disk, &other.table.disk));
        try testing.expectError(error.FilesChanged, write_test_start(&image, .{ .bytes = "other" }));
    }
}

test "a disk with a certificate has one signature" {
    const crypto = oci.test_crypto();
    var certificate_memory: [Certificate.test_certificate.len]u8 = undefined;
    const certificate: Certificate = try .parse(Certificate.test_certificate, &certificate_memory);
    var key: PrivateKey = undefined;
    try key.init(crypto, PrivateKey.test_key, certificate);
    var signer_memory: [8192]u8 = undefined;
    const signer: Signer = .{ .crypto = crypto, .key = &key, .certificate = certificate, .memory = &signer_memory };
    const program = pe.test_program(.amd64);
    const source: TestSource = .{ .bytes = "the files" };
    const image: Image = try .init(.{ .crypto = crypto, .signer = signer, .cmdline = "", .system = .{ .architecture = .amd64, .stub = &program, .kernel = &program, .initramfs = .of(crypto, source.bytes) } });
    const start = try write_test_start(&image, source);
    defer testing.allocator.free(start);
    try testing.expectEqual(1, std.mem.count(u8, start, certificate.bytes));
}
