//! Reads and writes the entries of a tar file that a root file system needs. `std.tar` has no owners and no hard links. The
//! format is in the POSIX standard of `pax`, and in "Basic Tar Format" of the manual of GNU tar for long names.
const std = @import("std");

const Header = std.tar.Writer.Header;
const block_size = @sizeOf(Header);

/// The longest path, and the longest text of a link.
pub const path_bytes_max = 1024;
/// A tar file can also have `./` at the start, and a zero at the end.
const text_bytes_max = path_bytes_max + 3;
/// The owner in the header has seven octal digits.
pub const owner_max = (1 << 21) - 1;

pub const Entry = struct {
    kind: Kind,
    /// It starts at the root folder, with no slash at the start and none at the end.
    path: []const u8,
    /// The permissions, with the bits of setuid, setgid and sticky.
    mode: u32,
    uid: u32 = 0,
    gid: u32 = 0,
    /// Of a file.
    size: u64 = 0,
    /// Where the bytes of a file start in the tar file that it came from.
    offset: u64 = 0,
    /// The text of a symbolic link, or the path of the first name of a hard link.
    link: []const u8 = "",
    /// How many names the file has. Each one has an entry.
    links: u32 = 1,
    /// The same number for each name of one file. Zero for a file with one name.
    link_number: u32 = 0,

    pub const Kind = enum { folder, file, hard_link, symbolic_link, device };
};

