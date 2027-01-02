//! Tests of `project`: its mistakes, and the resources of AWS that belong to it.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const stdx = @import("stdx");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const named = support.named;
const Test = support.Test;
const testing = std.testing;

fn test_crypto() stdx.crypto.Context {
    return stdx.crypto.init(.detect(), .{ .ptr = undefined, .fillFn = no_random });
}

fn no_random(_: *anyopaque, bytes: []u8) void {
    @memset(bytes, 0);
}

fn expect_failure(source: []const u8, expected: []const u8) !void {
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{});
    defer configuration.deinit(testing.allocator);
    try testing.expectError(error.Failed, configuration.run("a.star", source));
    var buffer: [512]u8 = undefined;
    const position = configuration.evaluator.failure.position;
    try testing.expectEqualStrings(expected, try std.fmt.bufPrint(&buffer, "{d}:{d} {s}", .{ position.line, position.column, configuration.evaluator.failure.message() }));
}

test "a file with resources needs a project" {
    try expect_failure(support.vpc_source, "3:14 aws.vpc: the files declare resources, but no project. Add the line project(name = \"shop\"), with the name of your project");
    // No resource needs one.
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{});
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", "aws.account(name = 'a', id = '111122223333')");
}

test "mistakes in a project" {
    const names = "is not a name of 1 to 63 lowercase letters, digits and hyphens";
    try expect_failure("project(name = 'Shop')", "1:8 project: for parameter name: \"Shop\" " ++ names);
    try expect_failure("project(name = 'shop/new')", "1:8 project: for parameter name: \"shop/new\" " ++ names);
    try expect_failure("project(name = '')", "1:8 project: for parameter name: \"\" " ++ names);
    try expect_failure("project(name = 'a')\nproject(name = 'a')", "2:8 project: a.star:1:8 names the project already, and all files of a run have one project");
}

test "mistakes in the state of a project" {
    const description = " is not a path that goes down from the root folder, such as .castor";
    for ([_][]const u8{ "", "/tmp/castor", "../state", "state/../other", "state/" }) |path| {
        var source: [128]u8 = undefined;
        var expected: [256]u8 = undefined;
        try expect_failure(
            try std.fmt.bufPrint(&source, "project(name = 'shop', state = LocalState(path = '{s}'))", .{path}),
            try std.fmt.bufPrint(&expected, "1:8 project: for parameter state.path: \"{s}\"" ++ description, .{path}),
        );
    }
}

test "mistakes in a bucket for the state" {
    const start = "region = aws.region(account = aws.account(name = 'a', id = '111122223333'), name = 'us-east-1')\n";
    const name_description = " is not the name of a bucket that can have a state: 3 to 63 lowercase letters, digits and hyphens, with a letter or a digit at each end";
    try expect_failure(start ++ "aws.StateBucket(name = 'acme.state', region = region)", "2:16 aws.StateBucket: for parameter name: \"acme.state\"" ++ name_description);
    const prefix_description = " is not a prefix such as castor or teams/web: 256 letters, digits and the characters - _ . at most, in parts with a slash between them";
    try expect_failure(start ++ "aws.StateBucket(name = 'acme-state', region = region, prefix = '/castor')", "2:16 aws.StateBucket: for parameter prefix: \"/castor\"" ++ prefix_description);
}

test "the state of a project is a folder or a bucket" {
    const source =
        \\region = aws.region(account = aws.account(name = 'a', id = '111122223333'), name = 'us-east-1')
        \\project(name = 'shop', state = aws.StateBucket(name = 'acme-state', region = region))
    ;
    var configuration: castor.Configuration = undefined;
    try configuration.init(testing.allocator, .{});
    defer configuration.deinit(testing.allocator);
    try configuration.run("a.star", source);
    const bucket = configuration.resources.project.?.state.?.bucket;
    try testing.expectEqualStrings("acme-state", bucket.name);
    try testing.expectEqualStrings("castor", bucket.prefix);
    try testing.expectEqualStrings("us-east-1", configuration.resources.get(bucket.region).name);
}

