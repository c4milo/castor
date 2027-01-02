//! Writes a disk image as one file, and hashes one for the name of an AMI. boot says what the disk has.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const KernelCache = @import("kernel_cache.zig").KernelCache;
const LayerFiles = @import("layer_files.zig").LayerFiles;
const source_files = @import("source_files.zig");
const system_files = @import("system_files.zig");

const Allocator = std.mem.Allocator;
const Io = std.Io;

/// A disk image to build, with the key that signs it when it has a certificate.
pub const DiskBuild = struct {
    image: *const castor.Disk,
    signature: ?system_files.Signature,
    /// Has each kernel that castor compiled. Null when no image of the file needs one.
    kernels: ?*const KernelCache = null,

    /// Writes the file `name` in `folder`, and returns its digest. The file appears only when it is complete. castor writes no
    /// zeros after the partition, so the file takes less space than its size on a file system that has sparse files.
    pub fn write(build: DiskBuild, gpa: Allocator, files: *LayerFiles, folder: Io.Dir, name: []const u8) !oci.Digest {
        const io = files.sources.io;
        var file = try folder.createFileAtomic(io, name, .{ .replace = true });
        defer file.deinit(io);
        const digest = try build.write_into(gpa, files, file.file);
        try file.replace(io);
        return digest;
    }

    /// Writes the disk to an empty file, and returns its digest.
    pub fn write_into(build: DiskBuild, gpa: Allocator, files: *LayerFiles, file: Io.File) !oci.Digest {
        // The kernel can have more than 100 MiB, so its memory is free again before the next disk image.
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        const source = source_of(files, build.image, build.kernels);
        const signer = if (build.signature) |signature| try signature.signer(files, arena.allocator()) else null;
        const parts = try source.read_parts(arena.allocator(), build.image.system.image.declaration.architecture);
        const plan = try plan_disk(files, build.image, parts, signer);
        var file_buffer: [64 << 10]u8 = undefined;
        var writer = file.writer(files.sources.io, &file_buffer);
        return write_all(&plan, files, &writer, source) catch |err| if (err == error.WriteFailed) writer.err orelse err else err;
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

fn plan_disk(files: *const LayerFiles, disk: *const castor.Disk, parts: boot.unified_kernel.Parts, signer: ?boot.signature.Signer) !boot.disk_image.Image {
    return .init(.{
        .crypto = files.crypto,
        .signer = signer,
        .cmdline = disk.declaration.cmdline,
        .system = parts,
    });
}

fn source_of(files: *LayerFiles, disk: *const castor.Disk, kernels: ?*const KernelCache) system_files.Source {
    var systems: castor.Systems = .{};
    systems.put(disk.system.image.declaration.architecture, disk.system);
    return .{ .files = files, .systems = systems, .kernels = kernels };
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
                error.FilesChanged => explain_image(disk, err),
                error.InvalidCertificate, error.UnsupportedKey => files.explain(disk.declaration.certificate.?, err),
                else => switch (disk.declaration.kernel) {
                    .path => |path| files.explain(path, err),
                    .linux_kernel => explain_image(disk, err),
                },
            },
        };
    };
    return .{ .descriptor = descriptor };
}

fn explain_image(disk: *const castor.Disk, err: anyerror) castor.FileReader.Refusal {
    return .{ .path = disk.system.image.declaration.name, .reason = source_files.reason(err) };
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
    const source = source_of(files, disk, null);
    const architecture = disk.system.image.declaration.architecture;
    const kernel = switch (disk.system.kernel) {
        .path => try source.read_kernel(arena.allocator(), architecture),
        // castor has this kernel only after a build, so the digest of its recipe takes its place. A kernel never has these
        // bytes, so a disk with the path of a kernel has another name.
        .linux_kernel => |kernel| blk: {
            const recipe: castor.KernelRecipe = .{ .kernel = kernel, .architecture = architecture };
            break :blk try arena.allocator().dupe(u8, &recipe.digest(files.crypto).text());
        },
    };
    const plan = try plan_disk(files, disk, try source.parts_with(architecture, kernel), null);
    try plan.write_start(out, source);
    return blob.finish();
}
