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
const stdx = @import("stdx");
const unified_kernel = @import("unified_kernel.zig");

const Writer = std.Io.Writer;

/// The unified kernel image on the medium. src/io/boot_programs/installer.zig opens it.
fn unified_kernel_name(architecture: oci.Architecture) *const disk.fat.Name {
    return switch (architecture) {
        .amd64 => "SYSX64  EFI",
        .arm64 => "SYSAA64 EFI",
    };
}

/// The section of the installer with the SHA-256 digest of the unified kernel image. src/io/boot_programs/installer.zig reads it.
const digest_section = ".sha256";
/// The section of the installer that says which disk gets the system. An installer for a computer with one disk has none.
const disk_section = ".disk";

const partition_offset = disk.iso9660.partition_sector * disk.iso9660.sector_size;
const block_size = unified_kernel.block_size;

pub const Error = Writer.Error || pe.Error || error{
    SigningFailed,
    /// The initramfs is not the one of the plan.
    FilesChanged,
};

pub const systems_max = std.enums.values(oci.Architecture).len;

/// What an ISO image is made of.
pub const Parts = struct {
    crypto: stdx.crypto.Context,
    /// The bytes of the certificate, in DER.
    certificate: []const u8,
    /// Null leaves out the signatures. Such an image is only for a digest, because no firmware with Secure Boot starts it.
    signer: ?Signer,
    cmdline: []const u8,
    /// Which disk gets the system. Null for the only disk.
    install_on: ?[]const u8 = null,
    /// One for each architecture, in the order of the architectures.
    systems: []const SystemParts,
};

pub const SystemParts = struct {
    kernel: unified_kernel.Parts,
    /// The program of castor that copies the system to a disk.
    installer: []const u8,
};

/// The signed programs of one architecture.
const System = struct {
    kernel: unified_kernel.UnifiedKernel,
    installer: pe.Program,
};

pub const Image = struct {
    parts: Parts,
    systems_memory: [systems_max]System,

    /// Plans the image, so that each size is known before the first byte.
    pub fn init(parts: Parts) pe.Error!Image {
        var image: Image = .{ .parts = parts, .systems_memory = undefined };
        const disk_bytes: u32 = if (parts.install_on) |text| @intCast(text.len) else 0;
        const sections = [_]pe.Section{ .{ .name = digest_section, .size = 32 }, .{ .name = disk_section, .size = disk_bytes } };
        const installer_sections = sections[0..if (parts.install_on == null) 1 else 2];
        for (image.systems_memory[0..parts.systems.len], parts.systems) |*system, system_parts| {
            system.* = .{
                .kernel = try .init(parts.crypto, parts.signer, parts.cmdline, system_parts.kernel),
                .installer = try .init(parts.crypto, parts.signer, system_parts.installer, installer_sections),
            };
        }
        return image;
    }

    fn systems(image: *const Image) []const System {
        return image.systems_memory[0..image.parts.systems.len];
    }

    /// Writes the image. `source.write_initramfs(architecture, writer)` writes an initramfs, and returns its descriptor.
    pub fn write(image: *const Image, out: *Writer, source: anytype) !void {
        const certificate = image.parts.certificate;
        var files_memory: [2 * systems_max + 1]disk.fat.File = undefined;
        var files: std.ArrayList(disk.fat.File) = .initBuffer(&files_memory);
        for (image.systems()) |system| {
            // The installer has the digest of the unified kernel image, so it comes after it.
            files.appendAssumeCapacity(.{ .folder = .boot, .name = unified_kernel_name(system.kernel.parts.architecture), .size = system.kernel.program.size });
            files.appendAssumeCapacity(.{ .folder = .boot, .name = unified_kernel.default_program_name(system.kernel.parts.architecture), .size = system.installer.size });
        }
        files.appendAssumeCapacity(.{ .folder = .root, .name = "CASTOR  CER", .size = @intCast(certificate.len) });
        const volume: disk.fat.Volume = .init(block_size, files.items);
        // The image has whole sectors of a CD.
        const table = unified_kernel.partition_table(volume, partition_offset, disk.iso9660.sector_size, image.disk_guid());
        try write_start(out, table, volume);
        try volume.start(out, std.mem.readInt(u32, table.disk[0..4], .little), partition_offset / block_size);
        for (image.systems(), 0..) |*system, index| {
            const digest = try system.kernel.write(out, source);
            try volume.end_file(out, files.items[2 * index]);
            try write_installer(system, out, &digest, image.parts.install_on);
            try volume.end_file(out, files.items[2 * index + 1]);
        }
        try out.writeAll(certificate);
        try volume.end_file(out, files.items[files.items.len - 1]);
        try volume.end(out);
        try out.splatByteAll(0, (table.entries_block(.backup) - table.last_block - 1) * block_size);
        try out.writeAll(&table.entries());
        try out.writeAll(&table.header(.backup));
    }

    fn disk_guid(image: *const Image) disk.gpt.Guid {
        const parts = image.parts;
        var memory: [systems_max]unified_kernel.Parts = undefined;
        for (memory[0..parts.systems.len], parts.systems) |*kernel, system| kernel.* = system.kernel;
        return unified_kernel.disk_guid(parts.crypto, parts.cmdline, parts.certificate, memory[0..parts.systems.len]);
    }
};

fn write_installer(system: *const System, out: *Writer, digest: *const [32]u8, install_on: ?[]const u8) Error!void {
    var buffer: [4096]u8 = undefined;
    var stream: pe.Stream = undefined;
    try system.installer.start(&stream, out, &buffer);
    try stream.writer().writeAll(digest);
    try stream.end_section(digest.len);
    if (install_on) |text| {
        try stream.writer().writeAll(text);
        try stream.end_section(@intCast(text.len));
    }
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

const TestSource = unified_kernel.TestSource;
const find_section = unified_kernel.find_section;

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
        system.* = .{ .kernel = .{ .architecture = architecture, .stub = program, .kernel = program, .initramfs = .of(crypto, source.bytes) }, .installer = program };
    }
    const image: Image = try .init(.{ .crypto = crypto, .certificate = certificate.bytes, .signer = signer, .cmdline = "console=ttyS0", .install_on = "smallest_disk", .systems = &systems });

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
        const system = bytes[system_start..][0..planned.kernel.program.size];
        position = std.mem.findPos(u8, bytes, system_start + system.len, "MZ").?;
        const digest = oci.Descriptor.of(crypto, system).digest.bytes;
        try testing.expectEqualStrings(&digest, find_section(bytes[position..], digest_section));
        try testing.expectEqualStrings("smallest_disk", find_section(bytes[position..], disk_section));
        position += planned.installer.size;
        try testing.expectEqualStrings("console=ttyS0", find_section(system, unified_kernel.cmdline_section));
        try testing.expectEqualStrings(source.bytes, find_section(system, unified_kernel.initramfs_section));
        // The kernel has no signature that lets it start without its command line and its initramfs.
        try testing.expectEqualSlices(u8, planned.kernel.parts.kernel, find_section(system, unified_kernel.kernel_section));
        try testing.expectEqual(1, std.mem.count(u8, system, certificate.bytes));
    }

    var discard_buffer: [64]u8 = undefined;
    var discarding: Writer.Discarding = .init(&discard_buffer);
    try testing.expectError(error.FilesChanged, image.write(&discarding.writer, TestSource{ .bytes = "other" }));
}
