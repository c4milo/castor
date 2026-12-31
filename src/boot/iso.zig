//! Writes an ISO image. The same bytes work as a CD and as a USB disk:
//!
//! 1. A partition table, for a USB disk.
//! 2. An ISO 9660 image whose El Torito catalog names the partition, for a CD.
//! 3. The EFI system partition. For each architecture, it has an installer and a unified kernel image, which is one EFI
//!    program with the kernel, its command line and the initramfs. It also has the certificate.
//! 4. The second copy of the partition table.
//!
//! Firmware starts the installer whose name has its own architecture, and that one copies its unified kernel image to a
//! disk.
const std = @import("std");
const disk = @import("disk");
const oci = @import("oci");
const pe = @import("pe.zig");
const Signer = @import("signature.zig").Signer;

const Writer = std.Io.Writer;

/// The program that the firmware starts from a disk with no boot entry of its own. Section 3.5.1.1 of the UEFI specification
/// has the name for each architecture.
fn default_program_name(architecture: oci.Architecture) *const disk.fat.Name {
    return switch (architecture) {
        .amd64 => "BOOTX64 EFI",
        .arm64 => "BOOTAA64EFI",
    };
}

/// The unified kernel image on the medium. src/io/boot_programs/installer.zig opens it.
fn unified_kernel_name(architecture: oci.Architecture) *const disk.fat.Name {
    return switch (architecture) {
        .amd64 => "SYSX64  EFI",
        .arm64 => "SYSAA64 EFI",
    };
}

/// The sections of a unified kernel image. src/io/boot_programs/stub.zig reads them.
const cmdline_section = ".cmdline";
const kernel_section = ".linux";
const initramfs_section = ".initrd";
/// The section of the installer with the SHA-256 digest of the unified kernel image. src/io/boot_programs/installer.zig reads it.
const digest_section = ".sha256";

const partition_offset = disk.iso9660.partition_sector * disk.iso9660.sector_size;
/// Of a USB disk, and of the FAT32 volume.
const block_size = 512;

pub const Error = Writer.Error || pe.Error || error{
    SigningFailed,
    /// The initramfs is not the one of the plan.
    FilesChanged,
};

pub const systems_max = std.enums.values(oci.Architecture).len;

/// What an ISO image is made of.
pub const Parts = struct {
    signer: Signer,
    cmdline: []const u8,
    /// One for each architecture, in the order of the architectures.
    systems: []const SystemParts,
};

pub const SystemParts = struct {
    architecture: oci.Architecture,
    /// The programs of castor.
    stub: []const u8,
    installer: []const u8,
    kernel: []const u8,
    initramfs: oci.Descriptor,
};

/// The signed programs of one architecture.
const System = struct {
    parts: SystemParts,
    unified_kernel: pe.SignedProgram,
    installer: pe.SignedProgram,
};

