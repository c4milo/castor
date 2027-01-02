//! Compiles the kernels of the ISO images and the disk images, before castor writes the first image or creates the first resource.
const std = @import("std");
const castor = @import("castor");
const DiskBuild = @import("io").disk_file.DiskBuild;
const IsoBuild = @import("io").iso_file.IsoBuild;
const kernel_cache = @import("io").kernel_cache;
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const KernelCache = kernel_cache.KernelCache;
const Recipe = castor.KernelRecipe;

/// Compiles each kernel that the cache does not have, and returns the cache. Null when no image needs a kernel that castor
/// compiles. Writes what is wrong to `reason` before it fails. `wanted` is the container program that the person named.
pub fn compile_kernels(io: std.Io, arena: std.mem.Allocator, crypto: stdx.crypto.Context, environment: *const std.process.Environ.Map, isos: []const IsoBuild, disks: []const DiskBuild, wanted: ?kernel_cache.ContainerProgram, reason: *std.Io.Writer) !?KernelCache {
    if (!needs_cache(isos, disks)) return null;
    var cache = KernelCache.open(io, arena, crypto, environment) catch |err| {
        try reason.print("cannot open the cache of the kernels: {s}", .{words_of(err)});
        return error.Refused;
    };
    errdefer cache.close();
    const compiler: Compiler = .{ .cache = &cache, .arena = arena, .wanted = wanted, .reason = reason };
    for (isos) |iso| {
        var systems = iso.image.systems;
        var iterator = systems.iterator();
        while (iterator.next()) |entry| try compiler.compile_system(iso.image, entry.value.*);
    }
    for (disks) |disk| try compiler.compile_system(disk.image, disk.image.system);
    return cache;
}

fn needs_cache(isos: []const IsoBuild, disks: []const DiskBuild) bool {
    for (isos) |iso| {
        for (iso.image.declaration.kernels.entries) |kernel| {
            if (kernel.value == .linux_kernel) return true;
        }
    }
    for (disks) |disk| {
        if (disk.image.declaration.kernel == .linux_kernel) return true;
    }
    return false;
}

const Compiler = struct {
    cache: *const KernelCache,
    arena: std.mem.Allocator,
    wanted: ?kernel_cache.ContainerProgram,
    reason: *std.Io.Writer,

    /// Compiles the kernel of one system. `image` is the ISO image or the disk image that has the system.
    fn compile_system(compiler: Compiler, image: anytype, system: castor.System) !void {
        const kernel = switch (system.kernel) {
            .path => return,
            .linux_kernel => |kernel| kernel,
        };
        const architecture = system.image.declaration.architecture;
        const size = try compiler.compile_kernel(.{ .kernel = kernel, .architecture = architecture });
        // The run of the file did not know the size of this kernel.
        if (size + system.image.layer.size <= castor.limits.system_bytes_max) return;
        try compiler.reason.print("cannot write {s}{s}: for {t}, the kernel and the files of the image have more than {d} MiB together, and the system must fit in memory", .{ image.declaration.name, @TypeOf(image.*).file_extension, architecture, castor.limits.system_bytes_max >> 20 });
        return error.Refused;
    }

    /// Returns the size of the kernel.
    fn compile_kernel(compiler: Compiler, recipe: Recipe) !u64 {
        const cache = compiler.cache;
        const cached_size = cache.find_size(recipe) catch |err| return compiler.refuse(recipe, "{s}", .{words_of(err)});
        if (cached_size) |size| return size;
        const found = kernel_cache.find_program(cache.io, compiler.wanted) catch |err| return compiler.refuse(recipe, "{s}", .{words_of(err)});
        const program = found orelse {
            if (compiler.wanted) |name| return compiler.refuse(recipe, "this computer has no {t}. Install it, or leave out --container-program", .{name});
            return compiler.refuse(recipe, "this needs Docker or Podman, and this computer has neither. Install one, or give the image the path of a finished kernel", .{});
        };
        const version = recipe.kernel.version;
        std.debug.print("castor: compiling Linux {s} for {t} with {t}. The first build can take more than half an hour. The next build uses the same kernel again\n", .{ version, recipe.architecture, program });
        const size = cache.compile(compiler.arena, recipe, program) catch |err| {
            if (err == error.ContainerFailed) return compiler.refuse(recipe, "{t} failed. Look in the standard error for a line with \"castor:\", which says what to change. When there is none, the last error of {t} says why", .{ program, program });
            return compiler.refuse(recipe, "{s}", .{words_of(err)});
        };
        std.debug.print("castor: compiled Linux {s} for {t}\n", .{ version, recipe.architecture });
        return size;
    }

    fn refuse(compiler: Compiler, recipe: Recipe, comptime format: []const u8, arguments: anytype) anyerror {
        try compiler.reason.print("cannot compile Linux {s} for {t}: " ++ format, .{ recipe.kernel.version, recipe.architecture } ++ arguments);
        return error.Refused;
    }
};

fn words_of(err: anyerror) []const u8 {
    return kernel_cache.reason(err) orelse source_files.reason(err);
}
