//! Disk images from real files.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const disk_file = @import("disk_file.zig");
const DiskBuild = disk_file.DiskBuild;
const Fixture = @import("layer_files_test.zig").Fixture;

const hash_disk = disk_file.hash_disk;
const Signature = @import("system_files.zig").Signature;
const testing = std.testing;

pub const source =
    \\web = oci_image(name = 'web', files = {'/server': 'server', '/text': 'text'}, architecture = 'arm64', entrypoint = ['/server'])
    \\account = aws.account(name = 'a', id = '111122223333')
    \\region = aws.region(account = account, name = 'us-east-1')
    \\plain = disk_image(name = 'plain', image = web, kernel = 'kernel')
    \\signed = disk_image(name = 'signed', image = web, kernel = 'kernel', certificate = 'certificate.pem')
    \\plain_snapshot = aws.ebs_snapshot(name = 'plain', region = region, disk_image = plain)
    \\signed_snapshot = aws.ebs_snapshot(name = 'signed', region = region, disk_image = signed)
    \\aws.image(name = 'plain', snapshot = plain_snapshot)
    \\aws.image(name = 'signed', snapshot = signed_snapshot, uefi_data = 'uefi_data')
    \\aws.image(name = 'other', snapshot = signed_snapshot, uefi_data = 'other_uefi_data')
    \\
;

/// The digest in the name of each AMI.
fn read_digests(files: anytype) ![3][64]u8 {
    return read_digests_of(files, source);
}

fn read_digests_of(files: anytype, text: []const u8) ![3][64]u8 {
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = files.reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", text);
    var digests: [3][64]u8 = undefined;
    // The snapshots come first.
    for (&digests, configuration.resources.entries.items[2..]) |*digest, entry| {
        const name = entry.resource.@"aws.image".computed_text(&configuration.resources);
        digest.* = name.slice()[entry.resource.@"aws.image".name.len + 1 ..][0..64].*;
    }
    return digests;
}

pub fn add_files(fixture: *Fixture) !void {
    try fixture.add("server", &oci.executable.elf_header(.AARCH64), 0o755);
    try fixture.add("text", "one", 0o644);
    try fixture.add("kernel", &boot.pe.test_program(.arm64), 0o644);
    try fixture.add("certificate.pem", boot.Certificate.test_certificate, 0o644);
    try fixture.add("uefi_data", "QU1aTg==\n", 0o644);
    try fixture.add("other_uefi_data", "QU1aTw==", 0o644);
}

test "a build writes a disk, and refuses files that changed after castor read them" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const files = &fixture.files;
    try add_files(&fixture);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = files.reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", source);
    const disks = configuration.disks.entries.items;
    const plain: DiskBuild = .{ .image = &disks[0], .signature = null };
    var key: boot.PrivateKey = undefined;
    const signed: DiskBuild = .{ .image = &disks[1], .signature = try .init(files, "certificate.pem", disks[1].certificate.?.digest, boot.PrivateKey.test_key, &key) };
    const folder = fixture.temporary.dir;
    const io = files.sources.io;
    const digest = try plain.write(testing.allocator, files, folder, "plain.img");
    try testing.expectEqual(digest, try plain.write(testing.allocator, files, folder, "again.img"));
    try testing.expect(!std.meta.eql(digest, try signed.write(testing.allocator, files, folder, "signed.img")));

    const file = try folder.openFile(io, "plain.img", .{});
    defer file.close(io);
    try testing.expectEqual(1 << 30, (try file.stat(io)).size);
    var sha256: std.Io.Writer.Discarding = .init(&.{});
    var blob_buffer: [64 << 10]u8 = undefined;
    var blob: oci.BlobWriter = .init(files.crypto, &sha256.writer, &blob_buffer);
    var file_buffer: [64 << 10]u8 = undefined;
    var reader = file.reader(io, &file_buffer);
    _ = try reader.interface.streamRemaining(&blob.hashed.writer);
    try testing.expectEqual(digest, (try blob.finish()).digest);

    try fixture.add("kernel", &boot.pe.test_program(.amd64), 0o644);
    try testing.expectError(error.KernelChanged, plain.write(testing.allocator, files, folder, "other.img"));
    // Another kernel that castor can start.
    var other_kernel = boot.pe.test_program(.arm64);
    other_kernel[other_kernel.len - 1] = 1;
    try fixture.add("kernel", &other_kernel, 0o644);
    try testing.expectError(error.KernelChanged, plain.write(testing.allocator, files, folder, "other.img"));
    try fixture.add("kernel", &boot.pe.test_program(.arm64), 0o644);
    try fixture.add("text", "two", 0o644);
    try testing.expectError(error.FilesChanged, plain.write(testing.allocator, files, folder, "other.img"));
    try testing.expectError(error.FileNotFound, folder.access(io, "other.img", .{}));
    // The name of the AMI covers the certificate that castor checked.
    try fixture.add("certificate.pem", other_certificate(), 0o644);
    var other_key: boot.PrivateKey = undefined;
    try testing.expectError(error.CertificateChanged, Signature.init(files, "certificate.pem", disks[1].certificate.?.digest, boot.PrivateKey.test_key, &other_key));
}