pub const Image = struct {
    parts: Parts,
    systems_memory: [systems_max]System,

    /// Plans the image, so that each size is known before the first byte.
    pub fn init(parts: Parts) pe.Error!Image {
        var image: Image = .{ .parts = parts, .systems_memory = undefined };
        for (image.systems_memory[0..parts.systems.len], parts.systems) |*system, system_parts| {
            system.* = .{
                .parts = system_parts,
                .unified_kernel = try .init(parts.signer, system_parts.stub, &.{
                    .{ .name = cmdline_section, .size = @intCast(parts.cmdline.len) },
                    .{ .name = kernel_section, .size = @intCast(system_parts.kernel.len) },
                    .{ .name = initramfs_section, .size = @intCast(system_parts.initramfs.size) },
                }),
                .installer = try .init(parts.signer, system_parts.installer, &.{.{ .name = digest_section, .size = 32 }}),
            };
        }
        return image;
    }

    fn systems(image: *const Image) []const System {
        return image.systems_memory[0..image.parts.systems.len];
    }

    /// Writes the image. `source.write_initramfs(architecture, writer)` writes an initramfs, and returns its descriptor.
    pub fn write(image: *const Image, out: *Writer, source: anytype) !void {
        const certificate = image.parts.signer.certificate.bytes;
        var files_memory: [2 * systems_max + 1]disk.fat.File = undefined;
        var files: std.ArrayList(disk.fat.File) = .initBuffer(&files_memory);
        for (image.systems()) |system| {
            // The installer has the digest of the unified kernel image, so it comes after it.
            files.appendAssumeCapacity(.{ .folder = .boot, .name = unified_kernel_name(system.parts.architecture), .size = system.unified_kernel.size });
            files.appendAssumeCapacity(.{ .folder = .boot, .name = default_program_name(system.parts.architecture), .size = system.installer.size });
        }
        files.appendAssumeCapacity(.{ .folder = .root, .name = "CASTOR  CER", .size = @intCast(certificate.len) });
        const volume: disk.fat.Volume = .init(block_size, files.items);
        const table = image.partition_table(volume);
        try write_start(out, table, volume);
        try volume.start(out, std.mem.readInt(u32, table.disk[0..4], .little), partition_offset / block_size);
        for (image.systems(), 0..) |*system, index| {
            const digest = try image.write_unified_kernel(system, out, source);
            try volume.end_file(out, files.items[2 * index]);
            try write_installer(system, out, &digest);
            try volume.end_file(out, files.items[2 * index + 1]);
        }
        try out.writeAll(certificate);
        try volume.end_file(out, files.items[files.items.len - 1]);
        try volume.end(out);
        try out.splatByteAll(0, (table.entries_block(.backup) - table.last_block - 1) * block_size);
        try out.writeAll(&table.entries());
        try out.writeAll(&table.header(.backup));
    }

    fn partition_table(image: *const Image, volume: disk.fat.Volume) disk.gpt.Table {
        const first_block = partition_offset / block_size;
        const end_block = first_block + volume.sectors();
        // After the partition come the list of partitions and the header. The image has whole sectors of a CD.
        const blocks = std.mem.alignForward(u64, end_block + disk.gpt.entries_bytes / block_size + 1, disk.iso9660.sector_size / block_size);
        return .{ .block_size = block_size, .blocks = blocks, .first_block = first_block, .last_block = end_block - 1, .disk = image.disk_guid() };
    }

    /// Two images with other contents have other GUIDs.
    fn disk_guid(image: *const Image) disk.gpt.Guid {
        const parts = image.parts;
        var discard_buffer: [64]u8 = undefined;
        var discarding: Writer.Discarding = .init(&discard_buffer);
        var buffer: [4096]u8 = undefined;
        var blob: oci.BlobWriter = .init(parts.signer.crypto, &discarding.writer, &buffer);
        const descriptor = write_contents(parts, &blob) catch unreachable; // the writer keeps nothing
        return disk.gpt.guid_of(&descriptor.digest.bytes);
    }

    /// Writes the unified kernel image, and returns its digest.
    fn write_unified_kernel(image: *const Image, system: *const System, out: *Writer, source: anytype) ![32]u8 {
        var blob_buffer: [4096]u8 = undefined;
        var blob: oci.BlobWriter = .init(image.parts.signer.crypto, out, &blob_buffer);
        var buffer: [4096]u8 = undefined;
        var stream: pe.Stream = undefined;
        try system.unified_kernel.start(&stream, &blob.hashed.writer, &buffer);
        try stream.writer().writeAll(image.parts.cmdline);
        try stream.end_section(@intCast(image.parts.cmdline.len));
        // The kernel gets no signature of its own, and src/io/boot_programs/stub.zig says why.
        try stream.writer().writeAll(system.parts.kernel);
        try stream.end_section(@intCast(system.parts.kernel.len));
        const initramfs = try source.write_initramfs(system.parts.architecture, stream.writer());
        if (!std.meta.eql(initramfs, system.parts.initramfs)) return error.FilesChanged;
        try stream.end_section(@intCast(initramfs.size));
        try stream.end();
        return (try blob.finish()).digest.bytes;
    }
};

/// Writes what makes an image different from others. Each part says where it ends.
fn write_contents(parts: Parts, blob: *oci.BlobWriter) Writer.Error!oci.Descriptor {
    const out = &blob.hashed.writer;
    try out.print("{s}\x00", .{parts.cmdline});
    try out.writeAll(parts.signer.certificate.bytes);
    for (parts.systems) |system| {
        try out.print("{d}\x00", .{system.kernel.len});
        try out.writeAll(system.kernel);
        try out.writeAll(&system.initramfs.digest.bytes);
    }
    return blob.finish();
}

fn write_installer(system: *const System, out: *Writer, digest: *const [32]u8) Error!void {
    var buffer: [4096]u8 = undefined;
    var stream: pe.Stream = undefined;
    try system.installer.start(&stream, out, &buffer);
    try stream.writer().writeAll(digest);
    try stream.end_section(digest.len);
    try stream.end();
}

