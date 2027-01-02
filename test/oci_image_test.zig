//! The images that a file declares: the message for each mistake, and what `castor show` prints.
const std = @import("std");
const castor = @import("castor");
const oci = @import("oci");
const stdx = @import("stdx");

const testing = std.testing;

const right_files = "{'/bin/web': 'build/web', '/bin/web-old': 'data', '/data': 'data', '/notes': 'notes', '/start': 'start'}";
const right = call("web", right_files, "amd64", "['/bin/web', 'serve']");

/// This computer has a program for amd64 at `build/web`, a text that can run at `notes`, and a file that cannot at `data`.
fn read_program(_: ?*anyopaque, content: castor.ImageContent, program: []const u8) castor.FileReader.Program {
    const path = for (content.files.entries) |file| {
        if (std.mem.eql(u8, file.key, program)) break file.value;
    } else return .missing;
    if (std.mem.eql(u8, path, "none")) return missing;
    if (std.mem.eql(u8, path, "build/web")) return .{ .file = .{ .path = path, .header = &web_header } };
    if (std.mem.eql(u8, path, "notes")) return .{ .file = .{ .path = path, .header = "some text" } };
    if (std.mem.eql(u8, path, "start")) return .{ .file = .{ .path = path, .header = "#!/bin/sh" } };
    return .{ .refused = .{ .path = path, .reason = "it is not executable" } };
}

fn hash_layer(_: ?*anyopaque, content: castor.ImageContent) castor.FileReader.ImageLayer {
    if (content.rootfs) |rootfs| {
        // With `base.tar`, the host refuses a file of the list whose path ends the same.
        const path = if (std.mem.eql(u8, rootfs, "base.tar")) "app/old/base.tar" else "app/root.tar";
        return .{ .refused = .{ .path = path, .reason = "it is not a tar file" } };
    }
    for (content.files.entries) |file| {
        if (std.mem.eql(u8, file.value, "none")) return .{ .refused = missing.refused };
    }
    return .{ .layer = .{ .descriptor = .of(test_crypto(), "the layer") } };
}

/// Only `iso_image` uses it.
fn read_start(_: ?*anyopaque, _: []const u8, _: usize) castor.FileReader.Start {
    unreachable;
}

const missing: castor.FileReader.Program = .{ .refused = .{ .path = "none", .reason = "there is no such file" } };
const web_header = oci.executable.elf_header(.X86_64);

fn no_random(_: *anyopaque, bytes: []u8) void {
    @memset(bytes, 0);
}

fn test_crypto() stdx.crypto.Context {
    return stdx.crypto.init(.detect(), .{ .ptr = undefined, .fillFn = no_random });
}

/// Only `iso_image` and `disk_image` use it.
fn hash_file(_: ?*anyopaque, _: []const u8) castor.FileReader.Layer {
    unreachable;
}

/// No file of these tests has an `aws.image`.
fn hash_disk(_: ?*anyopaque, _: *const castor.Disk) castor.FileReader.Layer {
    unreachable;
}

/// No file of these tests has an `aws.s3_object`.
fn hash_iso(_: ?*anyopaque, _: *const castor.Iso) castor.FileReader.Layer {
    unreachable;
}

fn test_reader() castor.FileReader {
    return .{ .context = null, .read_program = read_program, .hash_layer = hash_layer, .read_start = read_start, .hash_file = hash_file, .hash_disk = hash_disk, .hash_iso = hash_iso, .crypto = test_crypto() };
}

fn expect_failure(source: []const u8, has_reader: bool, expected: []const u8) !void {
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = if (has_reader) test_reader() else null });
    defer configuration.deinit(testing.allocator);
    if (configuration.run("a.star", source)) |_| {
        std.debug.print("no failure for: {s}\n", .{source});
        return error.TestExpectedFailure;
    } else |_| {}
    try testing.expectEqualStrings(expected, configuration.evaluator.failure.message());
}

/// The source of a call of `oci_image`. `files` and `entrypoint` are Starlark expressions.
fn call(comptime name: []const u8, comptime files: []const u8, comptime architecture: []const u8, comptime entrypoint: []const u8) []const u8 {
    return "oci_image(name = '" ++ name ++ "', files = " ++ files ++ ", architecture = '" ++ architecture ++ "', entrypoint = " ++ entrypoint ++ ")";
}