test "the name of an AMI changes with the disk, the certificate and the keys, and needs no private key" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try add_files(&fixture);
    const before = try read_digests(&fixture.files);
    try testing.expectEqual(before, try read_digests(&fixture.files));
    for (before, 0..) |digest, index| {
        for (before[0..index]) |other| try testing.expect(!std.mem.eql(u8, &digest, &other));
    }
    // A certificate for another key, with the same keys for the firmware.
    try fixture.add("certificate.pem", other_certificate(), 0o644);
    const renewed = try read_digests(&fixture.files);
    try testing.expectEqual(before[0], renewed[0]);
    for (before[1..], renewed[1..]) |old, new| try testing.expect(!std.mem.eql(u8, &old, &new));
    try fixture.add("text", "two", 0o644);
    for (renewed, try read_digests(&fixture.files)) |old, new| try testing.expect(!std.mem.eql(u8, &old, &new));
}

/// `source` with the Starlark expression `kernel` for both disks.
inline fn source_with(comptime kernel: []const u8) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        const old = "kernel = 'kernel'";
        const new = "kernel = " ++ kernel;
        var text: [std.mem.replacementSize(u8, source, old, new)]u8 = undefined;
        std.debug.assert(std.mem.replace(u8, source, old, new, &text) == 2);
        const result = text;
        break :blk &result;
    };
}

test "the name of an AMI has the recipe of a kernel that castor compiles, and needs no compiled kernel" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    try add_files(&fixture);
    const files = &fixture.files;
    const compiled = source_with("linux_kernel()");
    const before = try read_digests_of(files, compiled);
    try testing.expectEqual(before, try read_digests_of(files, compiled));
    // No disk of these has the same name as another.
    var all: [12][64]u8 = undefined;
    all[0..3].* = before;
    all[3..6].* = try read_digests(files);
    all[6..9].* = try read_digests_of(files, source_with("linux_kernel(config = {'CONFIG_WIREGUARD': 'y'})"));
    all[9..12].* = try read_digests_of(files, source_with("linux_kernel(version = '7.3.10', sha256 = '" ++ "ab" ** 32 ++ "')"));
    for (all, 0..) |digest, index| {
        for (all[0..index]) |other| try testing.expect(!std.mem.eql(u8, &digest, &other));
    }
    // The name still covers the files and the certificate.
    try fixture.add("certificate.pem", other_certificate(), 0o644);
    const renewed = try read_digests_of(files, compiled);
    try testing.expectEqual(before[0], renewed[0]);
    for (before[1..], renewed[1..]) |old, new| try testing.expect(!std.mem.eql(u8, &old, &new));
    try fixture.add("text", "two", 0o644);
    for (renewed, try read_digests_of(files, compiled)) |old, new| try testing.expect(!std.mem.eql(u8, &old, &new));
}

fn other_certificate() []const u8 {
    const text = comptime blk: {
        @setEvalBranchQuota(100_000);
        var text = boot.Certificate.test_certificate.*;
        // In the middle of the modulus.
        text[std.mem.find(u8, &text, "BMYsvrdp").?] = 'A';
        break :blk text;
    };
    return &text;
}

fn expect_refused(files: anytype, disk: *const castor.Disk, path: []const u8, reason: []const u8) !void {
    const refusal = hash_disk(files, disk).refused;
    try testing.expectEqualStrings(path, refusal.path);
    try testing.expectEqualStrings(reason, refusal.reason);
}

test "a disk that changes before castor hashes it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const files = &fixture.files;
    try add_files(&fixture);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = files.reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", source);
    const signed = &configuration.disks.entries.items[1];
    try fixture.add("text", "two", 0o644);
    try expect_refused(files, signed, "web", "the files of the image changed while castor ran");
    try fixture.add("text", "one", 0o644);
    // Another kernel that castor can start.
    var other_kernel = boot.pe.test_program(.arm64);
    other_kernel[other_kernel.len - 1] = 1;
    try fixture.add("kernel", &other_kernel, 0o644);
    try expect_refused(files, signed, "kernel", "the kernel changed while castor ran");
    // The kernel changed after castor checked its header and before castor computed its digest.
    const unsuitable = boot.pe.test_program(.amd64);
    try fixture.add("kernel", &unsuitable, 0o644);
    signed.system.kernel_digest = oci.Descriptor.of(files.crypto, &unsuitable).digest;
    try expect_refused(files, signed, "kernel", "the kernel changed while castor ran");
    try fixture.add("certificate.pem", "text", 0o644);
    try expect_refused(files, signed, "certificate.pem", "the certificate changed while castor ran");
}
