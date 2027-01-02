//! How a container compiles a kernel: the files and the build arguments that the container program gets. They are the same for
//! the same kernel, so their digest is the name of the kernel in the cache.
const std = @import("std");
const LinuxKernel = @import("linux_kernel.zig").LinuxKernel;
const oci = @import("oci");
const stdx = @import("stdx");

const Writer = std.Io.Writer;

const Option = std.meta.Elem(@FieldType(@FieldType(LinuxKernel, "config"), "entries"));

const common_options = @embedFile("common.config");
/// The options that protect the system. The build stops when Linux leaves one out and the file does not replace it.
const hardening_options = @embedFile("hardening.config");

/// The options that castor needs to start the system. A file cannot change them.
pub const fixed_options = [_][]const u8{
    "CONFIG_BINFMT_ELF",
    "CONFIG_BLK_DEV_INITRD",
    "CONFIG_DEVTMPFS",
    "CONFIG_EFI_STUB",
    "CONFIG_PROC_FS",
    "CONFIG_RD_ZSTD",
    "CONFIG_SYSFS",
};

pub const Recipe = struct {
    kernel: LinuxKernel,
    architecture: oci.Architecture,

    /// A file for the container program.
    pub const File = struct {
        name: []const u8,
        write: *const fn (recipe: Recipe, out: *Writer) Writer.Error!void,
    };

    pub const BuildArgument = struct {
        name: []const u8,
        value: []const u8,
    };

    pub const files = [_]File{
        .{ .name = "Dockerfile", .write = write_dockerfile },
        .{ .name = "check_options.sh", .write = write_check },
        .{ .name = "kernel.config", .write = write_configuration },
        .{ .name = "required.config", .write = write_required },
    };

    /// The digest of the build arguments and all files.
    pub fn digest(recipe: Recipe, crypto: stdx.crypto.Context) oci.Digest {
        var discarding_buffer: [64]u8 = undefined;
        var discarding: Writer.Discarding = .init(&discarding_buffer);
        var buffer: [1024]u8 = undefined;
        var blob: oci.BlobWriter = .init(crypto, &discarding.writer, &buffer);
        for (recipe.build_arguments()) |argument| blob.hashed.writer.print("{s}={s}\n", .{ argument.name, argument.value }) catch unreachable;
        // The name of the next file ends each text, and no text has a line with only that name.
        inline for (files) |file| {
            blob.hashed.writer.writeAll(file.name ++ "\n") catch unreachable;
            file.write(recipe, &blob.hashed.writer) catch unreachable;
        }
        return (blob.finish() catch unreachable).digest;
    }

    /// The values that the Dockerfile declares with ARG.
    pub fn build_arguments(recipe: Recipe) [4]BuildArgument {
        const architecture: []const u8, const image: []const u8 = switch (recipe.architecture) {
            .amd64 => .{ "x86_64", "arch/x86/boot/bzImage" },
            .arm64 => .{ "arm64", "arch/arm64/boot/Image" },
        };
        return .{
            .{ .name = "LINUX_VERSION", .value = recipe.kernel.version },
            .{ .name = "LINUX_SHA256", .value = recipe.kernel.sha256 },
            .{ .name = "LINUX_ARCHITECTURE", .value = architecture },
            .{ .name = "LINUX_IMAGE", .value = image },
        };
    }

    fn write_dockerfile(_: Recipe, out: *Writer) Writer.Error!void {
        try out.writeAll(@embedFile("Dockerfile"));
    }

    fn write_check(_: Recipe, out: *Writer) Writer.Error!void {
        try out.writeAll(@embedFile("check_options.sh"));
    }

    /// The options of castor that the file does not replace, and then those of the file.
    fn write_configuration(recipe: Recipe, out: *Writer) Writer.Error!void {
        const own = switch (recipe.architecture) {
            inline else => |tag| @embedFile(@tagName(tag) ++ ".config"),
        };
        for ([_][]const u8{ common_options, hardening_options, own }) |options| try recipe.write_other_options(options, out);
        try recipe.write_options(out);
    }

    /// The lines that the configuration must have after Linux completed it.
    fn write_required(recipe: Recipe, out: *Writer) Writer.Error!void {
        for (fixed_options) |name| {
            if (!recipe.has_option(name)) try out.print("{s}=y\n", .{name});
        }
        try recipe.write_other_options(hardening_options, out);
        try recipe.write_options(out);
    }

    /// Writes the lines of `options` that the file does not replace.
    fn write_other_options(recipe: Recipe, options: []const u8, out: *Writer) Writer.Error!void {
        var lines = std.mem.tokenizeScalar(u8, options, '\n');
        while (lines.next()) |line| {
            const name = option_name(line) orelse continue;
            if (!recipe.has_option(name)) try out.print("{s}\n", .{line});
        }
    }

    /// Writes the options in the order of their names, so that their order in the file does not change the digest.
    fn write_options(recipe: Recipe, out: *Writer) Writer.Error!void {
        var name: []const u8 = "";
        while (recipe.option_after(name)) |option| : (name = option.key) {
            if (std.mem.eql(u8, option.value, "n")) try out.print("# {s} is not set\n", .{option.key}) else try out.print("{s}={s}\n", .{ option.key, option.value });
        }
    }

    /// The option with the first name after `name`, or null after the last one.
    fn option_after(recipe: Recipe, name: []const u8) ?Option {
        var first: ?Option = null;
        for (recipe.kernel.config.entries) |option| {
            if (!std.mem.lessThan(u8, name, option.key)) continue;
            if (first == null or std.mem.lessThan(u8, option.key, first.?.key)) first = option;
        }
        return first;
    }

    fn has_option(recipe: Recipe, name: []const u8) bool {
        for (recipe.kernel.config.entries) |option| {
            if (std.mem.eql(u8, option.key, name)) return true;
        }
        return false;
    }
};

