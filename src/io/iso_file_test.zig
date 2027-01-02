//! ISO images from real files.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");
const Fixture = @import("layer_files_test.zig").Fixture;
const IsoBuild = @import("iso_file.zig").IsoBuild;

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
    const build: IsoBuild = .{ .image = &configuration.isos.entries.items[0], .signature = try .init(files, "certificate.pem", configuration.isos.entries.items[0].certificate.digest, boot.PrivateKey.test_key, &key) };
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
