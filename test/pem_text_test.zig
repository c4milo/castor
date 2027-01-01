//! The text of a PEM file, such as a private key, where a file needs another value. No message and no output can show it.
const std = @import("std");
const castor = @import("castor");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const certificate = "certificate = '-----BEGIN CERTIFICATE-----\\nMIIB\\n-----END CERTIFICATE-----\\n'\n";
/// No real key: its text says so.
const key_text = "NOT+A+REAL+KEY";
const key = "key = '-----BEGIN PRIVATE KEY-----\\n" ++ key_text ++ "\\n-----END PRIVATE KEY-----\\n'\n";
const key_literal = "'-----BEGIN PRIVATE KEY----- " ++ key_text ++ " -----END PRIVATE KEY-----'";
/// A control character does not stop this one.
const key_on_one_line = "key = " ++ key_literal ++ "\n";

const name_reason = "for parameter name: it has the text of a PEM file. Give a name such as web-server";
const other_reason = ": it has the text of a PEM file";

test "a private key as the name of a resource" {
    try expect_failures(&.{
        // A rule with a format.
        .{ key ++ "aws.s3_bucket(name = key, region = virginia)", "aws.s3_bucket: " ++ name_reason },
        // A rule for a text with some characters, and one for any text.
        .{ key_on_one_line ++ "aws.iam_role(name = key, account = production, assume_role_policy = trust)", "aws.iam_role: " ++ name_reason },
        .{ key_on_one_line ++ "aws.internet_gateway(name = key, region = virginia)", "aws.internet_gateway: " ++ name_reason },
        .{ key ++ "aws.internet_gateway(name = key, region = virginia)", "aws.internet_gateway: " ++ name_reason },
        // The check of the resource has the rule.
        .{ key ++ "aws.route53_hosted_zone(name = key, account = production)", "aws.route53_hosted_zone: " ++ name_reason },
        .{ key ++ "aws.region(name = key, account = production)", "aws.region: " ++ name_reason },
        .{ key_on_one_line ++ "aws.account(name = key, id = '444444444444')", "aws.account: " ++ name_reason },
        .{ key ++ "oci_image(name = key, architecture = 'arm64', entrypoint = ['/a'])", "oci_image: " ++ name_reason },
    });
}

test "a private key as another argument" {
    try expect_failures(&.{
        .{ key ++ "aws.account(name = 'x', id = key)", "aws.account: for parameter id: it has the text of a PEM file. Give an ID of 12 digits" },
        .{ key ++ "aws.vpc(name = 'x', region = virginia, cidr_block = key)", "aws.vpc: for parameter cidr_block" ++ other_reason },
        .{ key_on_one_line ++ "aws.internet_gateway(name = 'x', region = virginia, tags = {'a': key})", "aws.internet_gateway: for parameter tags" ++ other_reason },
        .{ key_on_one_line ++ "aws.internet_gateway(name = 'x', region = virginia, tags = {key: 'a'})", "aws.internet_gateway: for parameter tags" ++ other_reason },
        .{ key_on_one_line ++ "aws.data.vpc(region = virginia, tags = {'a': key})", "aws.data.vpc: for parameter tags" ++ other_reason },
        .{ key ++ "aws.data.vpc(region = virginia, id = key)", "aws.data.vpc: for parameter id: it has the text of a PEM file. Give an ID such as vpc-0123456789abcdef0" },
        .{ key ++ "adopt(resource = vpc, id = key)", "adopt: for parameter id" ++ other_reason },
        .{ key_on_one_line ++ "oci_image(name = 'web', architecture = 'arm64', files = {'/a': key}, entrypoint = ['/a'])", "oci_image: for parameter files: it has the text of a PEM file. Give the path of the file" },
        .{ key_on_one_line ++ "encrypted_secret(file = key, names = ['a'])", "encrypted_secret: for parameter file: it has the text of a PEM file. Give the path of the file" },
    });
}

test "the arguments that can have a certificate" {
    try expect_success(certificate ++
        \\aws.iam_saml_provider(name = 'a', account = production, saml_metadata_document = certificate * 20)
        \\aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group], user_data = certificate)
        \\balancer = aws.load_balancer(name = 'a', type = 'application', scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = aws.subnet(name = 'z', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1b'))], security_groups = [group])
        \\aws.listener(load_balancer = balancer, port = 80, protocol = 'HTTP', fixed_response_config = FixedResponseConfig(status_code = '200', message_body = certificate))
    );
}

fn find_no_file(_: ?*anyopaque, _: []const u8) ?[]const u8 {
    return null;
}

test "neither the report nor the JSON shows the private key" {
    const gpa = std.testing.allocator;
    for ([_][]const u8{
        support.preamble ++ key ++ "aws.s3_bucket(name = key, region = virginia)",
        support.preamble ++ "aws.s3_bucket(name = '-----BEGIN PRIVATE KEY----- " ++ key_text ++ "', region = virginia)",
        support.preamble ++ key_on_one_line ++ "aws.internet_gateway(name = key, region = virginia)",
        // alondra writes the messages of these.
        support.preamble ++ key ++ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = key)",
        support.preamble ++ key ++ "aws.internet_gateway(name = 'x', region = virginia, **{key: 1})",
        support.preamble ++ key ++ "{}[key]",
        support.preamble ++ key ++ "fail(key)",
        // The check of the types finds these before the run.
        support.preamble ++ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = " ++ key_literal ++ ")",
        support.preamble ++ "load(" ++ key_literal ++ ", 'a')",
    }) |source| {
        var configuration: castor.Configuration = undefined;
        try configuration.init(gpa, .{ .loader = .{ .find = find_no_file } });
        defer configuration.deinit(gpa);
        try std.testing.expectError(error.Failed, configuration.run("a.star", source));
        var arena: std.heap.ArenaAllocator = .init(gpa);
        defer arena.deinit();
        var output: std.Io.Writer.Allocating = .init(arena.allocator());
        const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source}, .mistake = configuration.mistake() };
        try report.write(arena.allocator(), .plain(&output.writer), 80);
        try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_failure(report, arena.allocator());
        try std.testing.expect(std.mem.find(u8, output.written(), "the text of a PEM file") != null);
        try std.testing.expect(std.mem.find(u8, output.written(), key_text) == null);
    }
}

test "the report of a wrong enum value names the argument" {
    const start = "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = ";
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{});
    defer configuration.deinit(gpa);
    const source = support.preamble ++ key ++ start ++ "key)";
    try std.testing.expectError(error.Failed, configuration.run("a.star", source));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source} };
    const parts = (try report.find_mistakes(arena.allocator()))[0].parts;
    try std.testing.expectEqualStrings("aws.volume", parts.function.?);
    try std.testing.expectEqualStrings("volume_type", parts.parameter.?);
}

test "the report hides a private key in a long path of load" {
    // alondra cuts its message before the key, but castor keeps the whole path.
    const path = "a" ** 1100 ++ key_literal[1 .. key_literal.len - 1];
    const source = "load('" ++ path ++ "', 'a')";
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .loader = .{ .find = find_no_file } });
    defer configuration.deinit(gpa);
    try std.testing.expectError(error.Failed, configuration.run("a.star", source));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source}, .refused_load = .{ .path = path, .reason = "no such file" } };
    var output: std.Io.Writer.Allocating = .init(arena.allocator());
    try report.write(arena.allocator(), .plain(&output.writer), 80);
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_failure(report, arena.allocator());
    try std.testing.expect(std.mem.find(u8, output.written(), "the text of a PEM file") != null);
    try std.testing.expect(std.mem.find(u8, output.written(), key_text) == null);
}