/// The option that a line of a configuration sets, or null for a comment.
fn option_name(line: []const u8) ?[]const u8 {
    if (std.mem.cutPrefix(u8, line, "# CONFIG_")) |rest| {
        const end = std.mem.findScalar(u8, rest, ' ') orelse return null;
        return if (std.mem.eql(u8, rest[end..], " is not set")) line["# ".len..][0 .. "CONFIG_".len + end] else null;
    }
    return if (std.mem.startsWith(u8, line, "CONFIG_")) line[0..std.mem.findScalar(u8, line, '=').?] else null;
}

const testing = std.testing;

fn write_text(recipe: Recipe, comptime name: []const u8, buffer: []u8) []const u8 {
    var out: Writer = .fixed(buffer);
    inline for (Recipe.files) |file| {
        if (comptime std.mem.eql(u8, file.name, name)) file.write(recipe, &out) catch unreachable;
    }
    return out.buffered();
}

test "an option of the file takes the place of castor's" {
    const recipe: Recipe = .{ .architecture = .arm64, .kernel = .{ .version = "7.3.11", .sha256 = "0" ** 64, .config = .{ .entries = &.{
        .{ .key = "CONFIG_XFS_FS", .value = "n" },
        .{ .key = "CONFIG_WIREGUARD", .value = "y" },
        .{ .key = "CONFIG_EFI_STUB", .value = "y" },
        .{ .key = "CONFIG_SECURITY_YAMA", .value = "n" },
    } } } };
    var buffer: [16 << 10]u8 = undefined;
    const configuration = write_text(recipe, "kernel.config", &buffer);
    try testing.expect(std.mem.find(u8, configuration, "CONFIG_XFS_FS=y") == null);
    try testing.expect(std.mem.endsWith(u8, configuration, "\nCONFIG_EFI_STUB=y\n# CONFIG_SECURITY_YAMA is not set\nCONFIG_WIREGUARD=y\n# CONFIG_XFS_FS is not set\n"));
    try testing.expect(std.mem.find(u8, configuration, "\n# CONFIG_MODULES is not set\n") != null);
    try testing.expect(std.mem.find(u8, configuration, "CONFIG_SERIAL_AMBA_PL011_CONSOLE=y") != null);
    try testing.expect(std.mem.find(u8, configuration, "CONFIG_KVM_GUEST") == null);
    var lines = std.mem.tokenizeScalar(u8, configuration, '\n');
    // A comment can have the character `=` too.
    while (lines.next()) |line| try testing.expect(std.mem.startsWith(u8, line, "CONFIG_") or std.mem.startsWith(u8, line, "# CONFIG_"));
    const required = write_text(recipe, "required.config", &buffer);
    try testing.expect(std.mem.startsWith(u8, required, "CONFIG_BINFMT_ELF=y\nCONFIG_BLK_DEV_INITRD=y\nCONFIG_DEVTMPFS=y\nCONFIG_PROC_FS=y\nCONFIG_RD_ZSTD=y\nCONFIG_SYSFS=y\n"));
    try testing.expect(std.mem.find(u8, required, "\n# CONFIG_DEVMEM is not set\n") != null);
    try testing.expect(std.mem.find(u8, required, "CONFIG_SECURITY_YAMA=y") == null);
    try testing.expect(std.mem.endsWith(u8, required, "\nCONFIG_EFI_STUB=y\n# CONFIG_SECURITY_YAMA is not set\nCONFIG_WIREGUARD=y\n# CONFIG_XFS_FS is not set\n"));
}

