//! Compiles kernels in a container, and keeps them in the cache folder of the user. The name of a kernel there is the digest
//! of its recipe, so castor compiles each kernel once on a computer.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Recipe = castor.KernelRecipe;

/// The programs that can run a container, in the order in which castor looks for them.
pub const ContainerProgram = enum { docker, podman };

pub const KernelCache = struct {
    io: Io,
    crypto: stdx.crypto.Context,
    folder: Io.Dir,

    /// Opens the folder, and makes it first when there is none. castor puts what is in it into images, so no other
    /// user can have access.
    pub fn open(io: Io, arena: Allocator, crypto: stdx.crypto.Context, environment: *const std.process.Environ.Map) !KernelCache {
        const path = try find_folder(arena, environment) orelse return error.NoCacheFolder;
        const folder = try Io.Dir.cwd().createDirPathOpen(io, path, .{ .permissions = .fromMode(0o700) });
        errdefer folder.close(io);
        const stat = try folder.stat(io);
        if (stat.permissions.toMode() & 0o077 != 0) return error.SharedCacheFolder;
        return .{ .io = io, .crypto = crypto, .folder = folder };
    }

    pub fn close(cache: *KernelCache) void {
        cache.folder.close(cache.io);
        cache.* = undefined;
    }

    /// The size of the kernel. Null when the cache has none, or one that is not complete, so that castor compiles it again.
    pub fn find_size(cache: *const KernelCache, recipe: Recipe) !?u64 {
        return find_kernel_size(cache.io, cache.folder, &cache.name_of(recipe), recipe) catch |err| if (err == error.FileNotFound) null else err;
    }

    /// Reads a kernel that `compile` made. The caller checks it.
    pub fn read(cache: *const KernelCache, arena: Allocator, recipe: Recipe) ![]u8 {
        return cache.folder.readFileAlloc(cache.io, &cache.name_of(recipe), arena, .limited64(castor.limits.kernel_bytes_max + 1));
    }

    /// Compiles the kernel in a container, and returns its size. The container program writes what it does to the standard error.
    pub fn compile(cache: *const KernelCache, arena: Allocator, recipe: Recipe, program: ContainerProgram) !u64 {
        const io = cache.io;
        // The kernel gets its name in the cache only when it is complete. Two builds at the same time have different folders.
        var random: [8]u8 = undefined;
        try io.randomSecure(&random);
        const work_name = "build-" ++ std.fmt.bytesToHex(random, .lower);
        try cache.folder.createDir(io, work_name, .default_dir);
        defer cache.folder.deleteTree(io, work_name) catch {};
        var work = try cache.folder.openDir(io, work_name, .{});
        defer work.close(io);
        for (Recipe.files) |file| try write_file(io, work, file, recipe);
        try run_container(io, arena, work, recipe, program);
        const size = try find_kernel_size(io, work, kernel_name, recipe) orelse return error.WrongKernel;
        try work.rename(kernel_name, cache.folder, &cache.name_of(recipe), io);
        return size;
    }

    fn name_of(cache: *const KernelCache, recipe: Recipe) [oci.Digest.hex_len]u8 {
        return recipe.digest(cache.crypto).hex();
    }
};

/// The kernel from the container, in the folder of the build.
const kernel_name = "kernel";

/// Reads only the start of the file. Null when it is not a complete kernel.
fn find_kernel_size(io: Io, folder: Io.Dir, name: []const u8, recipe: Recipe) !?u64 {
    const size = (try folder.statFile(io, name, .{})).size;
    if (size > castor.limits.kernel_bytes_max) return error.KernelTooLarge;
    var buffer: [boot.pe.header_bytes_max]u8 = undefined;
    const start = try folder.readFile(io, name, &buffer);
    return if (boot.pe.check_kernel(start, size, recipe.architecture) == null) size else null;
}

fn write_file(io: Io, folder: Io.Dir, recipe_file: Recipe.File, recipe: Recipe) !void {
    const file = try folder.createFile(io, recipe_file.name, .{});
    defer file.close(io);
    var buffer: [4096]u8 = undefined;
    var writer = file.writer(io, &buffer);
    recipe_file.write(recipe, &writer.interface) catch return writer.err.?;
    writer.interface.flush() catch return writer.err.?;
}

