//! Images from real files.
const builtin = @import("builtin");
const std = @import("std");
const castor = @import("castor");
const image_layout = @import("image_layout.zig");
const oci = @import("oci");
const source_files = @import("source_files.zig");
const LayerFiles = @import("layer_files.zig").LayerFiles;

const testing = std.testing;
const io = testing.io;

/// A temporary folder with the program `run`.
pub const Fixture = struct {
    temporary: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    sources: source_files.SourceFiles,
    files: LayerFiles,

    pub fn init(fixture: *Fixture) !void {
        fixture.temporary = testing.tmpDir(.{ .iterate = true });
        fixture.arena = .init(testing.allocator);
        fixture.sources = .{ .io = io, .arena = fixture.arena.allocator(), .folder = fixture.temporary.dir, .folder_path = "." };
        fixture.files = .{ .sources = &fixture.sources, .crypto = oci.test_crypto() };
        try fixture.add("run", "#!/bin/sh\n", 0o755);
    }

    pub fn deinit(fixture: *Fixture) void {
        fixture.arena.deinit();
        fixture.temporary.cleanup();
    }

    pub fn add(fixture: *Fixture, path: []const u8, bytes: []const u8, mode: std.posix.mode_t) !void {
        try fixture.temporary.dir.writeFile(io, .{ .sub_path = path, .data = bytes });
        try fixture.temporary.dir.setFilePermissions(io, path, .fromMode(mode), .{});
    }

    fn hash(fixture: *Fixture, files: []const File) !oci.Descriptor {
        const reader = fixture.files.reader();
        return switch (reader.hash_layer(reader.context, .{ .files = .{ .entries = files } })) {
            .layer => |layer| layer.descriptor,
            .refused => error.TestUnexpectedRefusal,
        };
    }

    fn expect_refusal(fixture: *Fixture, comptime path: []const u8, expected: []const u8) !void {
        const reader = fixture.files.reader();
        const refusals = [_]castor.FileReader.Refusal{
            reader.hash_layer(reader.context, .{ .files = .{ .entries = &.{ program, .{ .key = "/data", .value = path } } } }).refused,
            reader.read_program(reader.context, program_at(path), "/run").refused,
        };
        for (refusals) |refusal| {
            try testing.expectEqualStrings(path, refusal.path);
            try testing.expectEqualStrings(expected, refusal.reason);
        }
    }
};

const File = castor.ImageFiles.Entry;

fn program_at(comptime path: []const u8) castor.ImageContent {
    return .{ .files = .{ .entries = &.{.{ .key = "/run", .value = path }} } };
}

const program: File = .{ .key = "/bin/run", .value = "run" };

test "the digest of a layer depends on paths, bytes and executable files alone" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.add("two", "two", 0o600);
    try fixture.add("one", "one", 0o664);
    const files = [_]File{ .{ .key = "/b", .value = "two" }, program, .{ .key = "/a", .value = "one" } };
    const first = try fixture.hash(&files);
    // A new release of Zig can write other tar files. Then every image gets a new digest, and this one must change too.
    try testing.expectEqualStrings("655961d8d353ff210c051696bd49be0be14a1c1ffb56ed8f83414929e1296382", &first.digest.hex());

    try fixture.add("copy", "two", 0o644);
    try testing.expectEqual(first, try fixture.hash(&.{ files[2], .{ .key = "/b", .value = "copy" }, program }));
    try testing.expect(!std.meta.eql(first, try fixture.hash(&.{ files[0], program, .{ .key = "/c", .value = "one" } })));
    try fixture.add("two", "two", 0o755);
    try testing.expect(!std.meta.eql(first, try fixture.hash(&files)));
    try fixture.add("two", "2wo", 0o644);
    try testing.expect(!std.meta.eql(first, try fixture.hash(&files)));
}

test "a layer has each folder once and before its files, with long paths too" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.add("text", "deep", 0o644);
    const long = "a" ** 200 ++ "/" ++ "b" ** 200;
    var layer: std.Io.Writer.Allocating = .init(testing.allocator);
    defer layer.deinit();
    const files = [_]File{ .{ .key = "/" ++ long, .value = "text" }, .{ .key = "/etc/a/b", .value = "text" }, .{ .key = "/etc/a-b", .value = "text" }, .{ .key = "/etc/a/c", .value = "text" }, .{ .key = "/e", .value = "run" } };
    const descriptor = try fixture.files.write(.{ .files = .{ .entries = &files } }, &layer.writer);
    try testing.expectEqual(oci.Descriptor.of(fixture.files.crypto, layer.written()), descriptor);

    var input: std.Io.Reader = .fixed(layer.written());
    var name: [1024]u8 = undefined;
    var link: [1024]u8 = undefined;
    var entries: std.tar.Iterator = .init(&input, .{ .file_name_buffer = &name, .link_name_buffer = &link });
    for ([_][]const u8{ "a" ** 200, long, "e", "etc", "etc/a-b", "etc/a", "etc/a/b", "etc/a/c" }, [_]u32{ 0o755, 0o644, 0o755, 0o755, 0o644, 0o755, 0o644, 0o644 }) |path, mode| {
        const entry = (try entries.next()).?;
        try testing.expectEqualStrings(path, entry.name);
        try testing.expectEqual(mode, entry.mode);
    }
    try testing.expectEqual(null, try entries.next());
}