/// Writes all that comes before the partition.
fn write_start(out: *Writer, table: disk.gpt.Table, volume: disk.fat.Volume) Writer.Error!void {
    try out.writeAll(&table.protective_mbr());
    try out.writeAll(&table.header(.primary));
    try out.writeAll(&table.entries());
    try out.splatByteAll(0, disk.iso9660.system_area_bytes - 2 * block_size - disk.gpt.entries_bytes);
    const sectors: u32 = @intCast(table.blocks * block_size / disk.iso9660.sector_size);
    try (disk.iso9660.Image{ .sectors = sectors, .partition_size = volume.sectors() * block_size }).write(out);
}

const testing = std.testing;
const Certificate = @import("Certificate.zig");
const PrivateKey = @import("PrivateKey.zig");

const TestSource = struct {
    bytes: []const u8,

    fn write_initramfs(source: TestSource, _: oci.Architecture, out: *Writer) Writer.Error!oci.Descriptor {
        try out.writeAll(source.bytes);
        return oci.Descriptor.of(oci.test_crypto(), source.bytes);
    }
};

test "an image has a unified kernel image for each architecture, and an installer that knows its digest" {
    const certificate_text = Certificate.test_certificate;
    var certificate_memory: [certificate_text.len]u8 = undefined;
    const certificate: Certificate = try .parse(certificate_text, &certificate_memory);
    const crypto = oci.test_crypto();
    var key: PrivateKey = undefined;
    try key.init(crypto, PrivateKey.test_key, certificate);
    var signer_memory: [8192]u8 = undefined;
    const signer: Signer = .{ .crypto = crypto, .key = &key, .certificate = certificate, .memory = &signer_memory };
    const source: TestSource = .{ .bytes = "the files" ** 100 };
    const programs = [_][1024]u8{ pe.test_program(.amd64), pe.test_program(.arm64) };
    var systems: [2]SystemParts = undefined;
    for (&systems, &programs, [_]oci.Architecture{ .amd64, .arm64 }) |*system, *program, architecture| {
        system.* = .{ .architecture = architecture, .stub = program, .installer = program, .kernel = program, .initramfs = .of(crypto, source.bytes) };
    }
    const image: Image = try .init(.{ .signer = signer, .cmdline = "console=ttyS0", .systems = &systems });

    var output: Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try image.write(&output.writer, source);
    const bytes = output.written();
    // Each copy of the partition table is where the other one says, so the size of the file is right.
    try testing.expectEqual(0, bytes.len % disk.iso9660.sector_size);
    const guid = disk.gpt.disk_of(bytes[block_size..][0..block_size]).?;
    try testing.expectEqual(guid, disk.gpt.disk_of(bytes[bytes.len - block_size ..][0..block_size]).?);

    var position: usize = partition_offset;
    for (image.systems()) |planned| {
        const system_start = std.mem.findPos(u8, bytes, position, "MZ").?;
        const system = bytes[system_start..][0..planned.unified_kernel.size];
        position = std.mem.findPos(u8, bytes, system_start + system.len, "MZ").?;
        const digest = oci.Descriptor.of(crypto, system).digest.bytes;
        try testing.expectEqualStrings(&digest, find_section(bytes[position..], digest_section));
        position += planned.installer.size;
        try testing.expectEqualStrings("console=ttyS0", find_section(system, cmdline_section));
        try testing.expectEqualStrings(source.bytes, find_section(system, initramfs_section));
        // The kernel has no signature that lets it start without its command line and its initramfs.
        try testing.expectEqualSlices(u8, planned.parts.kernel, find_section(system, kernel_section));
        try testing.expectEqual(1, std.mem.count(u8, system, certificate.bytes));
    }

    var discard_buffer: [64]u8 = undefined;
    var discarding: Writer.Discarding = .init(&discard_buffer);
    try testing.expectError(error.FilesChanged, image.write(&discarding.writer, TestSource{ .bytes = "other" }));
}

/// The data of a section of the first program that has it. The header of a section has the size of the data at 8 and its
/// place in the file at 20.
fn find_section(bytes: []const u8, name: []const u8) []const u8 {
    const program = std.mem.find(u8, bytes, "MZ").?;
    const header = bytes[std.mem.find(u8, bytes, name).?..];
    const size = std.mem.readInt(u32, header[8..12], .little);
    return bytes[program + std.mem.readInt(u32, header[20..24], .little) ..][0..size];
}
