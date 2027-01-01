//! The repositories of Amazon ECR and their images: the message for each mistake, and what `castor show` prints.
const std = @import("std");
const castor = @import("castor");

const expect_failure = @import("image_files.zig").expect_failure;
const Reader = @import("image_files.zig").Reader;
const testing = std.testing;

const region =
    \\account = aws.account(name = 'a', id = '111122223333')
    \\region = aws.region(account = account, name = 'us-east-1')
    \\other_region = aws.region(account = account, name = 'eu-west-1')
    \\
;
const repository = region ++ "repository = aws.ecr_repository(name = 'shop/web', region = region)\n";
const image =
    \\web = oci_image(name = 'web', files = {'/bin/web': 'web'}, architecture = 'arm64', entrypoint = ['/bin/web'])
    \\
;
/// It has the same files as `image`, and so the same digest.
const same_image =
    \\same = oci_image(name = 'same', files = {'/bin/web': 'web'}, architecture = 'arm64', entrypoint = ['/bin/web'])
    \\
;
const push = "aws.ecr_image(repository = repository, oci_image = web)\n";

test "the mistakes in a repository and its images" {
    var reader: Reader = .{};
    for ([_][2][]const u8{
        .{ region ++ "aws.ecr_repository(name = 'Web', region = region)", "aws.ecr_repository: for parameter name: \"Web\" is not a valid repository name. Write 2 to 256 characters: lowercase letters and digits, with \".\", \"_\", \"__\", hyphens or \"/\" between them, such as shop/web" },
        .{ region ++ "aws.ecr_repository(name = '-----BEGIN PRIVATE KEY-----', region = region)", "aws.ecr_repository: for parameter name: it has the text of a PEM file. Give a name such as web-server" },
        .{ repository ++ "aws.ecr_repository(name = 'shop/web', region = region)", "aws.ecr_repository: a.star:4:32 already declares one with the same name" },
        .{ repository ++ image ++ "aws.ecr_image(repository = repository, oci_image = OciImage(name = 'web', digest = 'sha256:0'))", "aws.ecr_image: for parameter oci_image: it is not the result of a call of oci_image" },
        .{ repository ++ image ++ push ++ push, "aws.ecr_image: a.star:6:14 already declares one with the same repository and oci_image" },
        .{ repository ++ image ++ same_image ++ push ++ "aws.ecr_image(repository = repository, oci_image = same)", "aws.ecr_image: for parameter oci_image: same has the same digest as web, which a.star:7:14 puts in this repository" },
    }) |case| try expect_failure(case[0], &reader, case[1]);
}

test "castor shows a repository and its image, and one image can go to two regions" {
    var reader: Reader = .{};
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{ .file_reader = reader.file_reader(), .needs_project = false });
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", repository ++ image ++ push ++
        \\other = aws.ecr_repository(name = 'shop/web', region = other_region, tags = {'team': 'web'})
        \\aws.ecr_image(repository = other, oci_image = web)
    );
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expect(std.mem.endsWith(u8, output.written(),
        \\aws.ecr_repository "shop/web"  # a.star:4
        \\    region = aws.region "us-east-1" in aws.account "a" (111122223333)
        \\
        \\aws.ecr_image  # a.star:6
        \\    repository = aws.ecr_repository "shop/web" in aws.region "us-east-1" in aws.account "a" (111122223333)
        \\    oci_image  = oci_image "web"
        \\
        \\aws.ecr_repository "shop/web"  # a.star:7
        \\    region = aws.region "eu-west-1" in aws.account "a" (111122223333)
        \\    tags   = {"team": "web"}
        \\
        \\aws.ecr_image  # a.star:8
        \\    repository = aws.ecr_repository "shop/web" in aws.region "eu-west-1" in aws.account "a" (111122223333)
        \\    oci_image  = oci_image "web"
        \\
        \\4 resources and 1 image
        \\
    ));
}
