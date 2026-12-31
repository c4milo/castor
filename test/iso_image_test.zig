//! The ISO images that a file declares: the message for each mistake, and what `castor show` prints.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");

const testing = std.testing;

const files = "{'/bin/web': 'web'}";
const image = image_with(files);
const right = image ++ call("web-installer", "web", "kernel", "", "certificate");

inline fn image_with(comptime image_files: []const u8) []const u8 {
    return image_source("web", image_files);
}

inline fn image_named(comptime name: []const u8) []const u8 {
    return image_source(name, files);
}

inline fn image_source(comptime name: []const u8, comptime image_files: []const u8) []const u8 {
    return "web = oci_image(name = '" ++ name ++ "', files = " ++ image_files ++ ", architecture = 'arm64', entrypoint = ['/bin/web'])\n";
}

/// The source of a call of `iso_image` with a kernel for arm64. `images` is a Starlark expression.
inline fn call(comptime name: []const u8, comptime images: []const u8, comptime kernel: []const u8, comptime cmdline: []const u8, comptime certificate: []const u8) []const u8 {
    return "iso_image(name = '" ++ name ++ "', images = [" ++ images ++ "], kernels = {'arm64': '" ++ kernel ++ "'}, cmdline = '" ++ cmdline ++ "', certificate = '" ++ certificate ++ "')\n";
}

const Reader = struct {
    layer_size: u64 = 1024,
    kernel_size: u64 = 1024,
    memory: [4096]u8 = undefined,

    fn file_reader(reader: *Reader) castor.FileReader {
        return .{ .context = reader, .read_program = read_program, .hash_layer = hash_layer, .read_start = read_start, .crypto = oci.test_crypto() };
    }

    fn read_program(_: ?*anyopaque, path: []const u8) castor.FileReader.Program {
        return .{ .file = .{ .path = path, .header = &program_header } };
    }

    fn hash_layer(context: ?*anyopaque, _: castor.ImageFiles) castor.FileReader.Layer {
        const reader: *const Reader = @ptrCast(@alignCast(context.?));
        return .{ .descriptor = .{ .digest = .{ .bytes = @splat(0) }, .size = reader.layer_size } };
    }

    fn read_start(context: ?*anyopaque, path: []const u8, bytes_max: usize) castor.FileReader.Start {
        const reader: *Reader = @ptrCast(@alignCast(context.?));
        var size: u64 = undefined;
        const source: []const u8 = if (std.mem.startsWith(u8, path, "kernel")) blk: {
            size = reader.kernel_size;
            break :blk switch (path["kernel".len..].len) {
                0 => &test_kernel(.arm64, true),
                1 => &test_kernel(.amd64, true),
                else => &test_kernel(.arm64, false),
            };
        } else if (certificates.get(path)) |text| text else return .{ .refused = .{ .path = path, .reason = "there is no such file" } };
        const length = @min(source.len, bytes_max);
        @memcpy(reader.memory[0..length], source[0..length]);
        if (!std.mem.startsWith(u8, path, "kernel")) size = source.len;
        return .{ .file = .{ .path = path, .bytes = reader.memory[0..length], .size = size } };
    }
};

const certificates: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "certificate", boot.Certificate.test_certificate },
    // In the middle of the modulus.
    .{ "other_certificate", change_certificate("BMYsvrdp", "AMYsvrdp") },
    .{ "small_certificate", small_certificate },
    .{ "uneven_certificate", uneven_certificate },
    // The public exponent is 65539.
    .{ "exponent_certificate", change_certificate("wIDAQABo", "wIDAQADo") },
    // The null after the name of the algorithm is another value.
    .{ "wrong_certificate", change_certificate("w0BAQEFA", "w0BAQEEA") },
    .{ "text", "some text" },
    .{ "gzip", "\x1f\x8b" },
});

