//! ISO images from real files.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const Fixture = @import("layer_files_test.zig").Fixture;
const iso_file = @import("iso_file.zig");
const IsoBuild = iso_file.IsoBuild;

const testing = std.testing;

test "a build refuses files that changed after castor read them" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const files = &fixture.files;
    try fixture.add("server", &oci.executable.elf_header(.AARCH64), 0o755);
    try fixture.add("text", "one", 0o644);
    try fixture.add("kernel", &boot.pe.test_program(.arm64), 0o644);
    try fixture.add("certificate.pem", boot.Certificate.test_certificate, 0o644);
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = files.reader() });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star",
        \\web = oci_image(name = 'web', files = {'/server': 'server', '/text': 'text'}, architecture = 'arm64', entrypoint = ['/server'])
        \\iso_image(name = 'web', images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate.pem')
    );
    var key: boot.PrivateKey = undefined;
    const build: IsoBuild = .{ .image = &configuration.isos.entries.items[0], .signature = try .init(files, "certificate.pem", boot.PrivateKey.test_key, &key) };
    const folder = fixture.temporary.dir;
    const digest = try build.write(testing.allocator, files, folder, "web.iso");
    try testing.expectEqual(digest, try build.write(testing.allocator, files, folder, "again.iso"));

    try fixture.add("kernel", &boot.pe.test_program(.amd64), 0o644);
    try testing.expectError(error.KernelChanged, build.write(testing.allocator, files, folder, "other.iso"));
    // Another kernel that castor can start.
    var other_kernel = boot.pe.test_program(.arm64);
    other_kernel[other_kernel.len - 1] = 1;
    try fixture.add("kernel", &other_kernel, 0o644);
    try testing.expectError(error.KernelChanged, build.write(testing.allocator, files, folder, "other.iso"));
    try fixture.add("kernel", &boot.pe.test_program(.arm64), 0o644);
    try fixture.add("text", "two", 0o644);
    try testing.expectError(error.FilesChanged, build.write(testing.allocator, files, folder, "other.iso"));
    try testing.expectError(error.FileNotFound, folder.access(testing.io, "other.iso", .{}));
}

/// Two systems, so that a failure can name the right one.
const source =
    \\arm = oci_image(name = 'arm', files = {'/server': 'server', '/text': 'text'}, architecture = 'arm64', entrypoint = ['/server'])
    \\amd = oci_image(name = 'amd', files = {'/server': 'server_amd64'}, architecture = 'amd64', entrypoint = ['/server'])
    \\iso_image(name = 'web', images = [arm, amd], kernels = {'arm64': ARM_KERNEL, 'amd64': 'kernel_amd64'}, certificate = 'certificate.pem'MORE)
    \\
;

fn add_files(fixture: *Fixture) !void {
    try fixture.add("server", &oci.executable.elf_header(.AARCH64), 0o755);
    try fixture.add("server_amd64", &oci.executable.elf_header(.X86_64), 0o755);
    try fixture.add("text", "one", 0o644);
    try fixture.add("kernel", &boot.pe.test_program(.arm64), 0o644);
    try fixture.add("kernel_amd64", &boot.pe.test_program(.amd64), 0o644);
    try fixture.add("certificate.pem", boot.Certificate.test_certificate, 0o644);
}

/// Runs `source` with this kernel for arm64 and these arguments.
fn run(configuration: *castor.Configuration, files: anytype, kernel: []const u8, more: []const u8) !*const castor.Iso {
    const gpa = testing.allocator;
    try configuration.init(gpa, .{ .file_reader = files.reader() });
    errdefer configuration.deinit(gpa);
    const with_kernel = try std.mem.replaceOwned(u8, gpa, source, "ARM_KERNEL", kernel);
    defer gpa.free(with_kernel);
    const text = try std.mem.replaceOwned(u8, gpa, with_kernel, "MORE", more);
    defer gpa.free(text);
    try configuration.run("a.star", text);
    return &configuration.isos.entries.items[0];
}

fn hash_of(files: anytype, kernel: []const u8, more: []const u8) !oci.Digest {
    var configuration: castor.Configuration = undefined;
    const iso = try run(&configuration, files, kernel, more);
    defer configuration.deinit(testing.allocator);
    return iso_file.hash_iso(files, iso).descriptor.digest;
}

test "the digest of an ISO image before a build changes with each part, and needs no private key and no compiled kernel" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const files = &fixture.files;
    try add_files(&fixture);
    const first = try hash_of(files, "'kernel'", "");
    try testing.expectEqual(first, try hash_of(files, "'kernel'", ""));
    var all: [8]oci.Digest = undefined;
    all[0] = first;
    all[1] = try hash_of(files, "'kernel'", ", cmdline = 'quiet'");
    all[2] = try hash_of(files, "'kernel'", ", install_on = 'smallest_disk'");
    all[3] = try hash_of(files, "linux_kernel()", "");
    all[4] = try hash_of(files, "linux_kernel(config = {'CONFIG_WIREGUARD': 'y'})", "");
    try fixture.add("text", "two", 0o644);
    all[5] = try hash_of(files, "'kernel'", "");
    try fixture.add("text", "one", 0o644);
    var other_kernel = boot.pe.test_program(.arm64);
    other_kernel[other_kernel.len - 1] = 1;
    try fixture.add("kernel", &other_kernel, 0o644);
    all[6] = try hash_of(files, "'kernel'", "");
    try fixture.add("kernel", &boot.pe.test_program(.arm64), 0o644);
    try fixture.add("certificate.pem", @import("disk_file_test.zig").other_certificate(), 0o644);
    all[7] = try hash_of(files, "'kernel'", "");
    for (all, 0..) |digest, index| {
        for (all[0..index]) |other| try testing.expect(!std.meta.eql(digest, other));
    }
}

test "an ISO image that changes before castor hashes it" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    const files = &fixture.files;
    try add_files(&fixture);
    var configuration: castor.Configuration = undefined;
    const iso = try run(&configuration, files, "'kernel'", "");
    defer configuration.deinit(testing.allocator);
    var other_kernel = boot.pe.test_program(.arm64);
    other_kernel[other_kernel.len - 1] = 1;
    for ([_][5][]const u8{
        .{ "text", "two", "one", "arm", "the files of the image changed while castor ran" },
        .{ "kernel", &other_kernel, &boot.pe.test_program(.arm64), "kernel", "the kernel changed while castor ran" },
        .{ "kernel_amd64", &other_kernel, &boot.pe.test_program(.amd64), "kernel_amd64", "the kernel changed while castor ran" },
        .{ "certificate.pem", "text", boot.Certificate.test_certificate, "certificate.pem", "the certificate changed while castor ran" },
    }) |case| {
        const name, const changed, const original, const path, const reason = case;
        try fixture.add(name, changed, 0o644);
        const refusal = iso_file.hash_iso(files, iso).refused;
        try testing.expectEqualStrings(path, refusal.path);
        try testing.expectEqualStrings(reason, refusal.reason);
        try fixture.add(name, original, 0o644);
    }
}