test "castor finds only the resources of the project" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const other_id = try support.make_vpc(session, "10.0.0.0/16");
    try testing.expect(session.service.find(other_id).?.set_tag("castor:project", "blog"));
    try self.compare();
    try testing.expectEqualStrings(vpc_id, self.states()[0].found.id.?);
    try testing.expectEqual(0, self.comparison.undeclared.items.len);
}

/// Gives a resource the tag of the file at `path`.
fn set_source(self: *Test, id: []const u8, path: []const u8) !void {
    var buffer: [160]u8 = undefined;
    const source_path: castor.SourcePath = .init(test_crypto(), path);
    const value = try std.fmt.bufPrint(&buffer, "{s}/{s}", .{ source_path.digest, "0" ** 64 });
    try testing.expect(self.client.virginia.service.find(id).?.set_tag("castor:source", value));
}

test "castor refuses a second file with the same project" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    const crypto = test_crypto();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    self.comparison.source_path = .init(crypto, "network/web.star");
    // A resource without the tag gets it with the next apply.
    try self.compare();
    try set_source(self, vpc_id, "network/web.star");
    self.comparison.clear();
    try self.compare();

    // The other file declares a resource that this one does not.
    try session.call(ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{.{ .key = "castor:name", .value = "other" }} });
    try set_source(self, vpc_id, "web.star");
    self.comparison.clear();
    try testing.expectError(error.OtherFile, self.compare());
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_other_file(&self.configuration, self.comparison.other_file.?, &output.writer);
    try testing.expectEqualStrings("aws.vpc \"other\" vpc-00000000000000001 in us-east-1 is of the project shop, but its tag castor:source has the path of another file", output.written());

    // The file of that path sees the resource as its own.
    self.comparison.clear();
    self.comparison.source_path = .init(crypto, "web.star");
    try self.compare();
    try testing.expectEqual(1, self.comparison.undeclared.items.len);
}

test "a name that is only a tag has the characters of a tag" {
    try expect_failure(
        "project(name = 'shop')\naws.internet_gateway(name = 'a;b', region = aws.region(account = aws.account(name = 'a', id = '111122223333'), name = 'us-east-1'))",
        "2:21 aws.internet_gateway: for parameter name: \"a;b\" can have only letters, digits, spaces and these characters: _.:/=+-@",
    );
}

test "the name of an OIDC provider has the rules of IAM for a tag" {
    try expect_failure(
        "project(name = 'shop')\naws.iam_oidc_provider(name = 'aws:github', account = aws.account(name = 'a', id = '111122223333'), url = 'https://token.actions.githubusercontent.com')",
        "2:22 aws.iam_oidc_provider: for parameter name: \"aws:github\" starts with aws:, which AWS keeps for itself",
    );
}

test "a name that cannot be a tag" {
    const self = try Test.start(support.vpc_source ++
        \\aws.security_group(name = "web (old)", vpc = web, description = "Test", ingress = [], egress = [Egress(cidr_ip = "0.0.0.0/0")])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    _ = try support.make_group(session, vpc_id, "web (old)", "Test", named("x")[0..1]);
    try self.compare();
    try testing.expectEqual(0, self.differences(1).len);
}

test "a prefix list whose name cannot be a tag" {
    const self = try Test.start(support.vpc_source ++
        \\aws.prefix_list(name = "web;old", region = region, address_family = "IPv4", max_entries = 1, entries = [])
    );
    defer self.end();
    const list = self.client.virginia.service.add(.@"prefix-list").?;
    list.xml = .from("<addressFamily>IPv4</addressFamily><state>create-complete</state><prefixListName>web;old</prefixListName><maxEntries>1</maxEntries>");
    try testing.expect(list.set_tag("castor:project", "shop"));
    try self.compare();
    try testing.expectEqual(0, self.differences(1).len);
}

test "a resource that lost its name" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    const gateway_id = try support.make_gateway(self.client.virginia, named("x")[0..1]);
    try self.compare();
    try testing.expectEqualStrings(gateway_id, self.comparison.undeclared.items[0].name);
}