/// It has an RSA key of 1024 bits.
const small_certificate =
    \\-----BEGIN CERTIFICATE-----
    \\MIIB6TCCAVKgAwIBAgIUO5bKv5fDClItnI2IJCYZErnzvHYwDQYJKoZIhvcNAQEL
    \\BQAwFjEUMBIGA1UEAwwLY2FzdG9yIHRlc3QwIBcNMjYxMjMxMTUwMzQ4WhgPMjEy
    \\NjEyMDcxNTAzNDhaMBYxFDASBgNVBAMMC2Nhc3RvciB0ZXN0MIGfMA0GCSqGSIb3
    \\DQEBAQUAA4GNADCBiQKBgQDrR0qGeAK9BL6sgpp3SePqALMPP+dI1m4qisKT8IYB
    \\vcRKbY153saiBHIc7Zn+Xt4KS3A0JdKZsyZRt7vDeQvBXH7KdcziKRcmGR1HB65L
    \\gUh9410jIsZf6hAYa9BzO2a9QnshC2WgytMjO3NxXK/8pKJAIrp6M526w2q161yD
    \\1QIDAQABozIwMDAdBgNVHQ4EFgQUYqYMMpMi3kIDvlNO/O9OBuFOLEIwDwYDVR0T
    \\AQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOBgQClL6hdokIQfyan/LHA3eqRA4ce
    \\xc6WZfAI79McGTZThBCZ6XzvcZJr1aU+SUmXi0KURDe0UvxAcNBZCyPUeASDlGVG
    \\eau+eH+os6IjyLbqb4yvJz8KPILz6SH/DpQpDQoJMaz1cehdjNt2yqrZ458drGgx
    \\tl/z8HbjF/a/uvW6zw==
    \\-----END CERTIFICATE-----
;

/// It has an RSA key of 3000 bits.
const uneven_certificate =
    \\-----BEGIN CERTIFICATE-----
    \\MIID3DCCAk2gAwIBAgIUOE1W0CCkPOTgwTNzHt745MT7MHwwDQYJKoZIhvcNAQEL
    \\BQAwFjEUMBIGA1UEAwwLY2FzdG9yIHRlc3QwIBcNMjYxMjMxMTYwMzU0WhgPMjEy
    \\NjEyMDcxNjAzNTRaMBYxFDASBgNVBAMMC2Nhc3RvciB0ZXN0MIIBmTANBgkqhkiG
    \\9w0BAQEFAAOCAYYAMIIBgQKCAXgAy4VcRX/K81+b6gHGfWwGiBw24pD6pNc1Iza5
    \\yDcCkDTeqDw5yH8N/fLNKwx3g5ACYY6RkaUYU+i6zWv4FyXwP71/7/VB+ZXiQ3l9
    \\2SYih3Eb4r7EiTePv8obb3K7eVIXt0YUMLg2XumF+iiRqGdWqbMj5od9fSM4skMJ
    \\FKFhZvw/WW5J0OhRHV75saut+UKQrzu5ypONwxB2G3FnRf4d8iRnnfCQlj4ErJem
    \\LRIfBc1+ViUocRUiW2sCpRTQ25SOFP8Tfavo9DpXzezs++LEBdEhLyQ7oaZ4ueCa
    \\8JDRs3ZGgM4DGvDdAoOKdlYfpEQ7i9VlXTBeDtU3PH9dT0GG7mpHJeXsHT5++tXZ
    \\tZA1wi1FQtGRvxe3qVTjuoHoWlec2bsFa9vtV7IsoFyuBzKx7mNv9vhtUSnUSjMP
    \\KW4iqjUV7gUwzB9pMEBLO5p7qfD7CnxUkHoOw9NQsrEMKdaFfgpoe27m8df/H6dU
    \\nOOcHT403sNzTw3JAgMBAAGjMjAwMB0GA1UdDgQWBBTT2Sg52Bg78wG34oCujYV4
    \\SCvsvzAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBeAB/n5OWLFHu
    \\78Kgq0ckYW2llrsGNsZObc7Xn8qcftO6GdxaoeUR0c4q6r/S7SPjhv/MGiYoGqFm
    \\3gR71st2s8qSip8PjObrRJhWerj5dBkH60WPUT60M0etFzcZ6kX/vWJE4cAAvnhz
    \\QxILCY/cevyLTsOtMQ51GgA2cJtEBZEC2frVnco/TUDyWGqD3BimfKLZp/uVHWfB
    \\j8DETlASIA6E2OKo+54zMJ/2/8jZOKmSMzxM4E5DToKqHsuIIkZtklbVyonrJbAG
    \\sfJaFSyK+8JKRACHDsYcqwb54XBVE/mCZdUxMUwZ+cPtIEZLDY8rZcRqUF8BO28o
    \\6eN3lD+mEuq00Zj7PfjJ/Y87fx1J2Jb5a+KhhuxLPLnUG1BF1LgRBOvqagudt25G
    \\qbPYoEWFxXI9HvGImsdYgj+U2sdfKJ344ZR9doSE8XTfHyok0xHBObNw8yZUqrhB
    \\hhImvMhmeQQiaIoj24nt9n9+PfIlM/bwKcjhog8UNRE=
    \\-----END CERTIFICATE-----