/// Returns the program that the person named, or the first one that the computer has. Null when it has none.
pub fn find_program(io: Io, wanted: ?ContainerProgram) !?ContainerProgram {
    if (wanted) |program| return if (try has_program(io, program)) program else null;
    for (std.enums.values(ContainerProgram)) |program| {
        if (try has_program(io, program)) return program;
    }
    return null;
}

fn has_program(io: Io, program: ContainerProgram) !bool {
    var child = std.process.spawn(io, .{ .argv = &.{ @tagName(program), "--version" }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch |err| return if (err == error.FileNotFound) false else err;
    defer child.kill(io);
    _ = try child.wait(io);
    return true;
}

/// Builds an image that has the kernel, and copies the kernel out of it. Podman on macOS cannot copy the result of a build
/// itself, because its containers are in a virtual machine.
fn run_container(io: Io, arena: Allocator, folder: Io.Dir, recipe: Recipe, program: ContainerProgram) !void {
    const name = @tagName(program);
    var arguments: std.ArrayList([]const u8) = .empty;
    try arguments.appendSlice(arena, &.{ name, "build", "--file", "Dockerfile", "--iidfile", "image" });
    for (recipe.build_arguments()) |argument| {
        try arguments.appendSlice(arena, &.{ "--build-arg", try std.fmt.allocPrint(arena, "{s}={s}", .{ argument.name, argument.value }) });
    }
    // Without --load, some builders of Docker keep the image where `docker run` does not find it. Podman has no such builder.
    if (program == .docker) try arguments.append(arena, "--load");
    try arguments.append(arena, ".");
    // Podman writes its progress to the standard output, which is only for the result of castor.
    try run_program(io, folder, arguments.items, .stderr());
    var buffer: [128]u8 = undefined;
    const image = std.mem.trim(u8, try folder.readFile(io, "image", &buffer), "\n");
    const kernel = try folder.createFile(io, kernel_name, .{});
    defer kernel.close(io);
    try run_program(io, folder, &.{ name, "run", "--rm", "--network", "none", image }, kernel);
    // Without this, a computer that loses its power could have an incomplete kernel in the cache.
    try kernel.sync(io);
}

fn run_program(io: Io, folder: Io.Dir, arguments: []const []const u8, output: Io.File) !void {
    var child = try std.process.spawn(io, .{ .argv = arguments, .cwd = .{ .dir = folder }, .stdin = .ignore, .stdout = .{ .file = output } });
    defer child.kill(io);
    const status = try child.wait(io);
    if (status != .exited or status.exited != 0) return error.ContainerFailed;
}

/// The folder castor/kernels in the cache folder of the user, or null when the environment names no folder.
fn find_folder(arena: Allocator, environment: *const std.process.Environ.Map) Allocator.Error!?[]const u8 {
    const own = "castor/kernels";
    // The XDG Base Directory Specification says to ignore a relative path.
    if (absolute_path(environment, "XDG_CACHE_HOME")) |path| return try std.fs.path.join(arena, &.{ path, own });
    const home = absolute_path(environment, "HOME") orelse return null;
    const caches = if (@import("builtin").os.tag == .macos) "Library/Caches" else ".cache";
    return try std.fs.path.join(arena, &.{ home, caches, own });
}

fn absolute_path(environment: *const std.process.Environ.Map, name: []const u8) ?[]const u8 {
    const path = environment.get(name) orelse return null;
    return if (std.fs.path.isAbsolute(path)) path else null;
}

/// What a person can do about a build that failed.
pub fn reason(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.NoCacheFolder => "HOME is not set to an absolute path. Set HOME, or set XDG_CACHE_HOME to an absolute path",
        error.SharedCacheFolder => "other users have access to its folder castor/kernels, and castor puts the kernels in it into your images. Delete the folder, or run chmod 700 on it when you trust its files",
        error.WrongKernel => "the result is not a kernel that UEFI can start. Check the options in config",
        error.KernelTooLarge => std.fmt.comptimePrint("the result has more than {d} MiB. Leave out some options", .{castor.limits.kernel_bytes_max >> 20}),
        else => null,
    };
}