test "each part of a kernel changes the digest of its recipe" {
    const crypto = oci.test_crypto();
    const kernel: LinuxKernel = .{ .version = "7.3.11", .sha256 = "0" ** 64 };
    const digest = (Recipe{ .architecture = .arm64, .kernel = kernel }).digest(crypto);
    try testing.expectEqual(digest, (Recipe{ .architecture = .arm64, .kernel = kernel }).digest(crypto));
    var others = [_]Recipe{.{ .architecture = .arm64, .kernel = kernel }} ** 4;
    others[0].architecture = .amd64;
    others[1].kernel.version = "7.3.10";
    others[2].kernel.sha256 = "1" ** 64;
    others[3].kernel.config = .{ .entries = &.{.{ .key = "CONFIG_WIREGUARD", .value = "y" }} };
    for (others) |other| try testing.expect(!std.meta.eql(digest, other.digest(crypto)));
}

test "the order of the options does not change the digest of a recipe" {
    const crypto = oci.test_crypto();
    var recipe: Recipe = .{ .architecture = .arm64, .kernel = .{ .version = "7.3.11", .sha256 = "0" ** 64, .config = .{ .entries = &.{
        .{ .key = "CONFIG_WIREGUARD", .value = "y" },
        .{ .key = "CONFIG_XFS_FS", .value = "n" },
    } } } };
    const digest = recipe.digest(crypto);
    recipe.kernel.config.entries = &.{
        .{ .key = "CONFIG_XFS_FS", .value = "n" },
        .{ .key = "CONFIG_WIREGUARD", .value = "y" },
    };
    try testing.expectEqual(digest, recipe.digest(crypto));
}

test "the Dockerfile declares each build argument" {
    const recipe: Recipe = .{ .architecture = .amd64, .kernel = .{ .version = "6.18.71", .sha256 = "ab" ** 32 } };
    const arguments = recipe.build_arguments();
    const dockerfile = @embedFile("Dockerfile");
    try testing.expectEqual(arguments.len, std.mem.count(u8, dockerfile, "\nARG "));
    for (arguments) |argument| {
        var buffer: [64]u8 = undefined;
        const line = try std.fmt.bufPrint(&buffer, "\nARG {s}\n", .{argument.name});
        try testing.expect(std.mem.find(u8, dockerfile, line) != null);
    }
}