;

/// The certificate of the tests with `new` in place of `old`, which has the same length.
fn change_certificate(comptime old: []const u8, comptime new: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var text = boot.Certificate.test_certificate.*;
        text[std.mem.find(u8, &text, old).?..][0..old.len].* = new[0..old.len].*;
        const result = text;
        return &result;
    }
}

/// `is_new` is false for a kernel that cannot get an initramfs from castor.
fn test_kernel(architecture: oci.Architecture, is_new: bool) [1024]u8 {
    var kernel = boot.pe.test_program(architecture);
    // The major image version of the optional header.
    if (!is_new) kernel[0x58 + 44] = 0;
    return kernel;
}

const program_header = oci.executable.elf_header(.AARCH64);

fn expect_failure(source: []const u8, reader: *Reader, expected: []const u8) !void {
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    if (configuration.run("a.star", source)) |_| {
        std.debug.print("no failure for: {s}\n", .{source});
        return error.TestExpectedFailure;
    } else |_| {}
    try testing.expectEqualStrings(expected, configuration.evaluator.failure.message());
}

test "the mistakes in an ISO image" {
    var reader: Reader = .{};
    for ([_][2][]const u8{
        .{ image ++ call("Web", "web", "kernel", "", "certificate"), "iso_image: for parameter name: \"Web\" is not the name of an image, such as web-server: 128 characters at most, lowercase letters and digits, with \".\", \"_\", \"__\" or hyphens between them" },
        .{ image ++ call("web", "OciImage(name = \"web\", digest = \"sha256:0\")", "kernel", "", "certificate"), "iso_image: for parameter images: an item is not the result of a call of oci_image" },
        .{ image ++ call("web", "", "kernel", "", "certificate"), "iso_image: for parameter images: the list is empty" },
        .{ image ++ call("web", "web, web", "kernel", "", "certificate"), "iso_image: for parameter images: web and web are both for arm64. Give one image for each architecture" },
        .{ image ++ "iso_image(name = 'web', images = [web], kernels = {'aarch64': 'kernel'}, certificate = 'certificate')", "iso_image: for parameter kernels: \"aarch64\" is not an architecture. Use \"amd64\" or \"arm64\"" },
        .{ image ++ "iso_image(name = 'web', images = [web], kernels = {'amd64': 'kernel1'}, certificate = 'certificate')", "iso_image: for parameter kernels: there is no kernel for arm64, the architecture of the image web" },
        .{ image ++ "iso_image(name = 'web', images = [web], kernels = {'arm64': 'kernel', 'amd64': 'kernel1'}, certificate = 'certificate')", "iso_image: for parameter kernels: the kernel kernel1 is for amd64, but no image has that architecture" },
        .{ image ++ call("web", "web", "", "", "certificate"), "iso_image: for parameter kernels: the text is empty" },
        .{ image ++ call("web", "web", "none", "", "certificate"), "iso_image: for parameter kernels: none: there is no such file" },
        .{ image ++ call("web", "web", "text", "", "certificate"), "iso_image: for parameter kernels: text is not a Linux kernel that UEFI can start. It needs an EFI stub (CONFIG_EFI_STUB)" },
        .{ image ++ call("web", "web", "gzip", "", "certificate"), "iso_image: for parameter kernels: gzip is compressed with gzip, and UEFI cannot start it. Decompress it first" },
        .{ image ++ call("web", "web", "kernel1", "", "certificate"), "iso_image: for parameter kernels: kernel1 is not a kernel for arm64, the architecture of the image web" },
        .{ image ++ call("web", "web", "kernel22", "", "certificate"), "iso_image: for parameter kernels: kernel22 cannot take an initramfs from castor. If it is older than Linux 5.8, use a newer one. If it is an EFI program with the kernel inside, copy its section .linux with objcopy" },
        .{ image ++ call("web", "web", "kernel", "a\\nb", "certificate"), "iso_image: for parameter cmdline: it can have only printable ASCII characters, on one line" },
        .{ image ++ call("web", "web", "kernel", "a" ** 2048, "certificate"), "iso_image: for parameter cmdline: 2048 characters are more than 2047" },
        .{ image ++ call("web", "web", "kernel", "", "none"), "iso_image: for parameter certificate: none: there is no such file" },
        .{ image ++ call("web", "web", "kernel", "", "text"), "iso_image: for parameter certificate: text is not a certificate in PEM form" },
        .{ image ++ call("web", "web", "hunter2-----END PRIVATE KEY-----", "", "certificate"), "iso_image: for parameter kernels: it has the text of a PEM file. Give the path of the file" },
        .{ image ++ call("-----BEGIN PRIVATE KEY-----", "web", "kernel", "", "certificate"), "iso_image: for parameter name: it has the text of a PEM file. Give a name such as web-server" },
        .{ image ++ call("web", "web", "kernel", "", "-----BEGIN PRIVATE KEY-----"), "iso_image: for parameter certificate: it has the text of a PEM file. Give the path of the file" },
        .{ image ++ call("web", "web", "kernel", "", "small_certificate"), "iso_image: for parameter certificate: small_certificate needs an RSA key of 2048, 3072 or 4096 bits with the public exponent 65537" },
        .{ image ++ call("web", "web", "kernel", "", "uneven_certificate"), "iso_image: for parameter certificate: uneven_certificate needs an RSA key of 2048, 3072 or 4096 bits with the public exponent 65537" },
        .{ image ++ call("web", "web", "kernel", "", "exponent_certificate"), "iso_image: for parameter certificate: exponent_certificate needs an RSA key of 2048, 3072 or 4096 bits with the public exponent 65537" },
        .{ image ++ call("web", "web", "kernel", "", "wrong_certificate"), "iso_image: for parameter certificate: wrong_certificate is not a certificate in PEM form" },
        .{ image_with("{'/bin/web': 'web', '/init': 'web'}") ++ call("web", "web", "kernel", "", "certificate"), "iso_image: for parameter images: web has the file /init, but castor needs the path /init for the start of the system" },
        .{ image_with("{'/bin/web': 'web', '/dev/a': 'web'}") ++ call("web", "web", "kernel", "", "certificate"), "iso_image: for parameter images: web has the file /dev/a, but castor needs the path /dev for the start of the system" },
        .{ right ++ call("web-installer", "web", "kernel", "", "certificate"), "iso_image: a.star:2:10 already declares one with the same name" },
        .{ right ++ call("web", "web", "kernel", "", "other_certificate"), "iso_image: for parameter certificate: other_certificate and certificate, the certificate of the ISO image web-installer, are for different private keys. Use certificates for the same key, or put the ISO images in different files" },
        .{ image_named("web.iso") ++ call("web", "web", "kernel", "", "certificate"), "iso_image: for parameter name: castor build writes web.iso for this and for what a.star:1:16 declares. Choose another name" },
        .{ image ++ call("a", "web", "kernel", "", "certificate") ++ "other_" ++ image_named("a.iso"), "oci_image: for parameter name: castor build writes a.iso for this and for what a.star:2:10 declares. Choose another name" },
        .{ image ++ "[iso_image(name = 'web' + str(i), images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate') for i in range(65)]", "iso_image: the files declare more than 64 ISO images" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
}

test "the limits of an ISO image" {
    // The headers of the kernel say that it has 512 bytes, and one kernel has only a part of them.
    var reader: Reader = .{ .kernel_size = 511 };
    try expect_failure(right, &reader, "iso_image: for parameter kernels: kernel is not complete: its end is missing. Copy it again");
    reader = .{ .kernel_size = castor.limits.kernel_bytes_max + 1 };
    try expect_failure(right, &reader, "iso_image: for parameter kernels: kernel has more than 128 MiB");
    reader = .{ .layer_size = castor.limits.system_bytes_max };
    try expect_failure(right, &reader, "iso_image: for parameter images: the files of web and its kernel have more than 1024 MiB together, and the system must fit in memory");
}

/// What castor shows of a mistake. `marked` is the part of the file.
const Shown = struct { headline: []const u8, parameter: ?[]const u8 = null, help: ?[]const u8 = null, marked: []const u8 };

fn expect_shown(source: []const u8, expected: Shown) !void {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    try testing.expectError(error.Failed, configuration.run("a.star", source));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source}, .mistake = configuration.mistake() };
    const found = (try report.find_mistakes(arena.allocator()))[0];
    const excerpt = found.shown.excerpt.?;
    const line = excerpt.lines[excerpt.lines.len - 1];
    try testing.expectEqualStrings(expected.headline, found.parts.headline);
    try testing.expectEqualStrings("iso_image", found.parts.function.?);
    try testing.expectEqualStrings(expected.marked, line[excerpt.marked_start..][0..excerpt.marked_length]);
    try testing.expectEqualDeep(expected, Shown{ .headline = found.parts.headline, .parameter = found.parts.parameter, .help = found.parts.help, .marked = expected.marked });
}

test "the headline, the place and the help of a mistake" {
    const two_kernels = "iso_image(name = 'web', images = [web], kernels = {'arm64': 'kernel', 'amd64': 'kernel1'}, certificate = 'certificate')";
    try expect_shown(image ++ call("web", "web", "none", "", "certificate"), .{ .headline = "none: there is no such file", .parameter = "kernels", .marked = "'none'" });
    try expect_shown(image ++ call("web", "web", "gzip", "", "certificate"), .{ .headline = "gzip is compressed with gzip, and UEFI cannot start it", .parameter = "kernels", .help = "Decompress it first", .marked = "'gzip'" });
    try expect_shown(image ++ two_kernels, .{ .headline = "The kernel kernel1 is for amd64, but no image has that architecture", .parameter = "kernels", .marked = "'kernel1'" });
    try expect_shown(image ++ call("web", "", "kernel", "", "certificate"), .{ .headline = "The list is empty", .parameter = "images", .marked = "[]" });
    try expect_shown(image ++ "iso_image(name = 'web', images = [web], kernels = {'amd64': 'kernel1'}, certificate = 'certificate')", .{ .headline = "There is no kernel for arm64, the architecture of the image web", .parameter = "kernels", .marked = "{'amd64': 'kernel1'}" });
    try expect_shown(image ++ call("web", "web", "kernel", "a\\nb", "certificate"), .{ .headline = "cmdline can have only printable ASCII characters, on one line", .parameter = "cmdline", .marked = "'a\\nb'" });
    try expect_shown(image ++ call("web", "web", "kernel", "", "none"), .{ .headline = "none: there is no such file", .parameter = "certificate", .marked = "'none'" });
    try expect_shown(right ++ call("web-installer", "web", "kernel", "", "certificate"), .{ .headline = "The iso_image at a.star:2:10 has the same name", .marked = "iso_image" });
    // The kernel of the first ISO image is no part of the mistake in the second one.
    try expect_shown(right ++ call("web", "web", "kernel", "", "other_certificate"), .{ .headline = "other_certificate and certificate, the certificate of the ISO image web-installer, are for different private keys", .parameter = "certificate", .help = "Use certificates for the same key, or put the ISO images in different files", .marked = "'other_certificate'" });
}

test "castor shows an ISO image, and says which image it has" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", image ++ "iso: IsoImage = " ++ call("web-installer", "web", "kernel", "console=ttyS0", "certificate"));
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expect(std.mem.endsWith(u8, output.written(),
        \\iso_image "web-installer"  # a.star:2
        \\    images      = [oci_image "web"]
        \\    kernels     = {"arm64": "kernel"}
        \\    cmdline     = "console=ttyS0"
        \\    certificate = "certificate"
        \\
        \\2 images
        \\
    ));
    output.clearRetainingCapacity();
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_all(&configuration);
    try testing.expect(std.mem.endsWith(u8, output.written(),
        \\{"type":"image","function":"iso_image","name":"web-installer","file":"a.star","line":2,"column":26,"arguments":{"images":[{"ref":"oci_image","name":"web"}],"kernels":{"arm64":"kernel"},"cmdline":"console=ttyS0","certificate":"certificate"}}
        \\{"type":"summary","resources":0,"images":2}
        \\
    ));
}

test "reset forgets the ISO images" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    // The second run would refuse an ISO image that is there already.
    for (0..2) |_| {
        configuration.reset();
        try configuration.run("a.star", right);
        try testing.expectEqual(1, configuration.isos.entries.items.len);
    }
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