/// Writes the initramfs of an image, and returns its bytes without the compression.
pub fn read_initramfs(files: *LayerFiles, image: *const castor.Image) ![]u8 {
    var compressed: std.Io.Writer.Allocating = .init(testing.allocator);
    defer compressed.deinit();
    const descriptor = try files.write_initramfs(image, "first program", &compressed.writer);
    try testing.expectEqual(oci.Descriptor.of(files.crypto, compressed.written()), descriptor);
    var reader: std.Io.Reader = .fixed(compressed.written());
    // The decoder is Zig's and not stdx's, so that no fault of stdx can be in both the encoder and its check.
    var decompressor: std.compress.zstd.Decompress = .init(&reader, &.{}, .{});
    var archive: std.Io.Writer.Allocating = .init(testing.allocator);
    defer archive.deinit();
    _ = try decompressor.reader.streamRemaining(&archive.writer);
    return archive.toOwnedSlice();
}

test "an initramfs has castor's own files first, and then those of the image" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.add("server", &oci.executable.elf_header(.AARCH64), 0o755);
    try fixture.add("text", "deep", 0o600);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = fixture.files.reader() });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", "oci_image(name = 'web', files = {'/etc/a/b': 'text', '/bin/server': 'server'}, architecture = 'arm64', entrypoint = ['/bin/server', '-v'])");
    const image = &configuration.images.entries.items[0];
    const archive = try read_initramfs(&fixture.files, image);
    defer testing.allocator.free(archive);

    var rest: []const u8 = archive;
    for ([_]struct { []const u8, u32, []const u8 }{
        .{ "dev", 0o040755, "" },                                          .{ "proc", 0o040755, "" },
        .{ "sys", 0o040755, "" },                                          .{ ".castor", 0o040755, "" },
        .{ "dev/console", 0o020600, "" },                                  .{ "init", 0o100755, "first program" },
        .{ ".castor/entrypoint", 0o100644, "/bin/server\x00-v\x00" },      .{ "bin", 0o040755, "" },
        .{ "bin/server", 0o100755, &oci.executable.elf_header(.AARCH64) }, .{ "etc", 0o040755, "" },
        .{ "etc/a", 0o040755, "" },                                        .{ "etc/a/b", 0o100644, "deep" },
        .{ "TRAILER!!!", 0, "" },
    }) |entry| {
        const path, const mode, const bytes = entry;
        // A header has 110 bytes: the mode at 14 and the size of the file at 54.
        try testing.expectEqual(mode, try std.fmt.parseInt(u32, rest[14..22], 16));
        try testing.expectEqual(bytes.len, try std.fmt.parseInt(u32, rest[54..62], 16));
        try testing.expectEqualStrings(path, std.mem.sliceTo(rest[110..], 0));
        const start = std.mem.alignForward(usize, 110 + path.len + 1, 4);
        try testing.expectEqualStrings(bytes, rest[start..][0..bytes.len]);
        rest = rest[std.mem.alignForward(usize, start + bytes.len, 4)..];
    }
    try testing.expectEqual(0, rest.len);

    // The features of the processor do not change the compressed bytes.
    var discarding: std.Io.Writer.Discarding = .init(&.{});
    const descriptor = try fixture.files.write_initramfs(image, "first program", &discarding.writer);
    fixture.files.crypto.features = .{};
    try testing.expectEqual(descriptor, try fixture.files.write_initramfs(image, "first program", &discarding.writer));
}

test "castor reads the start of a program that can run" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const reader = fixture.files.reader();
    try testing.expectEqualStrings("#!/bin/sh\n", reader.read_program(reader.context, program_at("run"), "/run").file.header);
    try fixture.add("run", "#!/bin/sh\n", 0o644);
    fixture.sources.folder_path = "app";
    const refusal = reader.read_program(reader.context, program_at("run"), "/run").refused;
    try testing.expectEqualStrings("app/run", refusal.path);
    try testing.expectEqualStrings("it is not executable. Run chmod +x on it", refusal.reason);
}

