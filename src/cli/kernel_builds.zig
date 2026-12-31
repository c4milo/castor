//! The part of `castor build` that compiles the kernels of the ISO images, before castor writes the first image.
const std = @import("std");
const castor = @import("castor");
const kernel_cache = @import("io").kernel_cache;
const source_files = @import("io").source_files;
const stdx = @import("stdx");

const KernelCache = kernel_cache.KernelCache;
const Recipe = castor.KernelRecipe;
const Refused = error{Refused};

/// Compiles each kernel that the cache does not have, and returns the cache. Null when no ISO image needs a kernel that castor
/// compiles. Prints what is wrong before it fails. `wanted` is the container program that the person named.
pub fn compile_kernels(io: std.Io, arena: std.mem.Allocator, crypto: stdx.crypto.Context, environment: *const std.process.Environ.Map, isos: []const castor.Iso, wanted: ?kernel_cache.ContainerProgram) Refused!?KernelCache {
    if (!needs_cache(isos)) {
        if (wanted == null) return null;
        std.debug.print("castor: no ISO image of the file has a linux_kernel, so leave out --container-program\n", .{});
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
        while (iterator.next()) |entry| switch (entry.value.kernel) {
            .path => {},
            .linux_kernel => |kernel| {
                const size = try compile_kernel(&cache, arena, .{ .kernel = kernel, .architecture = entry.key }, wanted);
                // The run of the file did not know the size of this kernel.
                if (size + entry.value.image.layer.size > castor.limits.system_bytes_max) return refuse_system(iso, entry.key);
            },
        };
    }
    return cache;
}

fn refuse_system(iso: *const castor.Iso, architecture: @FieldType(Recipe, "architecture")) Refused {
    std.debug.print("castor: cannot write {s}.iso: for {t}, the kernel and the files of the image have more than {d} MiB together, and the system must fit in memory\n", .{ iso.declaration.name, architecture, castor.limits.system_bytes_max >> 20 });
    return error.Refused;
}

fn needs_cache(isos: []const castor.Iso) bool {
    for (isos) |*iso| {
        for (iso.declaration.kernels.entries) |kernel| {
            if (kernel.value == .linux_kernel) return true;
        }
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
        return refuse(recipe, "this needs Docker or Podman, and this computer has neither. Install one, or give iso_image the path of a finished kernel", .{});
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