test "the mistakes in an image" {
    const name_rule = " is not the name of an image, such as web-server: 128 characters at most, lowercase letters and digits, with \".\", \"_\", \"__\" or hyphens between them";
    for ([_][2][]const u8{
        .{ call("Web", right_files, "amd64", "['/bin/web']"), "oci_image: for parameter name: \"Web\"" ++ name_rule },
        .{ call("a/b", right_files, "amd64", "['/bin/web']"), "oci_image: for parameter name: \"a/b\"" ++ name_rule },
        .{ call("a" ** 129, right_files, "amd64", "['/bin/web']"), "oci_image: for parameter name: \"" ++ "a" ** 129 ++ "\"" ++ name_rule },
        .{ call("web", "{'/bin/web': 'none'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: none: there is no such file" },
        .{ call("web", "{'/bin/web': 'build/web', '/data': 'none'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: none: there is no such file" },
        .{ call("web", "{'/bin/web': ''}", "amd64", "['/bin/web']"), "oci_image: for parameter files: the text is empty" },
        .{ call("web", "{'bin/web': 'build/web'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: \"bin/web\" is not a path in the image, such as /usr/bin/server" },
        .{ call("web", "{'/bin/web/': 'build/web'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: \"/bin/web/\" is not a path in the image, such as /usr/bin/server" },
        .{ call("web", "{'/bin/web': 'build/web', '/.wh.a/b': 'data'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: /.wh.a/b has a name that removes a file from an image" },
        .{ call("web", "{'/bin/web': 'build/web', '/a/" ++ "b" ** 256 ++ "': 'data'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: a part of /a/" ++ "b" ** 256 ++ " has more than 255 bytes" },
        .{ call("web", "{'/bin/web': 'build/web', '/bin': 'data'}", "amd64", "['/bin/web']"), "oci_image: for parameter files: /bin cannot be a file and the folder of /bin/web" },
        .{ call("web", "{'/bin/web' + str(i): 'data' for i in range(1001)}", "amd64", "['/bin/web']"), "oci_image: for parameter files: 1001 elements are more than 1000" },
        .{ call("web", "{}", "amd64", "['/bin/web']"), "oci_image: for parameter entrypoint: the image has no file \"/bin/web\"" },
        .{ call("web", right_files, "amd64", "[]"), "oci_image: for parameter entrypoint: the image needs a program to run" },
        .{ call("web", right_files, "amd64", "['/bin/web', '']"), "oci_image: for parameter entrypoint[1]: the text is empty" },
        .{ call("web", right_files, "amd64", "['bin/web']"), "oci_image: for parameter entrypoint: \"bin/web\" is not a path in the image, such as /usr/bin/server" },
        .{ call("web", right_files, "amd64", "['/bin/../bin/web']"), "oci_image: for parameter entrypoint: \"/bin/../bin/web\" is not a path in the image, such as /usr/bin/server" },
        .{ call("web", right_files, "amd64", "['/']"), "oci_image: for parameter entrypoint: \"/\" is not a path in the image, such as /usr/bin/server" },
        .{ call("web", right_files, "amd64", "['/data']"), "oci_image: for parameter files: data: it is not executable" },
        .{ call("web", right_files, "amd64", "['/notes']"), "oci_image: for parameter entrypoint: notes is not a program for Linux" },
        .{ call("web", right_files, "amd64", "['/start']"), "oci_image: for parameter entrypoint: start is a script. Name its interpreter first, such as [\"/bin/sh\", \"/start\"]" },
        .{ call("web", right_files, "arm64", "['/bin/web']"), "oci_image: for parameter entrypoint: build/web is not a program for arm64, the architecture of the image" },
        .{ call("web", right_files, "amd64", "['/bin/web'] + ['x' * 1000] * 100"), "oci_image: for parameter entrypoint: the arguments are too long" },
        .{ "oci_image(name = 'web', rootfs = '', architecture = 'amd64', entrypoint = ['/bin/web'])", "oci_image: for parameter rootfs: the text is empty" },
        .{ "oci_image(name = 'web', rootfs = 'root.tar', files = " ++ right_files ++ ", architecture = 'amd64', entrypoint = ['/bin/web'])", "oci_image: for parameter rootfs: app/root.tar: it is not a tar file" },
        .{ "oci_image(name = 'web', rootfs = 'base.tar', files = {'/bin/web': 'build/web', '/data': 'old/base.tar'}, architecture = 'amd64', entrypoint = ['/bin/web'])", "oci_image: for parameter files: app/old/base.tar: it is not a tar file" },
        .{ right ++ "\n" ++ right, "oci_image: a.star:1:10 already declares one with the same name" },
        .{ "[oci_image(name = 'web' + str(i), files = " ++ right_files ++ ", architecture = 'amd64', entrypoint = ['/bin/web']) for i in range(65)]", "oci_image: the files declare more than 64 images" },
    }) |case| try expect_failure(case[0], true, case[1]);
    try expect_failure(right, false, "oci_image: this program cannot read the files of an image");
}

test "the place of a refused file" {
    const source = "oci_image(name = 'web', files = {'/bin/web': 'build/web', '/data': 'none'}, architecture = 'amd64', entrypoint = ['/bin/web'])";
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = test_reader() });
    defer configuration.deinit(testing.allocator);
    try testing.expectError(error.Failed, configuration.run("a.star", source));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source}, .mistake = configuration.mistake() };
    const found = (try report.find_mistakes(arena.allocator()))[0];
    try testing.expectEqual(std.mem.find(u8, source, "'none'").? + 1, found.shown.place.?.column);
    try testing.expectEqual("'none'".len, found.shown.excerpt.?.marked_length);
}

/// Keeps the last line that a file printed.
const Printed = struct {
    buffer: [256]u8 = undefined,
    len: usize = 0,

    fn write(context: ?*anyopaque, text: []const u8) void {
        const printed: *Printed = @ptrCast(@alignCast(context.?));
        @memcpy(printed.buffer[0..text.len], text);
        printed.len = text.len;
    }

    fn line(printed: *const Printed) []const u8 {
        return printed.buffer[0..printed.len];
    }
};

test "a file reads the digest of an image, and castor shows it" {
    const digest = "sha256:ff8c949c206a09c272196d92c885aedd840c49793ceef0786683f45ad1fd2622";
    var printed: Printed = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = test_reader(), .printer = .{ .context = &printed, .write = Printed.write } });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", "image: OciImage = " ++ right ++ "\nprint(image.name + '@' + image.digest)");
    try testing.expectEqualStrings("web@" ++ digest, printed.line());
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expectEqualStrings(
        \\oci_image "web"  # a.star:1
        \\    files        = {
        \\        "/bin/web":     "build/web",
        \\        "/bin/web-old": "data",
        \\        "/data":        "data",
        \\        "/notes":       "notes",
        \\        "/start":       "start",
        \\    }
        \\    architecture = "amd64"
        \\    entrypoint   = ["/bin/web", "serve"]
        \\    digest       = "
    ++ digest ++
        \\"
        \\
        \\1 image
        \\
    , output.written());
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
