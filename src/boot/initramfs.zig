//! Writes an initramfs: a cpio archive that Linux unpacks into its first file system. The format is in
//! Documentation/driver-api/early-userspace/buffer-format.rst of Linux.
const std = @import("std");
const oci = @import("oci");

const Writer = std.Io.Writer;

/// The first program that Linux runs. It is src/io/boot_programs/init.zig.
pub const init_path = "init";
/// The folder with the files for that program.
const own_folder = ".castor";
/// The entrypoint and its arguments, each with a zero byte after it.
pub const entrypoint_path = own_folder ++ "/entrypoint";
/// The folders where that program mounts the file systems of Linux.
pub const mount_folders = [_][]const u8{ "dev", "proc", "sys" };

const folder_type = 0o040000;
const file_type = 0o100000;
const symbolic_link_type = 0o120000;
const character_device_type = 0o020000;

/// The numbers of files with more than one name start after it, so that no other entry has them.
const link_numbers_start = 1 << 30;

/// The name of the last entry. Linux ignores all after it.
const end_name = "TRAILER!!!";

/// The first name of a path in an image, when the initramfs has something of its own there. Null when the image can use the
/// path.
pub fn reserved_name(path: []const u8) ?[]const u8 {
    return reserved_name_of(path[1..]);
}

/// The same for a path without the slash at its start.
pub fn reserved_name_of(path: []const u8) ?[]const u8 {
    const name = path[0 .. std.mem.findScalar(u8, path, '/') orelse path.len];
    for (mount_folders ++ .{ init_path, own_folder, end_name }) |reserved| {
        if (std.mem.eql(u8, name, reserved)) return reserved;
    }
    return null;
}

pub const Archive = struct {
    out: *Writer,
    /// The number of the last entry. Two entries with one number would be one file with two names.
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

    /// Writes an entry of a root file system. A file needs a reader with its bytes. The other names of a hard link have no
    /// bytes, because Linux finds the file by its number.
    pub fn write_entry(archive: *Archive, entry: oci.tar.Entry, bytes: ?*std.Io.Reader) std.Io.Reader.StreamError!void {
        const file_type_bits: u32 = switch (entry.kind) {
            .folder => folder_type,
            .symbolic_link => symbolic_link_type,
            .file, .hard_link, .device => file_type,
        };
        const text = if (entry.kind == .symbolic_link) entry.link else "";
        // castor checked the size of all files together, so a longer one has changed.
        const size = std.math.cast(u32, entry.size + text.len) orelse return error.EndOfStream;
        try archive.write_header(entry.path, .{ .mode = file_type_bits | entry.mode, .size = size, .uid = entry.uid, .gid = entry.gid, .links = entry.links, .link_number = entry.link_number });
        try archive.out.writeAll(text);
        if (bytes) |reader| try reader.streamExact64(archive.out, size);
        try archive.fill(size);
    }

    /// Fills the space after `size` bytes of data, because each entry starts at a multiple of four.
    fn fill(archive: *Archive, size: u32) Writer.Error!void {
        try archive.out.splatByteAll(0, padding(size));
    }

    /// Writes the last entry.
    pub fn end(archive: *Archive) Writer.Error!void {
        try archive.write_header(end_name, .{ .mode = 0 });
    }

    const Entry = struct { mode: u32, size: u32 = 0, device: [2]u32 = .{ 0, 0 }, uid: u32 = 0, gid: u32 = 0, links: u32 = 1, link_number: u32 = 0 };

    /// Writes 13 numbers of 8 digits and the path. The time is zero.
    fn write_header(archive: *Archive, path: []const u8, entry: Entry) Writer.Error!void {
        archive.entries += 1;
        const path_size: u32 = @intCast(path.len + 1);
        const magic = "070701";
        try archive.out.writeAll(magic);
        const own_number = if (entry.link_number > 0) link_numbers_start + entry.link_number else archive.entries;
        const numbers = [13]u32{ own_number, entry.mode, entry.uid, entry.gid, entry.links, 0, entry.size, 0, 0, entry.device[0], entry.device[1], path_size, 0 };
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
