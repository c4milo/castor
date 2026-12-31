//! Writes a disk image as one file, and hashes one for the name of an AMI. boot says what the disk has.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const LayerFiles = @import("layer_files.zig").LayerFiles;
const source_files = @import("source_files.zig");
const system_files = @import("system_files.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// A disk image to build, with the key that signs it when it has a certificate.
pub const DiskBuild = struct {
    image: *const castor.Disk,
    signature: ?system_files.Signature,

    /// Writes the file `name` in `folder`, and returns its digest. The file appears only when it is complete. castor writes no
    /// zeros after the partition, so the file takes less space than its size on a file system that has sparse files.
    pub fn write(build: DiskBuild, gpa: Allocator, files: *LayerFiles, folder: Io.Dir, name: []const u8) !oci.Digest {
        const io = files.sources.io;
        // The kernel can have more than 100 MiB, so its memory is free again before the next disk image.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const source = source_of(files, build.image);
        const signer = if (build.signature) |signature| try signature.signer(files, arena.allocator()) else null;
        const plan = try plan_disk(arena.allocator(), source, build.image, signer);
        var file = try folder.createFileAtomic(io, name, .{ .replace = true });
        defer file.deinit(io);
        var file_buffer: [64 << 10]u8 = undefined;
        var writer = file.file.writer(io, &file_buffer);
        const digest = write_all(&plan, files, &writer, source) catch |err| return if (err == error.WriteFailed) writer.err orelse err else err;
        try file.replace(io);
        return digest;
    }
};

fn write_all(plan: *const boot.disk_image.Image, files: *const LayerFiles, writer: *Io.File.Writer, source: system_files.Source) !oci.Digest {
    var buffer: [64 << 10]u8 = undefined;
    var blob: oci.BlobWriter = .init(files.crypto, &writer.interface, &buffer);
    const out = &blob.hashed.writer;
    try plan.write_start(out, source);
    try out.flush();
    // The digest covers the zeros, and the file gets them without a write.
    const zeros: [64 << 10]u8 = @splat(0);
    var left = plan.zeros();
    while (left > 0) {
        const length: usize = @intCast(@min(left, zeros.len));
        blob.hashed.hasher.update(zeros[0..length]);
        left -= length;
    }
    try writer.seekTo(writer.logicalPos() + plan.zeros());
    try plan.write_end(out);
    const descriptor = try blob.finish();
    try writer.interface.flush();
    std.debug.assert(descriptor.size == plan.size());
    return descriptor.digest;
}

/// Reads the system of a disk for boot. The result keeps memory of `arena`.
fn plan_disk(arena: Allocator, source: system_files.Source, disk: *const castor.Disk, signer: ?boot.signature.Signer) !boot.disk_image.Image {
    return .init(.{
        .crypto = source.files.crypto,
        .signer = signer,
        .cmdline = disk.declaration.cmdline,
        .system = try source.read_parts(arena, disk.image.declaration.architecture),
    });
}

fn source_of(files: *LayerFiles, disk: *const castor.Disk) system_files.Source {
    var systems: castor.Systems = .{};
    systems.put(disk.image.declaration.architecture, .{ .image = disk.image, .kernel = disk.declaration.kernel });
    return .{ .files = files, .systems = systems };
}

/// The function `hash_disk` of a `castor.FileReader`.
pub fn hash_disk(context: ?*anyopaque, disk: *const castor.Disk) castor.FileReader.Layer {
    const files: *LayerFiles = @ptrCast(@alignCast(context.?));
    const descriptor = write_hash(files, disk) catch |err| {
        // The checks of `disk_image` read the same files before, so another error than this one means that a file changed.
        return .{
            .refused = switch (err) {
                error.Refused => files.refusal,
                // No single file is known, so the message names the OCI image.
                error.FilesChanged => .{ .path = disk.image.declaration.name, .reason = source_files.reason(err) },
                error.InvalidCertificate, error.UnsupportedKey => files.explain(disk.declaration.certificate.?, err),
                else => files.explain(disk.declaration.kernel, err),
            },
        };
    };
    return .{ .descriptor = descriptor };
}

fn write_hash(files: *LayerFiles, disk: *const castor.Disk) !oci.Descriptor {
    // The memory of `files` stays until the end of castor, and the kernel can have more than 100 MiB.
    var arena: std.heap.ArenaAllocator = .init(std.heap.page_allocator);
    defer arena.deinit();
    var discard_buffer: [64]u8 = undefined;
    var discarding: Io.Writer.Discarding = .init(&discard_buffer);
    var buffer: [64 << 10]u8 = undefined;
    var blob: oci.BlobWriter = .init(files.crypto, &discarding.writer, &buffer);
    const out = &blob.hashed.writer;
    if (disk.declaration.certificate) |path| try out.writeAll((try system_files.read_certificate(files, path)).bytes);
    const source = source_of(files, disk);
    const plan = try plan_disk(arena.allocator(), source, disk, null);
    try plan.write_start(out, source);
    return blob.finish();
}
