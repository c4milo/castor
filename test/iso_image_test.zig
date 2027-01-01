//! The ISO images that a file declares: the message for each mistake, and what `castor show` prints.
const std = @import("std");
const castor = @import("castor");

const expect_failure = @import("image_files.zig").expect_failure;
const Reader = @import("image_files.zig").Reader;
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
        .{ image_with("{'/bin/web': 'web', '/init': 'web'}") ++ call("web", "web", "kernel", "", "certificate"), "iso_image: for parameter images: the OCI image web has the file /init, but castor needs the path /init for the start of the system" },
        .{ image_with("{'/bin/web': 'web', '/dev/a': 'web'}") ++ call("web", "web", "kernel", "", "certificate"), "iso_image: for parameter images: the OCI image web has the file /dev/a, but castor needs the path /dev for the start of the system" },
        .{ right ++ call("web-installer", "web", "kernel", "", "certificate"), "iso_image: a.star:2:10 already declares one with the same name" },
        .{ right ++ call("web", "web", "kernel", "", "other_certificate"), "iso_image: for parameter certificate: other_certificate and certificate, the certificate of the ISO image web-installer, are for different private keys. Use certificates for the same key, or put the images in different files" },
        .{ image_named("web.iso") ++ call("web", "web", "kernel", "", "certificate"), "iso_image: for parameter name: castor build writes web.iso for this and for what a.star:1:16 declares. Choose another name" },
        .{ image ++ call("a", "web", "kernel", "", "certificate") ++ "other_" ++ image_named("a.iso"), "oci_image: for parameter name: castor build writes a.iso for this and for what a.star:2:10 declares. Choose another name" },
        .{ image ++ "[iso_image(name = 'web' + str(i), images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate') for i in range(65)]", "iso_image: the files declare more than 64 ISO images" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
}

/// An ISO image that installs on the disk that the Starlark expression `disk` names.
inline fn installing_on(comptime disk: []const u8) []const u8 {
    return image ++ "iso_image(name = 'web', images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate', install_on = " ++ disk ++ ")\n";
}

test "the disk that gets the system" {
    var reader: Reader = .{};
    inline for (.{ "/dev/sda", "smallest", "Pci(0x2,0x0", "PciRoot(0x0)/Pci(0x2,0x0)/", "(0x0)", "a b(0x0)", "PciRoot(0x0)/\u{e9}(0x0)" }) |disk| {
        try expect_failure(installing_on("'" ++ disk ++ "'"), &reader, "iso_image: for parameter install_on: \"" ++ disk ++ "\" is not a disk that the installer can find. Use \"smallest_disk\", or the slot as the installer shows it, such as \"PciRoot(0x0)/Pci(0x2,0x0)\"");
    }
    try expect_failure(installing_on("''"), &reader, "iso_image: for parameter install_on: the text is empty");
    try expect_failure(installing_on("'a' * 1025"), &reader, "iso_image: for parameter install_on: the text has 1025 characters, and the limit is 1024");
    try expect_failure(installing_on("'-----BEGIN PRIVATE KEY-----'"), &reader, "iso_image: for parameter install_on: it has the text of a PEM file. Give \"smallest_disk\" or a slot");

    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", installing_on("'PciRoot(0x0)/Pci(0x2,0x0)'") ++ "iso_image(name = 'small', images = [web], kernels = {'arm64': 'kernel'}, certificate = 'certificate', install_on = 'smallest_disk')");
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expect(std.mem.find(u8, output.written(), "    install_on  = \"PciRoot(0x0)/Pci(0x2,0x0)\"\n") != null);
    try testing.expect(std.mem.find(u8, output.written(), "    install_on  = \"smallest_disk\"\n") != null);
}

/// An ISO image whose kernel is the Starlark expression `kernel`.
inline fn compiled(comptime kernel: []const u8) []const u8 {
    return image ++ "iso_image(name = 'web', images = [web], kernels = {'arm64': " ++ kernel ++ "}, certificate = 'certificate')\n";
}

const sha256 = "ab" ** 32;

