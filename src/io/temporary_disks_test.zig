//! The blocks of a disk image from real files.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const DiskBuild = @import("disk_file.zig").DiskBuild;
const disk_file_test = @import("disk_file_test.zig");
const Fixture = @import("layer_files_test.zig").Fixture;
const TemporaryDisks = @import("temporary_disks.zig").TemporaryDisks;

const block_bytes = castor.disk_block_bytes;
const testing = std.testing;

test "the blocks with data are those of the file of a build, and the others have only zeros" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try disk_file_test.add_files(&fixture);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = fixture.files.reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", disk_file_test.source);
    const io = testing.io;
    const folder = fixture.temporary.dir;
    var environment: std.process.Environ.Map = .init(testing.allocator);
    defer environment.deinit();
    try folder.createDir(io, "temporary", .default_dir);
    const temporary_path = try folder.realPathFileAlloc(io, "temporary", testing.allocator);
    defer testing.allocator.free(temporary_path);
    try environment.put("TMPDIR", temporary_path);

    const disk = &configuration.disks.entries.items[0];
    const builds = [_]DiskBuild{.{ .image = disk, .signature = null }};
    var reason_buffer: [256]u8 = undefined;
    var reason: std.Io.Writer = .fixed(&reason_buffer);
    var disks: TemporaryDisks = try .init(testing.allocator, &fixture.files, &environment, &builds, &reason);
    defer disks.deinit();
    const source = disks.source();
    const shape = source.shape(source.context, disk);
    try testing.expectEqual(1 << 30, shape.size);
    // The file has no name, so a crash leaves nothing.
    var temporary = try folder.openDir(io, "temporary", .{ .iterate = true });
    defer temporary.close(io);
    var iterator = temporary.iterate();
    try testing.expectEqual(null, try iterator.next(io));

    _ = try builds[0].write(testing.allocator, &fixture.files, folder, "plain.img");
    const file = try folder.openFile(io, "plain.img", .{});
    defer file.close(io);
    const expected = try testing.allocator.create([block_bytes]u8);
    defer testing.allocator.destroy(expected);
    var next = try source.next_block(source.context, disk, 0);
    var count: u32 = 0;
    for (0..shape.size / block_bytes) |index| {
        try testing.expectEqual(block_bytes, try file.readPositionalAll(io, expected, index * block_bytes));
        const is_sent = next != null and next.?.index == index;
        try testing.expectEqual(!std.mem.allEqual(u8, expected, 0), is_sent);
        if (!is_sent) continue;
        try testing.expect(std.mem.eql(u8, expected, next.?.bytes));
        count += 1;
        next = try source.next_block(source.context, disk, @intCast(index + 1));
    }
    try testing.expectEqual(null, next);
    try testing.expectEqual(shape.data_blocks, count);
}

test "a disk that castor cannot build has its name and the reason in the message" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try disk_file_test.add_files(&fixture);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = fixture.files.reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", disk_file_test.source);
    var environment: std.process.Environ.Map = .init(testing.allocator);
    defer environment.deinit();
    const disk = &configuration.disks.entries.items[0];
    const builds = [_]DiskBuild{.{ .image = disk, .signature = null }};
    try fixture.add("kernel", &boot.pe.test_program(.amd64), 0o644);
    try expect_refused(&fixture, &environment, &builds, "cannot build the disk image plain: the kernel changed while castor ran");
    try fixture.temporary.dir.deleteFile(testing.io, "kernel");
    try expect_refused(&fixture, &environment, &builds, "cannot build the disk image plain: it cannot read kernel: there is no such file");
    try environment.put("TMPDIR", "/none/castor");
    try expect_refused(&fixture, &environment, &builds, "cannot build the disk image plain: there is no such file (in the temporary folder /none/castor)");
}

fn expect_refused(fixture: *Fixture, environment: *const std.process.Environ.Map, builds: []const DiskBuild, expected: []const u8) !void {
    var buffer: [256]u8 = undefined;
    var reason: std.Io.Writer = .fixed(&buffer);
    try testing.expectError(error.Refused, TemporaryDisks.init(testing.allocator, &fixture.files, environment, builds, &reason));
    try testing.expectEqualStrings(expected, reason.buffered());
}
