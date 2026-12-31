//! Writes an initramfs: a cpio archive that Linux unpacks into its first file system. The format is in
//! Documentation/driver-api/early-userspace/buffer-format.rst of Linux.
const std = @import("std");

const Writer = std.Io.Writer;

/// The first program that Linux runs. It is src/io/boot_programs/init.zig.
pub const init_path = "init";
/// The folder with the files for that program.
const own_folder = ".castor";
/// The entrypoint and its arguments, each with a zero byte after it.
pub const entrypoint_path = own_folder ++ "/entrypoint";
/// The folders where that program mounts the file systems of Linux.
const mount_folders = [_][]const u8{ "dev", "proc", "sys" };

const folder_type = 0o040000;
const file_type = 0o100000;
const character_device_type = 0o020000;

/// The name of the last entry. Linux ignores all after it.
const end_name = "TRAILER!!!";

/// The first name of a path in an image, when the initramfs has something of its own there. Null when the image can use the
/// path.
pub fn reserved_name(path: []const u8) ?[]const u8 {
    const name = path[1 .. std.mem.findScalarPos(u8, path, 1, '/') orelse path.len];
    for (mount_folders ++ .{ init_path, own_folder, end_name }) |reserved| {
        if (std.mem.eql(u8, name, reserved)) return reserved;
    }
    return null;
}

pub const Archive = struct {
    out: *Writer,
    /// The number of the last entry. Two entries with one number would be one file.
    entries: u32 = 0,

    /// Writes what each system needs, before the files of an image.
    pub fn start(archive: *Archive, init_program: []const u8, entrypoint: []const []const u8) Writer.Error!void {
        for (mount_folders ++ .{own_folder}) |folder| try archive.write_folder(folder);
        // Linux opens it for the output of the first program. Its number is 5:1.
        try archive.write_header("dev/console", .{ .mode = character_device_type | 0o600, .device = .{ 5, 1 } });
        try archive.write_header(init_path, .{ .mode = file_type | 0o755, .size = @intCast(init_program.len) });
        try archive.out.writeAll(init_program);
        try archive.fill(@intCast(init_program.len));
        var size: u32 = 0;
        for (entrypoint) |argument| size += @intCast(argument.len + 1);
        try archive.write_header(entrypoint_path, .{ .mode = file_type | 0o644, .size = size });
        for (entrypoint) |argument| {
            try archive.out.writeAll(argument);
            try archive.out.writeByte(0);
        }
        try archive.fill(size);
    }

    pub fn write_folder(archive: *Archive, path: []const u8) Writer.Error!void {
        try archive.write_header(path, .{ .mode = folder_type | 0o755 });
    }

    /// Copies a file of `size` bytes from the reader.
    pub fn write_file(archive: *Archive, path: []const u8, mode: u32, size: u64, reader: *std.Io.Reader) std.Io.Reader.StreamError!void {
        // castor checked the size of all files together, so a longer one has changed.
        const length = std.math.cast(u32, size) orelse return error.EndOfStream;
        try archive.write_header(path, .{ .mode = file_type | mode, .size = length });
        try reader.streamExact64(archive.out, length);
        try archive.fill(length);
    }

    /// Fills the space after `size` bytes of data, because each entry starts at a multiple of four.
    fn fill(archive: *Archive, size: u32) Writer.Error!void {
        try archive.out.splatByteAll(0, padding(size));
    }

    /// Writes the last entry.
    pub fn end(archive: *Archive) Writer.Error!void {
        try archive.write_header(end_name, .{ .mode = 0 });
    }

    const Entry = struct { mode: u32, size: u32 = 0, device: [2]u32 = .{ 0, 0 } };

    /// Writes 13 numbers of 8 digits and the path. The owner and the time are zero.
    fn write_header(archive: *Archive, path: []const u8, entry: Entry) Writer.Error!void {
        archive.entries += 1;
        const path_size: u32 = @intCast(path.len + 1);
        const magic = "070701";
        try archive.out.writeAll(magic);
        const numbers = [13]u32{ archive.entries, entry.mode, 0, 0, 1, 0, entry.size, 0, 0, entry.device[0], entry.device[1], path_size, 0 };
        for (numbers) |number| try archive.out.print("{x:0>8}", .{number});
        try archive.out.writeAll(path);
        try archive.out.splatByteAll(0, 1 + padding(@as(u32, magic.len + 8 * numbers.len) + path_size));
    }
};

/// The bytes up to the next multiple of four.
fn padding(size: u32) u32 {
    return std.mem.alignForward(u32, size, 4) - size;
}

test "the paths that an image cannot use" {
    for ([_][]const u8{ "/init", "/init/a", "/dev/null", "/proc", "/sys/a/b", "/TRAILER!!!", "/.castor/entrypoint" }) |path| try std.testing.expect(reserved_name(path) != null);
    for ([_][]const u8{ "/initialize", "/bin/init", "/usr/dev/a", "/etc/passwd" }) |path| try std.testing.expectEqual(null, reserved_name(path));
}

test "an archive" {
    var memory: [2048]u8 = undefined;
    var out: Writer = .fixed(&memory);
    var archive: Archive = .{ .out = &out };
    try archive.start("ELF", &.{ "/bin/a", "b c" });
    const bytes = out.buffered();
    try std.testing.expectEqual(0, bytes.len % 4);
    try std.testing.expectEqualStrings("070701" ++ "00000001" ++ "000041ed" ++ "00000000" ** 2 ++ "00000001" ++ "00000000" ** 6 ++ "00000004" ++ "00000000" ++ "dev\x00\x00\x00", bytes[0..116]);
    try std.testing.expect(std.mem.endsWith(u8, bytes, ".castor/entrypoint\x00\x00\x00\x00" ++ "/bin/a\x00b c\x00\x00"));
}
