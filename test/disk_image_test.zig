//! The disk images that a file declares, and the AMIs and instances that use them: the message for each mistake, and what
//! `castor show` prints.
const std = @import("std");
const castor = @import("castor");
const oci = @import("oci");

const expect_failure = @import("image_files.zig").expect_failure;
const Reader = @import("image_files.zig").Reader;
const testing = std.testing;

const image = image_with("web", "{'/bin/web': 'web'}");
const region =
    \\account = aws.account(name = 'a', id = '111122223333')
    \\region = aws.region(account = account, name = 'us-east-1')
    \\other_region = aws.region(account = account, name = 'eu-west-1')
    \\
;
const disk = image ++ region ++ "disk = " ++ call("web", "kernel", "");
const signed_disk = image ++ region ++ "disk = " ++ call("web", "kernel", ", certificate = 'certificate'");
const snapshot = snapshot_of("web", "");
const network =
    \\vpc = aws.vpc(name = 'web', region = region, cidr_block = '10.0.0.0/16')
    \\subnet = aws.subnet(name = 'web', vpc = vpc, cidr_block = '10.0.0.0/24', availability_zone = 'us-east-1a')
    \\group = aws.security_group(name = 'web', vpc = vpc, description = 'Test', ingress = [], egress = [])
    \\
;

inline fn image_with(comptime name: []const u8, comptime files: []const u8) []const u8 {
    return "web = oci_image(name = '" ++ name ++ "', files = " ++ files ++ ", architecture = 'arm64', entrypoint = ['/bin/web'])\n";
}

/// The source of a call of `disk_image`. `more` is the text of other arguments.
inline fn call(comptime name: []const u8, comptime kernel: []const u8, comptime more: []const u8) []const u8 {
    return "disk_image(name = '" ++ name ++ "', image = web, kernel = '" ++ kernel ++ "'" ++ more ++ ")\n";
}

/// The source of a call of `aws.ebs_snapshot` for `disk`.
inline fn snapshot_of(comptime name: []const u8, comptime more: []const u8) []const u8 {
    return "snapshot = aws.ebs_snapshot(name = '" ++ name ++ "', region = region, disk_image = disk" ++ more ++ ")\n";
}

/// The source of a call of `aws.image` for `snapshot`.
inline fn ami(comptime name: []const u8, comptime more: []const u8) []const u8 {
    return "aws.image(name = '" ++ name ++ "', snapshot = snapshot" ++ more ++ ")\n";
}

fn run(configuration: *castor.Configuration, reader: *Reader, source: []const u8) !void {
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    errdefer configuration.deinit(testing.allocator);
    configuration.run("a.star", source) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
}