test "the files that castor refuses" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const dir = fixture.temporary.dir;
    try dir.createDirPath(io, "folder");
    try fixture.expect_refusal("../run", "write a relative path from the folder of the file that you give to castor, with no \".\", no \"..\" and no slash at the end");
    try fixture.expect_refusal("none", "there is no such file");
    try fixture.expect_refusal("folder", "it is a folder");
    const huge = try dir.createFile(io, "huge", .{});
    defer huge.close(io);
    try huge.setLength(io, 8 << 30);
    const reader = fixture.files.reader();
    const refusal = reader.hash_layer(reader.context, .{ .files = .{ .entries = &.{.{ .key = "/huge", .value = "huge" }} } }).refused;
    try testing.expectEqualStrings("a file of an image must be smaller than 8 GiB", refusal.reason);
    try dir.symLink(io, "run", "link", .{});
    try fixture.expect_refusal("link", "a symbolic link is on the path");
}

test "castor does not wait for a pipe" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const linux = std.os.linux;
    try testing.expectEqual(.SUCCESS, linux.errno(linux.mknodat(fixture.temporary.dir.handle, "pipe", linux.S.IFIFO | 0o644, 0)));
    try fixture.expect_refusal("pipe", "it is not a file");
}

test "an image layout names each blob by its digest, and keeps the last image when the files change" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try fixture.add("server", &oci.executable.elf_header(.AARCH64), 0o755);
    const arena = fixture.arena.allocator();
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = fixture.files.reader() });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", "oci_image(name = 'web', files = {'/bin/server': 'server'}, architecture = 'arm64', entrypoint = ['/bin/server'])");
    const image = &configuration.images.entries.items[0];
    var out = try fixture.temporary.dir.createDirPathOpen(io, "out", .{ .open_options = .{ .iterate = true } });
    defer out.close(io);
    try image_layout.write(&fixture.files, image, out);
    try image_layout.write(&fixture.files, image, out);

    try testing.expectEqualStrings(oci.layout_file, try out.readFileAlloc(io, "oci-layout", arena, .limited(1024)));
    const index = try out.readFileAlloc(io, "index.json", arena, .limited(1024));
    try testing.expect(std.mem.find(u8, index, &image.digest.text()) != null);
    var blobs = try out.openDir(io, "blobs/sha256", .{ .iterate = true });
    defer blobs.close(io);
    try expect_blobs(&fixture, blobs, 3);

    // A first build that stopped early leaves no index.
    try out.deleteFile(io, "index.json");
    try image_layout.write(&fixture.files, image, out);

    try fixture.add("server", "another program", 0o755);
    try testing.expectError(error.FilesChanged, image_layout.write(&fixture.files, image, out));
    try expect_blobs(&fixture, blobs, 3);

    var site = try fixture.temporary.dir.createDirPathOpen(io, "site", .{ .open_options = .{ .iterate = true } });
    defer site.close(io);
    try site.writeFile(io, .{ .sub_path = "index.json", .data = "mine" });
    try testing.expectError(error.NotImageLayout, image_layout.write(&fixture.files, image, site));
    // The layout that `docker save` writes has these files too.
    for ([_][]const u8{ "oci-layout", "manifest.json" }) |name| try site.writeFile(io, .{ .sub_path = name, .data = "{}" });
    try testing.expectError(error.NotImageLayout, image_layout.write(&fixture.files, image, site));
    try testing.expectEqualStrings("mine", try site.readFileAlloc(io, "index.json", arena, .limited(1024)));
}

test "castor writes no image through a symbolic link" {
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    try temporary.dir.createDir(io, "elsewhere", .default_dir);
    try temporary.dir.symLink(io, "elsewhere", "web", .{});
    try testing.expectError(error.NotDir, image_layout.open_folder(io, temporary.dir, "web"));
}

/// Checks that the folder has `count` files, and that each one has the bytes that its name says.
fn expect_blobs(fixture: *Fixture, blobs: std.Io.Dir, count: usize) !void {
    var found: usize = 0;
    var iterator = blobs.iterate();
    while (try iterator.next(io)) |entry| : (found += 1) {
        const bytes = try blobs.readFileAlloc(io, entry.name, fixture.arena.allocator(), .limited(1 << 20));
        try testing.expectEqualStrings(entry.name, &oci.Descriptor.of(fixture.files.crypto, bytes).digest.hex());
    }
    try testing.expectEqual(count, found);
}
