//! Images from a tar file with a root file system.
const std = @import("std");
const castor = @import("castor");
const oci = @import("oci");
const Fixture = @import("layer_files_test.zig").Fixture;

const Entry = oci.tar.Entry;
const File = castor.ImageFiles.Entry;
const testing = std.testing;

const elf = oci.executable.elf_header(.AARCH64);

/// A tar file for a test.
const Tar = struct {
    bytes: std.Io.Writer.Allocating,

    fn init() Tar {
        return .{ .bytes = .init(testing.allocator) };
    }

    fn deinit(tar: *Tar) void {
        tar.bytes.deinit();
    }

    fn add(tar: *Tar, entry: Entry, data: []const u8) !void {
        var writer: oci.tar.Writer = .{ .out = &tar.bytes.writer };
        var reader: std.Io.Reader = .fixed(data);
        var sized = entry;
        sized.size = data.len;
        try writer.write_entry(sized, if (entry.kind == .file) &reader else null);
    }

    /// Adds a header of another kind with its data.
    fn add_kind(tar: *Tar, kind: u8, path: []const u8, data: []const u8) !void {
        const start = tar.bytes.written().len;
        try tar.add(.{ .kind = .file, .path = path, .mode = 0o644 }, data);
        const header = tar.bytes.written()[start..][0..512];
        header[156] = kind;
        @memset(header[148..156], ' ');
        var sum: u32 = 0;
        for (header) |byte| sum += byte;
        _ = try std.fmt.bufPrint(header[148..156], "{o:0>6}\x00 ", .{sum});
    }

    /// Adds the attributes of the next entry, as `pax` does.
    fn add_attribute(tar: *Tar, key: []const u8, value: []const u8) !void {
        var memory: [2048]u8 = undefined;
        // The length has four digits here, with zeros at its start.
        const line = try std.fmt.bufPrint(&memory, "{d:0>4} {s}={s}\n", .{ key.len + value.len + 7, key, value });
        try tar.add_kind('x', "attributes", line);
    }

    fn save(tar: *Tar, fixture: *Fixture) !void {
        var writer: oci.tar.Writer = .{ .out = &tar.bytes.writer };
        try writer.finish();
        try fixture.add("root.tar", tar.bytes.written(), 0o644);
    }
};

/// A small root file system, with each kind of entry.
fn add_root(tar: *Tar) !void {
    try tar.add(.{ .kind = .folder, .path = ".", .mode = 0o755 }, "");
    try tar.add(.{ .kind = .symbolic_link, .path = "bin", .mode = 0o777, .link = "usr/bin" }, "");
    try tar.add(.{ .kind = .folder, .path = "./usr/bin", .mode = 0o755 }, "");
    try tar.add(.{ .kind = .file, .path = "./usr/bin/app", .mode = 0o755 }, &elf);
    try tar.add(.{ .kind = .hard_link, .path = "usr/bin/also-app", .mode = 0o755, .link = "./usr/bin/app" }, "");
    try tar.add(.{ .kind = .symbolic_link, .path = "usr/bin/start", .mode = 0o777, .link = "../../bin/app" }, "");
    try tar.add(.{ .kind = .file, .path = "usr/bin/su", .mode = 0o4755 }, "root");
    try tar.add(.{ .kind = .folder, .path = "var/lib/clock", .mode = 0o750, .uid = 101, .gid = 102 }, "");
    try tar.add(.{ .kind = .file, .path = "etc/shadow", .mode = 0o640, .gid = 42 }, "secret");
    // Linux fills this folder.
    try tar.add(.{ .kind = .folder, .path = "dev", .mode = 0o755 }, "");
    try tar.add_kind('3', "dev/null", "");
}

fn content_of(files: []const File) castor.ImageContent {
    return .{ .rootfs = "root.tar", .files = .{ .entries = files } };
}

const Expected = struct { Entry.Kind, []const u8, u32, u32, u32, []const u8 };

fn expect_entries(layer: []const u8, expected: []const Expected) !void {
    var input: std.Io.Reader = .fixed(layer);
    var reader: oci.tar.Reader = .{ .in = &input };
    for (expected) |one| {
        const kind, const path, const mode, const uid, const gid, const text = one;
        const entry = (try reader.next()).?;
        try testing.expectEqualStrings(path, entry.path);
        try testing.expectEqual(kind, entry.kind);
        try testing.expectEqual(mode, entry.mode);
        try testing.expectEqual([2]u32{ uid, gid }, .{ entry.uid, entry.gid });
        try testing.expectEqualStrings(text, if (kind == .file) layer[@intCast(entry.offset)..][0..@intCast(entry.size)] else entry.link);
    }
    try testing.expectEqual(null, try reader.next());
}