test "the mistakes in a disk image" {
    var reader: Reader = .{};
    for ([_][2][]const u8{
        .{ image ++ call("Web", "kernel", ""), "disk_image: for parameter name: \"Web\" is not the name of an image, such as web-server: 128 characters at most, lowercase letters and digits, with \".\", \"_\", \"__\" or hyphens between them" },
        .{ image ++ "disk_image(name = 'web', image = OciImage(name = 'other', digest = 'sha256:0'), kernel = 'kernel')", "disk_image: for parameter image: it is not the result of a call of oci_image" },
        .{ image ++ call("web", "", ""), "disk_image: for parameter kernel: the text is empty" },
        .{ image ++ call("web", "none", ""), "disk_image: for parameter kernel: none: there is no such file" },
        .{ image ++ call("web", "text", ""), "disk_image: for parameter kernel: text is not a Linux kernel that UEFI can start. It needs an EFI stub (CONFIG_EFI_STUB)" },
        .{ image ++ call("web", "kernel1", ""), "disk_image: for parameter kernel: kernel1 is not a kernel for arm64, the architecture of the image web" },
        .{ image ++ call("web", "kernel", ", cmdline = 'a\\nb'"), "disk_image: for parameter cmdline: it can have only printable ASCII characters, on one line" },
        .{ image ++ call("web", "kernel", ", certificate = ''"), "disk_image: for parameter certificate: the text is empty" },
        .{ image ++ call("web", "kernel", ", certificate = 'none'"), "disk_image: for parameter certificate: none: there is no such file" },
        .{ image ++ call("web", "kernel", ", certificate = 'text'"), "disk_image: for parameter certificate: text is not a certificate in PEM form" },
        .{ image ++ call("web", "hunter2-----END PRIVATE KEY-----", ""), "disk_image: for parameter kernel: it has the text of a PEM file. Give the path of the file" },
        .{ image ++ call("-----BEGIN PRIVATE KEY-----", "kernel", ""), "disk_image: for parameter name: it has the text of a PEM file. Give a name such as web-server" },
        .{ image ++ call("web", "kernel", ", cmdline = '-----BEGIN PRIVATE KEY-----'"), "disk_image: for parameter cmdline: it has the text of a PEM file" },
        .{ image ++ call("web", "kernel", ", certificate = '-----BEGIN PRIVATE KEY-----'"), "disk_image: for parameter certificate: it has the text of a PEM file. Give the path of the file" },
        .{ image_with("web", "{'/bin/web': 'web', '/init': 'web'}") ++ call("web", "kernel", ""), "disk_image: for parameter image: the OCI image web has the file /init, but castor needs the path /init for the start of the system" },
        .{ image ++ call("web", "kernel", "") ++ call("web", "kernel", ""), "disk_image: a.star:2:11 already declares one with the same name" },
        .{ image ++ call("a", "kernel", ", certificate = 'certificate'") ++ call("b", "kernel", ", certificate = 'other_certificate'"), "disk_image: for parameter certificate: other_certificate and certificate, the certificate of the disk image a, are for different private keys. Use certificates for the same key, or put the images in different files" },
        .{ image ++ "iso_image(name = 'a', images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate')\n" ++ call("b", "kernel", ", certificate = 'other_certificate'"), "disk_image: for parameter certificate: other_certificate and certificate, the certificate of the ISO image a, are for different private keys. Use certificates for the same key, or put the images in different files" },
        .{ image ++ call("b", "kernel", ", certificate = 'other_certificate'") ++ "iso_image(name = 'a', images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate')\n", "iso_image: for parameter certificate: certificate and other_certificate, the certificate of the disk image b, are for different private keys. Use certificates for the same key, or put the images in different files" },
        .{ image_with("web.img", "{'/bin/web': 'web'}") ++ call("web", "kernel", ""), "disk_image: for parameter name: castor build writes web.img for this and for what a.star:1:16 declares. Choose another name" },
        .{ image ++ call("a", "kernel", "") ++ "other_" ++ image_with("a.img", "{'/bin/web': 'web'}"), "oci_image: for parameter name: castor build writes a.img for this and for what a.star:2:11 declares. Choose another name" },
        .{ image ++ "[disk_image(name = 'web' + str(i), image = web, kernel = 'kernel') for i in range(65)]", "disk_image: the files declare more than 64 disk images" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
}

/// The source of a call of `disk_image` whose kernel is the Starlark expression `kernel`.
inline fn compiled(comptime kernel: []const u8) []const u8 {
    return "disk_image(name = 'web', image = web, kernel = " ++ kernel ++ ")\n";
}

test "the mistakes in a disk image with a kernel that castor compiles" {
    var reader: Reader = .{};
    for ([_][2][]const u8{
        .{ image ++ compiled("linux_kernel(version = '7.3.11')"), "linux_kernel: for parameter version: it needs the SHA-256 of its source. Give sha256 too, from https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc" },
        // A file can make the value without a call of linux_kernel.
        .{ image ++ compiled("LinuxKernel(version = '7.3.11 && false', sha256 = '" ++ "ab" ** 32 ++ "')"), "disk_image: for parameter kernel: \"7.3.11 && false\" is not a version of Linux, such as 7.3.11" },
        .{ image ++ compiled("LinuxKernel(version = '-----BEGIN PRIVATE KEY-----', sha256 = 'a')"), "disk_image: for parameter kernel: it has the text of a PEM file. Give a version such as 7.3.11" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
    reader.layer_size = castor.limits.system_bytes_max + 1;
    try expect_failure(image ++ compiled("linux_kernel()"), &reader, "disk_image: for parameter image: the files of web and its kernel have more than 1024 MiB together, and the system must fit in memory");
}

test "castor shows a disk image with a kernel that it compiles" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try run(&configuration, &reader, image ++ compiled("linux_kernel(version = '6.18.71', sha256 = '" ++ "ab" ** 32 ++ "')"));
    defer configuration.deinit(testing.allocator);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expect(std.mem.find(u8, output.written(), "linux_kernel(") != null);
    output.clearRetainingCapacity();
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_all(&configuration);
    try testing.expect(std.mem.find(u8, output.written(), "\"kernel\":{\"version\":\"6.18.71\",\"sha256\":\"" ++ "ab" ** 32 ++ "\"") != null);
}

test "the limits of a disk image" {
    var reader: Reader = .{ .layer_size = castor.limits.system_bytes_max };
    try expect_failure(disk, &reader, "disk_image: for parameter image: the files of web and its kernel have more than 1024 MiB together, and the system must fit in memory");
}

test "the mistakes in an AMI" {
    var reader: Reader = .{};
    for ([_][2][]const u8{
        .{ disk ++ snapshot ++ ami("", ""), "aws.image: for parameter name: the text is empty" },
        .{ disk ++ snapshot ++ ami("a" ** 64, ""), "aws.image: for parameter name: the text has 64 characters, and the limit is 63" },
        .{ signed_disk ++ snapshot ++ ami("web", ""), "aws.image: for parameter snapshot: the disk image web has a certificate, but Secure Boot stays off in an AMI without keys. Give the keys in uefi_data, or give disk_image no certificate" },
        .{ disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi'"), "aws.image: for parameter uefi_data: the disk image web has no signature, so Secure Boot would refuse it. Give disk_image a certificate, or leave out uefi_data" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = ''"), "aws.image: for parameter uefi_data: the text is empty" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'none'"), "aws.image: for parameter uefi_data: none: there is no such file" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = '-----BEGIN PRIVATE KEY-----'"), "aws.image: for parameter uefi_data: it has the text of a PEM file. Give the path of the file" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi_binary'"), "aws.image: for parameter uefi_data: uefi_binary is not a file with UEFI data in base64. Make the file with uefivars -o aws" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi_short'"), "aws.image: for parameter uefi_data: uefi_short is not a file with UEFI data in base64. Make the file with uefivars -o aws" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi_empty'"), "aws.image: for parameter uefi_data: uefi_empty is not a file with UEFI data in base64. Make the file with uefivars -o aws" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi_padding'"), "aws.image: for parameter uefi_data: uefi_padding is not a file with UEFI data in base64. Make the file with uefivars -o aws" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi_middle'"), "aws.image: for parameter uefi_data: uefi_middle is not a file with UEFI data in base64. Make the file with uefivars -o aws" },
        .{ signed_disk ++ snapshot ++ ami("web", ", uefi_data = 'uefi_long'"), "aws.image: for parameter uefi_data: uefi_long has more than 64000 characters" },
        .{ disk ++ snapshot ++ ami("web", "") ++ ami("web", ""), "aws.image: a.star:7:10 already declares one with the same name" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
}

test "the mistakes in a snapshot" {
    var reader: Reader = .{};
    for ([_][2][]const u8{
        .{ disk ++ snapshot_of("", ""), "aws.ebs_snapshot: for parameter name: the text is empty" },
        .{ disk ++ "aws.ebs_snapshot(name = 'web', region = region, disk_image = DiskImage(name = 'other'))", "aws.ebs_snapshot: for parameter disk_image: it is not the result of a call of disk_image" },
        .{ disk ++ snapshot ++ "other_" ++ snapshot, "aws.ebs_snapshot: a.star:6:28 already declares one with the same name" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
    reader = .{ .disk_refusal = .{ .path = "kernel", .reason = "the kernel changed while castor ran" } };
    try expect_failure(disk ++ snapshot, &reader, "aws.ebs_snapshot: for parameter disk_image: kernel: the kernel changed while castor ran");
}

test "an instance and a launch template need exactly one AMI, from their own region" {
    var reader: Reader = .{};
    const other = "other = aws.image(name = 'web', snapshot = aws.ebs_snapshot(name = 'web', region = other_region, disk_image = disk))\n";
    const source = disk ++ network ++ snapshot ++ "image = " ++ ami("web", "") ++ other;
    const instance = "aws.instance(name = 'web', subnet = subnet, instance_type = 'm7g.large', security_groups = [group]";
    const template = "aws.launch_template(name = 'web', region = region, instance_type = 'm7g.large', security_groups = [group]";
    for ([_][2][]const u8{
        .{ source ++ instance ++ ")", "aws.instance: the call needs exactly one of image and image_id" },
        .{ source ++ instance ++ ", image = image, image_id = 'ami-0123456789abcdef0')", "aws.instance: the call needs exactly one of image and image_id" },
        .{ source ++ template ++ ")", "aws.launch_template: the call needs exactly one of image and image_id" },
        .{ source ++ template ++ ", image = image, image_id = 'ami-0123456789abcdef0')", "aws.launch_template: the call needs exactly one of image and image_id" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
    inline for (.{ instance, template }) |start| {
        var configuration: castor.Configuration = undefined;
        try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
        defer configuration.deinit(testing.allocator);
        try testing.expectError(error.Failed, configuration.run("a.star", source ++ start ++ ", image = other)"));
        try testing.expect(std.mem.find(u8, configuration.evaluator.failure.message(), "for parameter image: ") != null);
        configuration.reset();
        try configuration.run("a.star", source ++ start ++ ", image = image)");
    }
}

/// The name at AWS of the resource at `index`.
fn name_at(configuration: *const castor.Configuration, index: usize) castor.AmiName {
    const resources = &configuration.resources;
    return resources.entries.items[index].resource.@"aws.image".computed_text(resources);
}

test "the name of an AMI has the digest of what it holds" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try run(&configuration, &reader, signed_disk ++ snapshot ++ ami("a", ", uefi_data = 'uefi'") ++ ami("b", ", uefi_data = 'uefi_line'") ++ ami("c", ", uefi_data = 'other_uefi'") ++ ami("d", ", uefi_data = 'uefi'") ++ ami("e", ", uefi_data = 'uefi_longest'"));
    defer configuration.deinit(testing.allocator);
    // The snapshot hashed the disk, and each AMI uses that digest.
    try testing.expectEqual(1, reader.disk_hashes);
    const disk_digest = oci.Descriptor.of(oci.test_crypto(), "\x00w").digest;
    var expected: [128]u8 = undefined;
    const both = try std.mem.concat(testing.allocator, u8, &.{ &disk_digest.text(), "QU1aTg==" });
    defer testing.allocator.free(both);
    const digest = oci.Descriptor.of(oci.test_crypto(), both).digest;
    for ([_]u8{ 'a', 'b', 'd' }, [_]usize{ 1, 2, 4 }) |letter, index| {
        try testing.expectEqualStrings(try std.fmt.bufPrint(&expected, "{c}-{s}", .{ letter, digest.hex() }), name_at(&configuration, index).slice());
    }
    try testing.expect(!std.mem.eql(u8, name_at(&configuration, 1).slice()[1..], name_at(&configuration, 3).slice()[1..]));
}

test "castor shows a disk image and its AMI" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try run(&configuration, &reader, disk ++ snapshot ++ ami("web", ", tags = {'team': 'web'}"));
    defer configuration.deinit(testing.allocator);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    const digest = oci.Descriptor.of(oci.test_crypto(), "\x00w").digest;
    var expected: [1024]u8 = undefined;
    try testing.expect(std.mem.find(u8, output.written(),
        \\disk_image "web"  # a.star:5
        \\    image   = oci_image "web"
        \\    kernel  = "kernel"
        \\    cmdline = ""
        \\
    ) != null);
    try testing.expect(std.mem.endsWith(u8, output.written(), try std.fmt.bufPrint(&expected,
        \\aws.ebs_snapshot "web"  # a.star:6
        \\    region      = aws.region "us-east-1" in aws.account "a" (111122223333)
        \\    disk_image  = disk_image "web"
        \\    description = "{s}"
        \\
        \\aws.image "web"  # a.star:7
        \\    snapshot = aws.ebs_snapshot "web"
        \\    tags     = {{"team": "web"}}
        \\    ami_name = "web-{s}"
        \\
        \\2 resources and 2 images
        \\
    , .{ digest.text(), digest.hex() })));
    output.clearRetainingCapacity();
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_all(&configuration);
    try testing.expect(std.mem.find(u8, output.written(),
        \\{"type":"image","function":"disk_image","name":"web","file":"a.star","line":5,"column":18,"arguments":{"image":{"ref":"oci_image","name":"web"},"kernel":"kernel"
    ) != null);
    try testing.expect(std.mem.find(u8, output.written(), try std.fmt.bufPrint(&expected,
        \\"disk_image":{{"ref":"disk_image","name":"web"}}}},"description":"{s}"}}
    , .{digest.text()})) != null);
    try testing.expect(std.mem.find(u8, output.written(), try std.fmt.bufPrint(&expected,
        \\"tags":{{"team":"web"}}}},"ami_name":"web-{s}"}}
    , .{digest.hex()})) != null);
}

test "reset forgets the disk images and what the AMIs hold" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    var names: [2]castor.AmiName = undefined;
    for (&names, 0..) |*name, index| {
        configuration.reset();
        reader.disk_byte = @intCast(index);
        try configuration.run("a.star", disk ++ snapshot ++ ami("web", ""));
        try testing.expectEqual(1, configuration.disks.entries.items.len);
        name.* = name_at(&configuration, 1);
    }
    try testing.expect(!std.mem.eql(u8, names[0].slice(), names[1].slice()));
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