pub const Reader = struct {
    in: *std.Io.Reader,
    /// Where the next byte is in the tar file.
    position: u64 = 0,
    /// The bytes of the last file, up to the next header.
    left: u64 = 0,
    /// The path of the last entry, for a message.
    path: []const u8 = "",
    last_memory: [text_bytes_max]u8 = undefined,
    path_memory: [text_bytes_max]u8 = undefined,
    link_memory: [text_bytes_max]u8 = undefined,
    extended_memory: [16 << 10]u8 = undefined,

    pub const Error = std.Io.Reader.Error || error{ TarIsCompressed, NotTar, TarHeaderTooLong, TarPathTooLong, TarOwnerTooLarge, TarHasCapabilities, TarHasAccessLists, TarHasSparseFile, TarHasUnknownEntry };

    /// What the headers before an entry say about it.
    const Extension = struct {
        path: ?[]const u8 = null,
        link: ?[]const u8 = null,
        size: ?u64 = null,
        uid: ?u64 = null,
        gid: ?u64 = null,
    };

    /// The next entry, or null at the end. Its texts are valid until the next call.
    pub fn next(reader: *Reader) Error!?Entry {
        try reader.skip(reader.left);
        reader.left = 0;
        var extension: Extension = .{};
        while (try reader.next_header()) |block| {
            const size = try number(block[124..136]);
            switch (block[156]) {
                'L' => extension.path = try reader.read_text(size, &reader.path_memory),
                'K' => extension.link = try reader.read_text(size, &reader.link_memory),
                'x' => try reader.read_extension(size, &extension),
                // It has values for all entries, such as the commit of `git archive`.
                'g' => try reader.skip(padded(size)),
                else => return try reader.entry_of(&block, size, extension),
            }
        }
        return null;
    }

    /// Null at the end, which has zeros.
    fn next_header(reader: *Reader) Error!?[block_size]u8 {
        const is_first = reader.position == 0;
        const block = (reader.in.takeArray(block_size) catch |err| {
            if (err != error.EndOfStream or !is_first) return err;
            return if (is_compressed(reader.in.buffered())) error.TarIsCompressed else error.NotTar;
        }).*;
        reader.position += block_size;
        if (std.mem.allEqual(u8, &block, 0)) return null;
        if (has_right_checksum(&block)) return block;
        return if (is_first and is_compressed(&block)) error.TarIsCompressed else error.NotTar;
    }

    fn entry_of(reader: *Reader, block: *const [block_size]u8, header_size: u64, extension: Extension) Error!Entry {
        // Before `path` changes, because the message names the entry before it, as for the same file from `pax`.
        if (block[156] == 'S') return error.TarHasSparseFile;
        const path = extension.path orelse try reader.header_path(block);
        // The headers of the next entry write into `path_memory`.
        reader.path = copy(&reader.last_memory, clean(path));
        const link = extension.link orelse copy(&reader.link_memory, std.mem.sliceTo(block[157..257], 0));
        const kind: Entry.Kind = switch (block[156]) {
            '0', 0, '7' => if (std.mem.endsWith(u8, path, "/")) .folder else .file,
            '1' => .hard_link,
            '2' => .symbolic_link,
            '3', '4', '6' => .device,
            '5' => .folder,
            else => return error.TarHasUnknownEntry,
        };
        const size = if (kind == .file) extension.size orelse header_size else 0;
        reader.left = padded(size);
        return .{
            .kind = kind,
            .path = reader.path,
            .mode = @intCast(try number(block[100..108]) & 0o7777),
            .uid = try owner(extension.uid orelse try number(block[108..116])),
            .gid = try owner(extension.gid orelse try number(block[116..124])),
            .size = size,
            .offset = reader.position,
            .link = if (kind == .hard_link) clean(link) else link,
        };
    }

    fn header_path(reader: *Reader, block: *const [block_size]u8) Error![]const u8 {
        const name = std.mem.sliceTo(block[0..100], 0);
        // The older form of GNU has other data at the place of the prefix.
        const prefix = if (std.mem.eql(u8, block[257..263], "ustar\x00")) std.mem.sliceTo(block[345..500], 0) else "";
        if (prefix.len == 0) return copy(&reader.path_memory, name);
        return std.fmt.bufPrint(&reader.path_memory, "{s}/{s}", .{ prefix, name }) catch error.TarPathTooLong;
    }

    fn read_text(reader: *Reader, size: u64, memory: []u8) Error![]const u8 {
        if (size > memory.len) return error.TarPathTooLong;
        const text = memory[0..@intCast(size)];
        try reader.in.readSliceAll(text);
        reader.position += size;
        try reader.skip(padded(size) - size);
        return std.mem.sliceTo(text, 0);
    }

    /// Reads a list of `<length> <key>=<value>` lines. The length is that of the whole line.
    fn read_extension(reader: *Reader, size: u64, extension: *Extension) Error!void {
        if (size > reader.extended_memory.len) return error.TarHeaderTooLong;
        var rest: []const u8 = reader.extended_memory[0..@intCast(size)];
        try reader.in.readSliceAll(@constCast(rest));
        reader.position += size;
        try reader.skip(padded(size) - size);
        while (rest.len > 0) {
            const space = std.mem.findScalar(u8, rest, ' ') orelse return error.NotTar;
            const length = std.fmt.parseInt(usize, rest[0..space], 10) catch return error.NotTar;
            if (length < space + 2 or length > rest.len or rest[length - 1] != '\n') return error.NotTar;
            const line = rest[space + 1 .. length - 1];
            rest = rest[length..];
            const equals = std.mem.findScalar(u8, line, '=') orelse return error.NotTar;
            try reader.keep_value(line[0..equals], line[equals + 1 ..], extension);
        }
    }

    fn keep_value(reader: *Reader, key: []const u8, value: []const u8, extension: *Extension) Error!void {
        const Key = enum { path, linkpath, size, uid, gid };
        // `SCHILY.xattr.security.capability` of GNU tar and Go, and `LIBARCHIVE.xattr.security.capability` of bsdtar.
        if (std.mem.endsWith(u8, key, ".security.capability")) return error.TarHasCapabilities;
        if (std.mem.find(u8, key, ".posix_acl_") != null or std.mem.startsWith(u8, key, "SCHILY.acl.")) return error.TarHasAccessLists;
        if (std.mem.startsWith(u8, key, "GNU.sparse.")) return error.TarHasSparseFile;
        switch (std.meta.stringToEnum(Key, key) orelse return) {
            .path => extension.path = try keep_text(&reader.path_memory, value),
            .linkpath => extension.link = try keep_text(&reader.link_memory, value),
            .size => extension.size = std.fmt.parseInt(u64, value, 10) catch return error.NotTar,
            .uid => extension.uid = std.fmt.parseInt(u64, value, 10) catch return error.NotTar,
            .gid => extension.gid = std.fmt.parseInt(u64, value, 10) catch return error.NotTar,
        }
    }

    fn skip(reader: *Reader, length: u64) Error!void {
        try reader.in.discardAll64(length);
        reader.position += length;
    }
};

fn keep_text(memory: []u8, text: []const u8) error{TarPathTooLong}![]const u8 {
    return if (text.len <= memory.len) copy(memory, text) else error.TarPathTooLong;
}

fn copy(memory: []u8, text: []const u8) []const u8 {
    @memcpy(memory[0..text.len], text);
    return memory[0..text.len];
}