test "a layer keeps the entries of a root file system, and files take their place" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tar: Tar = .init();
    defer tar.deinit();
    try add_root(&tar);
    try tar.save(&fixture);
    try fixture.add("text", "new", 0o600);
    var layer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer layer.deinit();
    _ = try fixture.files.write(content_of(&.{ .{ .key = "/etc/shadow", .value = "text" }, .{ .key = "/usr/lib/unit", .value = "text" } }), &layer.writer);
    try expect_entries(layer.written(), &.{
        .{ .symbolic_link, "bin", 0o777, 0, 0, "usr/bin" },
        .{ .folder, "dev", 0o755, 0, 0, "" },
        .{ .folder, "etc", 0o755, 0, 0, "" },
        .{ .file, "etc/shadow", 0o644, 0, 0, "new" },
        .{ .folder, "usr", 0o755, 0, 0, "" },
        .{ .folder, "usr/bin", 0o755, 0, 0, "" },
        .{ .file, "usr/bin/also-app", 0o755, 0, 0, &elf },
        .{ .hard_link, "usr/bin/app", 0o755, 0, 0, "usr/bin/also-app" },
        .{ .symbolic_link, "usr/bin/start", 0o777, 0, 0, "../../bin/app" },
        .{ .file, "usr/bin/su", 0o4755, 0, 0, "root" },
        .{ .folder, "usr/lib", 0o755, 0, 0, "" },
        .{ .file, "usr/lib/unit", 0o644, 0, 0, "new" },
        .{ .folder, "var", 0o755, 0, 0, "" },
        .{ .folder, "var/lib", 0o755, 0, 0, "" },
        .{ .folder, "var/lib/clock", 0o750, 101, 102, "" },
    });

    // The other name keeps the bytes of a file that a file of the list replaces.
    layer.clearRetainingCapacity();
    _ = try fixture.files.write(content_of(&.{.{ .key = "/usr/bin/also-app", .value = "text" }}), &layer.writer);
    var input: std.Io.Reader = .fixed(layer.written());
    var reader: oci.tar.Reader = .{ .in = &input };
    const app = while (try reader.next()) |entry| {
        if (std.mem.eql(u8, entry.path, "usr/bin/app")) break entry;
    } else return error.TestUnexpectedEnd;
    try testing.expectEqual(.file, app.kind);
    try testing.expectEqual(elf.len, app.size);
}

test "the order and the times of a tar file do not change the layer" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var digests: [2]oci.Descriptor = undefined;
    for (&digests, 0..) |*digest, index| {
        var tar: Tar = .init();
        defer tar.deinit();
        if (index == 1) try tar.add_attribute("mtime", "1767225600.5");
        const entries = [_]Entry{ .{ .kind = .file, .path = "a", .mode = 0o644 }, .{ .kind = .file, .path = "b", .mode = 0o600 } };
        try tar.add(entries[index], entries[index].path);
        try tar.add(entries[1 - index], entries[1 - index].path);
        try tar.save(&fixture);
        const reader = fixture.files.reader();
        digest.* = reader.hash_layer(reader.context, content_of(&.{})).layer.descriptor;
    }
    try testing.expectEqual(digests[0], digests[1]);
}

test "castor finds the program of an image through the symbolic links of a root file system" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tar: Tar = .init();
    defer tar.deinit();
    try add_root(&tar);
    try tar.add(.{ .kind = .symbolic_link, .path = "loop", .mode = 0o777, .link = "/loop" }, "");
    try tar.add(.{ .kind = .symbolic_link, .path = "own", .mode = 0o777, .link = "/usr/lib/own" }, "");
    try tar.save(&fixture);
    try fixture.add("own", "own program", 0o755);
    const reader = fixture.files.reader();
    const content = content_of(&.{.{ .key = "/usr/lib/own", .value = "own" }});
    for ([_][]const u8{ "/usr/bin/app", "/usr/bin/also-app", "/bin/app", "/usr/bin/start" }) |path| {
        const program = reader.read_program(reader.context, content, path).file;
        try testing.expectEqualStrings(&elf, program.header);
        try testing.expectEqualStrings(path, program.path);
    }
    try testing.expectEqualStrings("own program", reader.read_program(reader.context, content, "/own").file.header);
    for ([_][]const u8{ "/bin/none", "/loop", "/usr/bin", "/etc/shadow/a" }) |path| try testing.expectEqual(.missing, reader.read_program(reader.context, content, path));
    const refusal = reader.read_program(reader.context, content, "/etc/shadow").refused;
    try testing.expectEqualStrings("etc/shadow is not executable", refusal.reason);
}

