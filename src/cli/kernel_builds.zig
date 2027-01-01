//! The part of `castor build` that compiles the kernels of the ISO images and the disk images, before castor writes the first
//! image.
const std = @import("std");
const castor = @import("castor");
const kernel_cache = @import("io").kernel_cache;
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const KernelCache = kernel_cache.KernelCache;
const Recipe = castor.KernelRecipe;
const Refused = error{Refused};

/// Compiles each kernel that the cache does not have, and returns the cache. Null when no image needs a kernel that castor
/// compiles. Prints what is wrong before it fails. `wanted` is the container program that the person named.
pub fn compile_kernels(io: std.Io, arena: std.mem.Allocator, crypto: stdx.crypto.Context, environment: *const std.process.Environ.Map, configuration: *const castor.Configuration, wanted: ?kernel_cache.ContainerProgram) Refused!?KernelCache {
    const isos = configuration.isos.entries.items;
    const disks = configuration.disks.entries.items;
    if (!needs_cache(isos, disks)) {
        if (wanted == null) return null;
        std.debug.print("castor: no ISO image and no disk image of the file has a linux_kernel, so leave out --container-program\n", .{});
        return error.Refused;
    }
    var cache = KernelCache.open(io, arena, crypto, environment) catch |err| {
        std.debug.print("castor: cannot open the cache of the kernels: {s}\n", .{reason(err)});
        return error.Refused;
    };
    errdefer cache.close();
    for (isos) |*iso| {
        var systems = iso.systems;
        var iterator = systems.iterator();
        while (iterator.next()) |entry| try compile_system(&cache, arena, iso, entry.value.*, wanted);
    }
    for (disks) |*disk| try compile_system(&cache, arena, disk, disk.system, wanted);
    return cache;
}

/// Compiles the kernel of one system. `image` is the ISO image or the disk image that has the system.
fn compile_system(cache: *const KernelCache, arena: std.mem.Allocator, image: anytype, system: castor.System, wanted: ?kernel_cache.ContainerProgram) Refused!void {
    const kernel = switch (system.kernel) {
        .path => return,
        .linux_kernel => |kernel| kernel,
    };
    const architecture = system.image.declaration.architecture;
    const size = try compile_kernel(cache, arena, .{ .kernel = kernel, .architecture = architecture }, wanted);
    // The run of the file did not know the size of this kernel.
    if (size + system.image.layer.size <= castor.limits.system_bytes_max) return;

    std.debug.print("castor: cannot write {s}{s}: for {t}, the kernel and the files of the image have more than {d} MiB together, and the system must fit in memory\n", .{ image.declaration.name, @TypeOf(image.*).file_extension, architecture, castor.limits.system_bytes_max >> 20 });
    return error.Refused;
}

fn needs_cache(isos: []const castor.Iso, disks: []const castor.Disk) bool {
    for (isos) |*iso| {
        for (iso.declaration.kernels.entries) |kernel| {
            if (kernel.value == .linux_kernel) return true;
        }
    }
    for (disks) |*disk| {
        if (disk.declaration.kernel == .linux_kernel) return true;
    }
    return false;
}

/// Returns the size of the kernel.
fn compile_kernel(cache: *const KernelCache, arena: std.mem.Allocator, recipe: Recipe, wanted: ?kernel_cache.ContainerProgram) Refused!u64 {
    const cached_size = cache.find_size(recipe) catch |err| return refuse(recipe, "{s}", .{reason(err)});
    if (cached_size) |size| return size;
    const found = kernel_cache.find_program(cache.io, wanted) catch |err| return refuse(recipe, "{s}", .{reason(err)});
    const program = found orelse {
        if (wanted) |name| return refuse(recipe, "this computer has no {t}. Install it, or leave out --container-program", .{name});
        return refuse(recipe, "this needs Docker or Podman, and this computer has neither. Install one, or give the image the path of a finished kernel", .{});
    };
    const version = recipe.kernel.version;
    std.debug.print("castor: compiling Linux {s} for {t} with {t}. The first build can take more than half an hour. The next build uses the same kernel again\n", .{ version, recipe.architecture, program });
    const size = cache.compile(arena, recipe, program) catch |err| {
        if (err == error.ContainerFailed) return refuse(recipe, "{t} failed. Look above for a line with \"castor:\", which says what to change. When there is none, the last error of {t} says why", .{ program, program });
        return refuse(recipe, "{s}", .{reason(err)});
    };
    std.debug.print("castor: compiled Linux {s} for {t}\n", .{ version, recipe.architecture });
    return size;
}

fn refuse(recipe: Recipe, comptime format: []const u8, arguments: anytype) Refused {
    std.debug.print("castor: cannot compile Linux {s} for {t}: " ++ format ++ "\n", .{ recipe.kernel.version, recipe.architecture } ++ arguments);
    return error.Refused;
}

fn reason(err: anyerror) []const u8 {
    return kernel_cache.reason(err) orelse source_files.reason(err);
}