/// The path without `./` or `/` at the start, and without a slash at the end. It is empty for the root folder.
fn clean(path: []const u8) []const u8 {
    var rest = std.mem.trimEnd(u8, path, "/");
    while (std.mem.cutPrefix(u8, rest, "./") orelse std.mem.cutPrefix(u8, rest, "/")) |shorter| rest = shorter;
    return if (std.mem.eql(u8, rest, ".")) "" else rest;
}

/// The size with the zeros after the data, because each header starts at a multiple of the size of a block.
fn padded(size: u64) u64 {
    return std.mem.alignForward(u64, @min(size, std.math.maxInt(u64) - block_size), block_size);
}

/// An octal number in ASCII. A larger one is binary, and its first bit is 1.
fn number(field: []const u8) error{NotTar}!u64 {
    if (field[0] & 0x80 != 0) {
        const bytes = field[field.len - 8 ..];
        // The binary form of eight bytes has its mark in the first byte of the number.
        const mask: u64 = if (field.len == 8) std.math.maxInt(u63) else std.math.maxInt(u64);
        if (!std.mem.allEqual(u8, field[1 .. field.len - @min(field.len - 1, 8)], 0)) return error.NotTar;
        return std.mem.readInt(u64, bytes[0..8], .big) & mask;
    }
    const digits = std.mem.trim(u8, std.mem.sliceTo(field, 0), " ");
    return if (digits.len == 0) 0 else std.fmt.parseInt(u64, digits, 8) catch error.NotTar;
}

fn owner(id: u64) error{TarOwnerTooLarge}!u32 {
    return if (id <= owner_max) @intCast(id) else error.TarOwnerTooLarge;
}

fn has_right_checksum(block: *const [block_size]u8) bool {
    // The sum takes the field of the checksum as spaces.
    var sum: u64 = 8 * ' ';
    for (block[0..148]) |byte| sum += byte;
    for (block[156..]) |byte| sum += byte;
    return sum == number(block[148..156]) catch return false;
}

/// Whether the file starts as gzip, zstd, xz or bzip2 write it.
fn is_compressed(start: []const u8) bool {
    for ([_][]const u8{ "\x1f\x8b", "\x28\xb5\x2f\xfd", "\xfd7zXZ", "BZh" }) |mark| {
        if (std.mem.startsWith(u8, start, mark)) return true;
    }
    return false;
}

pub const Writer = struct {
    out: *std.Io.Writer,

    pub const Error = std.Io.Writer.Error || error{OctalOverflow};

    /// Writes an entry. A file needs a reader with its bytes.
    pub fn write_entry(writer: *Writer, entry: Entry, bytes: ?*std.Io.Reader) (Error || std.Io.Reader.StreamError)!void {
        try writer.write_header(entry);
        const reader = bytes orelse return;
        try reader.streamExact64(writer.out, entry.size);
        try writer.out.splatByteAll(0, @intCast(padded(entry.size) - entry.size));
    }

    fn write_header(writer: *Writer, entry: Entry) Error!void {
        var header: Header = .init(switch (entry.kind) {
            .folder => .directory,
            .symbolic_link => .symbolic_link,
            .file, .hard_link, .device => .regular,
        });
        header.setPath("", entry.path) catch try writer.write_long(.gnu_long_name, entry.path);
        if (entry.link.len > 0) header.setLinkname(entry.link) catch try writer.write_long(.gnu_long_link, entry.link);
        try header.setSize(entry.size);
        header.mode = octal(entry.mode);
        // Without this, each image would get another digest than from an older castor.
        if (entry.uid != 0) header.uid = octal(entry.uid);
        if (entry.gid != 0) header.gid = octal(entry.gid);
        // `FileType` has no name for it.
        if (entry.kind == .hard_link) std.mem.asBytes(&header)[@offsetOf(Header, "typeflag")] = '1';
        try header.write(writer.out);
    }

    /// Writes a text that is too long for a header, as GNU tar does.
    fn write_long(writer: *Writer, kind: Header.FileType, text: []const u8) Error!void {
        var header: Header = .init(kind);
        try header.setSize(text.len);
        try header.write(writer.out);
        try writer.out.writeAll(text);
        try writer.out.splatByteAll(0, @intCast(padded(text.len) - text.len));
    }

    pub fn finish(writer: *Writer) std.Io.Writer.Error!void {
        try writer.out.splatByteAll(0, 2 * block_size);
    }
};

fn octal(value: u32) [7:0]u8 {
    var field: [7:0]u8 = undefined;
    _ = std.fmt.bufPrint(&field, "{o:0>7}", .{value}) catch unreachable;
    field[7] = 0;
    return field;
}