test "a system for boot needs some paths of a root file system" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    for ([_]struct { Entry, ?[]const u8 }{
        .{ .{ .kind = .symbolic_link, .path = "init", .mode = 0o777, .link = "sbin/init" }, "init" },
        .{ .{ .kind = .file, .path = ".castor/a", .mode = 0o644 }, ".castor" },
        .{ .{ .kind = .symbolic_link, .path = "dev", .mode = 0o777, .link = "tmp" }, "dev" },
        .{ .{ .kind = .file, .path = "sbin/init", .mode = 0o755 }, null },
    }) |case| {
        const entry, const expected = case;
        var tar: Tar = .init();
        defer tar.deinit();
        try tar.add(.{ .kind = .folder, .path = "proc", .mode = 0o555 }, "");
        try tar.add(entry, "");
        try tar.save(&fixture);
        const reader = fixture.files.reader();
        try testing.expectEqualDeep(expected, reader.hash_layer(reader.context, content_of(&.{})).layer.reserved_name);
    }
}

test "an initramfs keeps owners, symbolic links and hard links" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tar: Tar = .init();
    defer tar.deinit();
    try add_root(&tar);
    try tar.save(&fixture);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = fixture.files.reader() });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", "oci_image(name = 'web', rootfs = 'root.tar', architecture = 'arm64', entrypoint = ['/bin/app'])");
    var archive: std.Io.Writer.Allocating = .init(testing.allocator);
    defer archive.deinit();
    _ = try fixture.files.write_initramfs(&configuration.images.entries.items[0], "first program", &archive.writer);

    var number: ?u32 = null;
    var found: usize = 0;
    var rest: []const u8 = archive.written();
    while (rest.len > 0) {
        // Its number, the mode, the owner, the group, the count of names, and the size at 54.
        var numbers: [5]u32 = undefined;
        for (&numbers, 0..) |*value, index| value.* = try std.fmt.parseInt(u32, rest[6 + 8 * index ..][0..8], 16);
        const size = try std.fmt.parseInt(u32, rest[54..62], 16);
        const path = std.mem.sliceTo(rest[110..], 0);
        const start = std.mem.alignForward(usize, 110 + path.len + 1, 4);
        const bytes = rest[start..][0..size];
        rest = rest[std.mem.alignForward(usize, start + size, 4)..];
        if (std.mem.eql(u8, path, "bin")) {
            found += 1;
            try testing.expectEqual(0o120777, numbers[1]);
            try testing.expectEqualStrings("usr/bin", bytes);
        } else if (std.mem.eql(u8, path, "var/lib/clock")) {
            found += 1;
            try testing.expectEqualSlices(u32, &.{ 0o040750, 101, 102 }, numbers[1..4]);
        } else if (std.mem.eql(u8, path, "usr/bin/also-app")) {
            found += 1;
            number = numbers[0];
            try testing.expectEqual(2, numbers[4]);
            try testing.expectEqualStrings(&elf, bytes);
        } else if (std.mem.eql(u8, path, "usr/bin/app")) {
            found += 1;
            try testing.expectEqual(number, numbers[0]);
            try testing.expectEqual(2, numbers[4]);
            try testing.expectEqual(0, size);
        }
    }
    try testing.expectEqual(4, found);
}

fn expect_refusal(fixture: *Fixture, files: []const File, path: []const u8, reason: []const u8) !void {
    const reader = fixture.files.reader();
    const refusal = reader.hash_layer(reader.context, content_of(files)).refused;
    try testing.expectEqualStrings(path, refusal.path);
    try testing.expectEqualStrings(reason, refusal.reason);
}