test "the mistakes in a kernel that castor compiles" {
    var reader: Reader = .{};
    const versioned = "linux_kernel(version = '7.3.11', sha256 = '" ++ sha256 ++ "', config = ";
    for ([_][2][]const u8{
        .{ compiled("linux_kernel(version = '7.3.11')"), "linux_kernel: for parameter version: it needs the SHA-256 of its source. Give sha256 too, from https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc" },
        .{ compiled("linux_kernel(sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter sha256: it needs the version that it belongs to. Give version too" },
        .{ compiled("linux_kernel(version = '7.4-rc1', sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter version: \"7.4-rc1\" is not a version of Linux, such as 7.3.11" },
        .{ compiled("linux_kernel(version = '7', sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter version: \"7\" is not a version of Linux, such as 7.3.11" },
        .{ compiled("linux_kernel(version = '7.03', sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter version: \"7.03\" is not a version of Linux, such as 7.3.11" },
        .{ compiled("linux_kernel(version = '7.3.0', sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter version: \"7.3.0\" is not a version of Linux, such as 7.3.11" },
        .{ compiled("linux_kernel(version = '7.3.1.1', sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter version: \"7.3.1.1\" is not a version of Linux, such as 7.3.11" },
        .{ compiled("linux_kernel(version = '6.6.167', sha256 = '" ++ sha256 ++ "')"), "linux_kernel: for parameter version: Linux 6.6.167 is older than 6.12, the oldest that castor compiles" },
        .{ compiled("linux_kernel(version = '7.3.11', sha256 = 'ABC')"), "linux_kernel: for parameter sha256: \"ABC\" is not a SHA-256: 64 digits and letters from a to f" },
        .{ compiled("linux_kernel(version = '-----BEGIN PRIVATE KEY-----', sha256 = 'a')"), "linux_kernel: for parameter version: it has the text of a PEM file. Give a version such as 7.3.11" },
        .{ compiled(versioned ++ "{'WIREGUARD': 'y'})"), "linux_kernel: for parameter config: \"WIREGUARD\" is not the name of an option, such as CONFIG_WIREGUARD" },
        .{ compiled(versioned ++ "{'CONFIG_A=y\\nCONFIG_B': 'y'})"), "linux_kernel: for parameter config: \"CONFIG_A=y\nCONFIG_B\" is not the name of an option, such as CONFIG_WIREGUARD" },
        .{ compiled(versioned ++ "{'CONFIG_WIREGUARD': 'm'})"), "linux_kernel: for parameter config: CONFIG_WIREGUARD = m needs kernel modules, and castor builds none. Use \"y\" to put the driver into the kernel" },
        .{ compiled(versioned ++ "{'CONFIG_MODULES': 'y'})"), "linux_kernel: for parameter config: castor builds no kernel modules, so CONFIG_MODULES must be \"n\". Leave it out, and set each driver to \"y\"" },
        .{ compiled(versioned ++ "{'CONFIG_EFI_STUB': 'n'})"), "linux_kernel: for parameter config: castor needs CONFIG_EFI_STUB to start the system, so it must be \"y\"" },
        .{ compiled(versioned ++ "{'CONFIG_HZ': 'yes'})"), "linux_kernel: for parameter config: CONFIG_HZ = yes is not a value that Linux takes. Use \"y\", \"n\", a number such as \"8\", or a text with its own quotes such as '\"text\"'" },
        .{ compiled(versioned ++ "{'CONFIG_A': '\"" ++ "a" ** 2046 ++ "\"'})"), "linux_kernel: for parameter config: the value of CONFIG_A has 2048 characters, and the limit is 2047" },
        .{ compiled(versioned ++ "{'CONFIG_A': '-----BEGIN PRIVATE KEY-----'})"), "linux_kernel: for parameter config: it has the text of a PEM file. An image must have no secret" },
        .{ compiled("LinuxKernel(version = '7.3.11 && false', sha256 = '" ++ sha256 ++ "')"), "iso_image: for parameter kernels.arm64: \"7.3.11 && false\" is not a version of Linux, such as 7.3.11" },
        .{ image ++ "iso_image(name = 'web', images = [web], kernels = {'arm64': 'kernel', 'amd64': linux_kernel()}, certificate = 'certificate')", "iso_image: for parameter kernels: castor would compile a kernel for amd64, but no image has that architecture" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
    reader.layer_size = castor.limits.system_bytes_max + 1;
    try expect_failure(compiled("linux_kernel()"), &reader, "iso_image: for parameter images: the files of web and its kernel have more than 1024 MiB together, and the system must fit in memory");
}

test "a kernel option has no character that could run a command in the container" {
    var reader: Reader = .{};
    inline for (.{ "$", "`", "\\\\", "\"", "\\'", "#", ";", "|", "&", "<", ">", "(", ")", "{", "}", "[", "]", "*", "?", "!", "~", "^", "\\n", "\\r", "\\t", "\\0", "\u{e9}" }) |character| {
        const text = "linux_kernel(config = {'CONFIG_LOCALVERSION': '\"a" ++ character ++ "b\"'})";
        try expect_failure(compiled(text), &reader, "linux_kernel: for parameter config: the value of CONFIG_LOCALVERSION has a character that castor does not allow. Use only letters, digits, spaces and _-+.,:/=@%");
    }
    // The name of an option has fewer characters still.
    inline for (.{ "$", "`", "\"", "#", ";", " ", "=", "-", "." }) |character| {
        const name = "CONFIG_A" ++ character ++ "B";
        try expect_failure(compiled("linux_kernel(config = {'" ++ name ++ "': 'y'})"), &reader, "linux_kernel: for parameter config: \"" ++ name ++ "\" is not the name of an option, such as CONFIG_WIREGUARD");
    }
}

test "castor shows a kernel that it compiles" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader() });
    defer configuration.deinit(testing.allocator);
    const kernel = "linux_kernel(version = '6.18.71', sha256 = '" ++ sha256 ++ "', config = {'CONFIG_WIREGUARD': 'y', 'CONFIG_LOG_BUF_SHIFT': '18', 'CONFIG_LOCALVERSION': '\"-web\"', 'CONFIG_MODULES': 'n', 'CONFIG_XFS_FS': 'n'})";
    try configuration.run("a.star", "kernel: LinuxKernel = " ++ kernel ++ "\n" ++ compiled("kernel"));
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expect(std.mem.find(u8, output.written(),
        \\    kernels     = {
        \\        "arm64": linux_kernel(
        \\            version = "6.18.71",
        \\            sha256  = "
    ++ sha256 ++
        \\",
        \\            config  = {
        \\                "CONFIG_WIREGUARD":     "y",
        \\                "CONFIG_LOG_BUF_SHIFT": "18",
        \\                "CONFIG_LOCALVERSION":  "\"-web\"",
        \\                "CONFIG_MODULES":       "n",
        \\                "CONFIG_XFS_FS":        "n",
        \\            },
        \\        ),
        \\    }
    ) != null);
    output.clearRetainingCapacity();
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_all(&configuration);
    try testing.expect(std.mem.find(u8, output.written(),
        \\"kernels":{"arm64":{"version":"6.18.71","sha256":"
    ++ sha256 ++
        \\","config":{"CONFIG_WIREGUARD":"y","CONFIG_LOG_BUF_SHIFT":"18","CONFIG_LOCALVERSION":"\"-web\"","CONFIG_MODULES":"n","CONFIG_XFS_FS":"n"}}}
    ) != null);
}

test "the limits of an ISO image" {
    // The headers of the kernel say that it has 512 bytes, and one kernel has only a part of them.
    var reader: Reader = .{ .kernel_size = 511 };
    try expect_failure(right, &reader, "iso_image: for parameter kernels: kernel is not complete: its end is missing. Copy it again");
    reader = .{ .kernel_size = castor.limits.kernel_bytes_max + 1 };
    try expect_failure(right, &reader, "iso_image: for parameter kernels: kernel has more than 128 MiB");
    reader = .{ .layer_size = castor.limits.system_bytes_max };
    try expect_failure(right, &reader, "iso_image: for parameter images: the files of web and its kernel have more than 1024 MiB together, and the system must fit in memory");
    reader = .{ .reserved_name = "init" };
    try expect_failure(right, &reader, "iso_image: for parameter images: the rootfs of the OCI image web has /init, but castor needs this path for the start of the system");
    reader = .{ .kernel_refusal = .{ .path = "kernel", .reason = "castor has no permission to read it" } };
    try expect_failure(right, &reader, "iso_image: for parameter kernels: kernel: castor has no permission to read it");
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
    try expect_shown(right ++ call("web", "web", "kernel", "", "other_certificate"), .{ .headline = "other_certificate and certificate, the certificate of the ISO image web-installer, are for different private keys", .parameter = "certificate", .help = "Use certificates for the same key, or put the images in different files", .marked = "'other_certificate'" });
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
        \\{"type":"summary","resources":0,"images":2,"data_sources":0,"unchecked":0}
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
