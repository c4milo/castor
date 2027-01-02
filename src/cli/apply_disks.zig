//! Builds the disks that `castor apply` sends to AWS. castor does it before the first create, because a wrong key or a full disk would
//! leave only some of the resources.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");

const compile_kernels = @import("kernel_builds.zig").compile_kernels;
const DiskBuild = io_module.disk_file.DiskBuild;
const LayerFiles = io_module.LayerFiles;
const PrivateKey = io_module.PrivateKey;
const Signing = @import("signing.zig").Signing;
const TemporaryDisks = io_module.TemporaryDisks;

pub const Options = struct {
    /// The path of the private key that signs the disks with a certificate, or null.
    key: ?[]const u8 = null,
    /// The container program to use, or null for Docker, and then Podman.
    container_program: ?io_module.kernel_cache.ContainerProgram = null,
};

/// Builds `needed`, the disks that castor must send. It fails with `error.Refused` after it has written why to `reason`.
pub fn build_disks(process: std.process.Init, layers: *LayerFiles, options: Options, needed: []const *const castor.Disk, reason: *std.Io.Writer) !TemporaryDisks {
    const arena = layers.sources.arena;
    const builds = try arena.alloc(DiskBuild, needed.len);
    for (builds, needed) |*build, disk| build.* = .{ .image = disk, .signature = null };
    // `wipe` also clears the memory of a key that castor did not read.
    var key: PrivateKey = undefined;
    defer key.wipe();
    try (Signing{ .layers = layers, .key_path = options.key, .reason = reason }).sign(&.{}, builds, &key);
    var kernels = try compile_kernels(layers.sources.io, arena, layers.crypto, process.environ_map, &.{}, builds, options.container_program, reason);
    defer if (kernels) |*cache| cache.close();
    if (kernels) |*cache| {
        for (builds) |*build| build.kernels = cache;
    }
    std.debug.print("castor: building {d} {s}\n", .{ needed.len, if (needed.len == 1) "disk image" else "disk images" });
    return .init(process.gpa, layers, process.environ_map, builds, reason);
}