test "the root file systems that castor refuses" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try expect_refusal(&fixture, &.{}, "root.tar", "there is no such file");
    for ([_][2][]const u8{
        .{ "\x1f\x8b" ++ "a" ** 600, "it is compressed. Decompress it first" },
        .{ "a" ** 600, "it is not a tar file" },
        .{ "", "it is not a tar file" },
        .{ "\x28\xb5\x2f\xfd", "it is compressed. Decompress it first" },
    }) |case| {
        try fixture.add("root.tar", case[0], 0o644);
        try expect_refusal(&fixture, &.{}, "root.tar", case[1]);
    }
    const file: Entry = .{ .kind = .file, .path = "a", .mode = 0o644 };
    for ([_]struct { []const Entry, []const u8 }{
        .{ &.{ file, .{ .kind = .file, .path = "a/b", .mode = 0o644 } }, "/a is a file, and /a/b needs it as a folder" },
        .{ &.{ .{ .kind = .symbolic_link, .path = "lib", .mode = 0o777, .link = "usr/lib" }, .{ .kind = .file, .path = "lib/b", .mode = 0o644 } }, "/lib/b is below /lib, which rootfs has as a symbolic link to usr/lib. Use the path of the real folder" },
        .{ &.{.{ .kind = .hard_link, .path = "a", .mode = 0o644, .link = "b" }}, "the hard link a leads to a file that is not before it" },
        .{ &.{ .{ .kind = .folder, .path = "a", .mode = 0o755 }, file }, "a is there twice, as a folder and as something else" },
        .{ &.{.{ .kind = .file, .path = "a/../../b", .mode = 0o644 }}, "a/../../b is not a path that castor can use" },
        .{ &.{.{ .kind = .file, .path = "a/.wh.b", .mode = 0o644 }}, "a/.wh.b has a name that removes a file from an image" },
    }) |case| {
        var tar: Tar = .init();
        defer tar.deinit();
        for (case[0]) |entry| try tar.add(entry, "");
        try tar.save(&fixture);
        try expect_refusal(&fixture, &.{}, "root.tar", case[1]);
    }
    for ([_][3][]const u8{
        .{ "SCHILY.xattr.security.capability", "x", "an entry after a has file capabilities, and castor cannot keep them. Remove them with setcap -r" },
        .{ "SCHILY.acl.access", "user::rw-", "an entry after a has an access control list, and castor cannot keep it. Remove it with setfacl -b" },
        .{ "GNU.sparse.major", "1", "the entry after a is a sparse file. Make the tar file without the option --sparse" },
        .{ "uid", "2097152", "the owner of b is larger than 2097151" },
        .{ "path", "b" ** 1100, "a path after a has more than 1024 characters" },
    }) |case| {
        var tar: Tar = .init();
        defer tar.deinit();
        try tar.add(file, "");
        try tar.add_attribute(case[0], case[1]);
        try tar.add(.{ .kind = .file, .path = "b", .mode = 0o644 }, "");
        try tar.save(&fixture);
        try expect_refusal(&fixture, &.{}, "root.tar", case[2]);
    }
    for ([_]struct { u8, []const u8, []const u8 }{
        .{ '6', "", "pipe is a device or a pipe, and an image has none" },
        .{ 'Z', "", "castor does not know the kind of pipe" },
        .{ 'S', "", "the entry after a is a sparse file. Make the tar file without the option --sparse" },
        .{ 'x', "a" ** (17 << 10), "it has an entry with too many attributes" },
    }) |case| {
        var tar: Tar = .init();
        defer tar.deinit();
        try tar.add(file, "");
        try tar.add_kind(case[0], "pipe", case[1]);
        try tar.save(&fixture);
        try expect_refusal(&fixture, &.{}, "root.tar", case[2]);
    }
}

test "a refusal names the entry before a long path" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tar: Tar = .init();
    defer tar.deinit();
    try tar.add(.{ .kind = .file, .path = "first", .mode = 0o644 }, "");
    const end = tar.bytes.written().len;
    try tar.add_attribute("path", "other" ** 30);
    try tar.add_attribute("SCHILY.xattr.security.capability", "x");
    try tar.save(&fixture);
    try expect_refusal(&fixture, &.{}, "root.tar", "an entry after first has file capabilities, and castor cannot keep them. Remove them with setcap -r");
    try fixture.add("root.tar", tar.bytes.written()[0..end], 0o644);
    try expect_refusal(&fixture, &.{}, "root.tar", "its end is missing. Make it again");
}

