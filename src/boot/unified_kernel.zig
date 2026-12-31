//! A unified kernel image: one EFI program with a Linux kernel, its command line and the initramfs. An ISO image and a disk
//! image both have one for each system.
const std = @import("std");
const disk = @import("disk");
const oci = @import("oci");
const pe = @import("pe.zig");
const stdx = @import("stdx");
const Signer = @import("signature.zig").Signer;

const Writer = std.Io.Writer;

/// The sections of a unified kernel image. src/io/boot_programs/stub.zig reads them.
pub const cmdline_section = ".cmdline";
pub const kernel_section = ".linux";
pub const initramfs_section = ".initrd";

/// The program that the firmware starts from a disk with no boot entry of its own. Section 3.5.1.1 of the UEFI specification
/// has the name for each architecture.
pub fn default_program_name(architecture: oci.Architecture) *const disk.fat.Name {
    return switch (architecture) {
        .amd64 => "BOOTX64 EFI",
        .arm64 => "BOOTAA64EFI",
    };
}

pub const Parts = struct {
    architecture: oci.Architecture,
    /// The program of castor that starts the kernel.
    stub: []const u8,
    kernel: []const u8,
    initramfs: oci.Descriptor,

    /// Writes what makes this system different from others. Each part says where it ends.
    fn write_contents(parts: Parts, out: *Writer) Writer.Error!void {
        try out.print("{d}\x00", .{parts.kernel.len});
        try out.writeAll(parts.kernel);
        try out.writeAll(&parts.initramfs.digest.bytes);
    }
};

pub const UnifiedKernel = struct {
    parts: Parts,
    cmdline: []const u8,
    program: pe.Program,

    /// Plans the program, so that its size is known before its first byte. Without a signer, it has no signature.
    pub fn init(crypto: stdx.crypto.Context, signer: ?Signer, cmdline: []const u8, parts: Parts) pe.Error!UnifiedKernel {
        return .{ .parts = parts, .cmdline = cmdline, .program = try .init(crypto, signer, parts.stub, &.{
            .{ .name = cmdline_section, .size = @intCast(cmdline.len) },
            .{ .name = kernel_section, .size = @intCast(parts.kernel.len) },
            .{ .name = initramfs_section, .size = @intCast(parts.initramfs.size) },
        }) };
    }

    /// Writes the program, and returns its digest. `source.write_initramfs(architecture, writer)` writes the initramfs, and
    /// returns its descriptor.
    pub fn write(kernel: *const UnifiedKernel, out: *Writer, source: anytype) ![32]u8 {
        const parts = kernel.parts;
        var blob_buffer: [4096]u8 = undefined;
        var blob: oci.BlobWriter = .init(kernel.program.crypto, out, &blob_buffer);
        var buffer: [4096]u8 = undefined;
        var stream: pe.Stream = undefined;
        try kernel.program.start(&stream, &blob.hashed.writer, &buffer);
        try stream.writer().writeAll(kernel.cmdline);
        try stream.end_section(@intCast(kernel.cmdline.len));
        // The kernel gets no signature of its own, and src/io/boot_programs/stub.zig says why.
        try stream.writer().writeAll(parts.kernel);
        try stream.end_section(@intCast(parts.kernel.len));
        const initramfs = try source.write_initramfs(parts.architecture, stream.writer());
        if (!std.meta.eql(initramfs, parts.initramfs)) return error.FilesChanged;
        try stream.end_section(@intCast(initramfs.size));
        try stream.end();
        return (try blob.finish()).digest.bytes;
    }
};

/// Of a disk, and of its FAT32 volume.
pub const block_size = 512;

/// The table of a disk whose only partition has `volume`. The size of the disk is a whole number of `size_unit` bytes.
pub fn partition_table(volume: disk.fat.Volume, partition_offset: u64, size_unit: u64, guid: disk.gpt.Guid) disk.gpt.Table {
    const first_block = partition_offset / block_size;
    const end_block = first_block + volume.sectors();
    // After the partition come the list of partitions and the header.
    const blocks = std.mem.alignForward(u64, end_block + disk.gpt.entries_bytes / block_size + 1, size_unit / block_size);
    return .{ .block_size = block_size, .blocks = blocks, .first_block = first_block, .last_block = end_block - 1, .disk = guid };
}

/// Two disks with other contents have other GUIDs. `certificate` is empty for a disk without one.
pub fn disk_guid(crypto: stdx.crypto.Context, cmdline: []const u8, certificate: []const u8, systems: []const Parts) disk.gpt.Guid {
    var discard_buffer: [64]u8 = undefined;
    var discarding: Writer.Discarding = .init(&discard_buffer);
    var buffer: [4096]u8 = undefined;
    var blob: oci.BlobWriter = .init(crypto, &discarding.writer, &buffer);
    const descriptor = write_disk_contents(&blob, cmdline, certificate, systems) catch unreachable; // the writer keeps nothing
    return disk.gpt.guid_of(&descriptor.digest.bytes);
}

fn write_disk_contents(blob: *oci.BlobWriter, cmdline: []const u8, certificate: []const u8, systems: []const Parts) Writer.Error!oci.Descriptor {
    const out = &blob.hashed.writer;
    try out.print("{s}\x00", .{cmdline});
    try out.writeAll(certificate);
    for (systems) |system| try system.write_contents(out);
    return blob.finish();
}

/// The files of a test, which are always the same.
pub const TestSource = struct {
    bytes: []const u8,

    pub fn write_initramfs(source: TestSource, _: oci.Architecture, out: *Writer) Writer.Error!oci.Descriptor {
        try out.writeAll(source.bytes);
        return oci.Descriptor.of(oci.test_crypto(), source.bytes);
    }
};

/// The data of a section of the first program that has it. The header of a section has the size of the data at 8 and its
/// place in the file at 20.
pub fn find_section(bytes: []const u8, name: []const u8) []const u8 {
    const program = std.mem.find(u8, bytes, "MZ").?;
    const header = bytes[std.mem.find(u8, bytes, name).?..];
    const size = std.mem.readInt(u32, header[8..12], .little);
    return bytes[program + std.mem.readInt(u32, header[20..24], .little) ..][0..size];
}