test "a root file system has a limit for its entries and for its paths" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const link = "a" ** 1000;
    for ([_]struct { usize, []const u8, []const u8 }{
        .{ castor.limits.rootfs_entries_max + 1, "a", "it has more than 100000 entries" },
        .{ castor.limits.rootfs_path_bytes_max / link.len, link, "its paths have more than 16 MiB together" },
    }) |case| {
        var tar: Tar = .init();
        defer tar.deinit();
        var memory: [16]u8 = undefined;
        for (0..case[0]) |index| try tar.add(.{ .kind = .symbolic_link, .path = try std.fmt.bufPrint(&memory, "{d}", .{index}), .mode = 0o777, .link = case[1] }, "");
        try tar.save(&fixture);
        try expect_refusal(&fixture, &.{}, "root.tar", case[2]);
    }
}

test "the files that do not fit into a root file system" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tar: Tar = .init();
    defer tar.deinit();
    try add_root(&tar);
    try tar.save(&fixture);
    try fixture.add("text", "new", 0o644);
    try expect_refusal(&fixture, &.{.{ .key = "/bin/new", .value = "text" }}, "text", "/bin/new is below /bin, which rootfs has as a symbolic link to usr/bin. Use the path of the real folder");
    try expect_refusal(&fixture, &.{.{ .key = "/usr/bin", .value = "text" }}, "text", "/usr/bin is a folder in rootfs");
    try expect_refusal(&fixture, &.{.{ .key = "/var", .value = "text" }}, "text", "/var is a file, and /var/lib/clock needs it as a folder");
}

test "a tar file can have long paths and large numbers" {
    var tar: Tar = .init();
    defer tar.deinit();
    const long = "a" ** 200 ++ "/" ++ "b" ** 200;
    try tar.add(.{ .kind = .symbolic_link, .path = long, .mode = 0o777, .link = long }, "");
    try tar.add_attribute("path", "ä");
    try tar.add(.{ .kind = .file, .path = "other", .mode = 0 }, "data");
    // GNU tar writes a number in binary when it has too many digits.
    const header = tar.bytes.written()[tar.bytes.written().len - 1024 ..][0..512];
    header[108..116].* = "\x80\x00\x00\x00\x00\x00\x03\xe8".*;
    @memset(header[148..156], ' ');
    var sum: u32 = 0;
    for (header) |byte| sum += byte;
    _ = try std.fmt.bufPrint(header[148..156], "{o:0>6}\x00 ", .{sum});
    var writer: oci.tar.Writer = .{ .out = &tar.bytes.writer };
    try writer.finish();
    try expect_entries(tar.bytes.written(), &.{ .{ .symbolic_link, long, 0o777, 0, 0, long }, .{ .file, "ä", 0, 1000, 0, "data" } });
}

test "a layer has each folder before its entries, in any order of the tar file" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var tar: Tar = .init();
    defer tar.deinit();
    const count = 1000;
    var memory: [32]u8 = undefined;
    for (0..count) |index| {
        // 377 and 1000 have no common divisor, so this gives each number once.
        const number = index * 377 % count;
        const folder = number / 10;
        const is_folder = number % 10 == 0;
        const path = if (is_folder) try std.fmt.bufPrint(&memory, "d{d}", .{folder}) else try std.fmt.bufPrint(&memory, "d{d}/f{d}", .{ folder, number });
        try tar.add(.{ .kind = if (is_folder) .folder else .file, .path = path, .mode = 0o700 }, "");
    }
    try tar.save(&fixture);
    var layer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer layer.deinit();
    _ = try fixture.files.write(content_of(&.{}), &layer.writer);

    var input: std.Io.Reader = .fixed(layer.written());
    var reader: oci.tar.Reader = .{ .in = &input };
    var folder_memory: [32]u8 = undefined;
    var folder: []const u8 = "";
    var found: usize = 0;
    while (try reader.next()) |entry| : (found += 1) {
        // A folder that castor adds has another mode.
        try testing.expectEqual(0o700, entry.mode);
        if (entry.kind == .folder) {
            folder = try std.fmt.bufPrint(&folder_memory, "{s}/", .{entry.path});
        } else try testing.expectStringStartsWith(entry.path, folder);
    }
    try testing.expectEqual(count, found);
}
