//! Tests of castor as a library: how a program gives values to the files, and how a service runs files many times.
const std = @import("std");
const castor = @import("castor");

const expect_equal = std.testing.expectEqual;
const expect_string = std.testing.expectEqualStrings;

const network =
    \\production = aws.account(name = "production", id = "222222222222")
    \\project(name = "web")
    \\def main(region: str, cidr_block: str, zones: list[str] = []) -> None:
    \\    vpc = aws.vpc(name = "web", region = aws.region(account = production, name = region), cidr_block = cidr_block)
    \\    for index, zone in enumerate(zones):
    \\        aws.subnet(name = zone, vpc = vpc, cidr_block = cidr_subnet(cidr_block = cidr_block, prefix_length = 20, index = index), availability_zone = region + zone)
;

const Fixture = struct {
    configuration: castor.Configuration = undefined,

    fn init(fixture: *Fixture, options: castor.Configuration.Options) !*castor.Configuration {
        try fixture.configuration.init(std.testing.allocator, options);
        return &fixture.configuration;
    }

    fn deinit(fixture: *Fixture) void {
        fixture.configuration.deinit(std.testing.allocator);
    }
};

/// Calls `main`, which must fail with this kind and this message.
fn expect_refusal(source: []const u8, arguments: anytype, kind: @FieldType(castor.alondra.Failure, "kind"), message: []const u8) !void {
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    try std.testing.expectError(error.Failed, configuration.call("network.star", source, "main", arguments));
    try expect_string(message, configuration.evaluator.failure.message());
    try expect_equal(kind, configuration.evaluator.failure.kind);
    // The code outside `main` declares an account, so none means that no code ran.
    if (kind == .arguments) try expect_equal(0, configuration.resources.providers.aws.accounts.items.len);
}

test "a program gives values to a file and reads the resources" {
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    try configuration.call("network.star", network, "main", .{ .region = "us-east-1", .cidr_block = "10.0.0.0/16", .zones = &.{ "a", "b" } });
    var subnets = configuration.resources.all(castor.ResourceType("aws.subnet"));
    for ([_][2][]const u8{ .{ "a", "10.0.0.0/20" }, .{ "b", "10.0.16.0/20" } }) |expected| {
        const subnet = subnets.next().?;
        try expect_string(expected[0], subnet.name);
        try expect_string(expected[1], subnet.cidr_block);
        try expect_string("web", configuration.resources.get(subnet.vpc).name);
    }
    try expect_equal(null, subnets.next());
}

test "the kind of a failure tells wrong arguments from another mistake" {
    try expect_refusal(network, .{ .region = 5, .cidr_block = "10.0.0.0/16" }, .arguments, "main: for parameter region: got int, want str");
    try expect_refusal(network, .{ .region = "us-east-1" }, .arguments, "main: missing argument for cidr_block");
    try expect_refusal(network, .{ .region = "us-east-1", .cidr_block = "10.0.0.0/16", .zone = "a" }, .arguments, "main: unexpected keyword argument zone (did you mean zones?)");
    try expect_refusal(network ++ "\naws.account(name = 5, id = \"333333333333\")", .{ .region = "us-east-1", .cidr_block = "10.0.0.0/16" }, .type, "aws.account: for parameter name: got int, want str");
    // The type is right, so only the check of the resource refuses the value.
    try expect_refusal(network, .{ .region = "us-east-1", .cidr_block = "10.0.0.1/16" }, .evaluation, "aws.vpc: for parameter cidr_block: 10.0.0.1/16 does not start at the first address of its block");
    try expect_refusal("", .{}, .evaluation, "the file defines no function main");
}

test "a value can have a type of the program" {
    const Zone = struct { name: []const u8, is_public: bool = false };
    const source =
        \\def main(zones: list[Zone]) -> None:
        \\    for zone in zones:
        \\        aws.account(name = zone.name, id = "222222222222" if zone.is_public else "333333333333")
    ;
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    const zones = [_]Zone{ .{ .name = "a" }, .{ .name = "b", .is_public = true } };
    // `reset` forgets the type too.
    for (0..2) |_| {
        try configuration.define_type(Zone);
        try configuration.call("zones.star", source, "main", .{ .zones = @as([]const Zone, &zones) });
        try expect_equal(2, configuration.resources.providers.aws.accounts.items.len);
        try expect_string("333333333333", configuration.resources.providers.aws.accounts.items[0].id);
        configuration.reset();
    }
}

test "reset forgets the last run" {
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    // The second run would refuse a VPC or an account that is there already with another block or ID.
    for ([_][]const u8{ "10.0.0.0/16", "10.1.0.0/16" }) |cidr_block| {
        configuration.reset();
        try configuration.call("network.star", network, "main", .{ .region = "us-east-1", .cidr_block = cidr_block });
        try expect_equal(1, configuration.resources.entries.items.len);
        try expect_equal(1, configuration.resources.providers.aws.accounts.items.len);
        try expect_equal(1, configuration.resources.providers.aws.regions.items.len);
        try expect_string(cidr_block, configuration.resources.entries.items[0].resource.@"aws.vpc".cidr_block);
    }
}

test "a program reads a masked text, and reset forgets it" {
    const source =
        \\project(name = "web")
        \\def main(script: str) -> None:
        \\    region = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "us-east-1")
        \\    vpc = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\    group = aws.security_group(name = "web", vpc = vpc, description = "web", ingress = [], egress = [])
        \\    aws.launch_template(name = "web", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask(script))
    ;
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    for ([_][]const u8{ "#!/bin/sh\necho first", "#!/bin/sh\necho second" }) |script| {
        configuration.reset();
        try configuration.call("web.star", source, "main", .{ .script = script });
        const resources = &configuration.resources;
        try expect_equal(1, resources.masked_texts.texts.items.len);
        var templates = resources.all(castor.ResourceType("aws.launch_template"));
        try expect_string(script, resources.masked_texts.text_of(templates.next().?.user_data.?));
    }
}

test "a run after a failure" {
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    // The first run declares the VPC before it fails.
    const arguments = .{ .region = "us-east-1", .cidr_block = "10.0.0.0/16", .zones = &.{"z"} };
    try std.testing.expectError(error.Failed, configuration.call("network.star", network, "main", arguments));
    try expect_equal(1, configuration.resources.entries.items.len);
    configuration.reset();
    try configuration.run("account.star", "aws.account(name = \"production\", id = \"333333333333\")");
    try expect_equal(0, configuration.resources.entries.items.len);
}

test "reset forgets what a check knows about the last mistake" {
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{});
    defer fixture.deinit();
    for ([_][]const u8{ "aws.account(name = \"a\", id = \"1\")", "oci_image(name = 'web', files = {'web': 'web'}, architecture = 'amd64', entrypoint = ['/web'])", "cloud_config(runcmd = [])" }) |source| {
        configuration.reset();
        try std.testing.expectError(error.Failed, configuration.run("a.star", source));
        try std.testing.expect(configuration.mistake() != null);
        configuration.reset();
        try std.testing.expectError(error.Failed, configuration.run("a.star", "x = 5 +"));
        try expect_equal(null, configuration.mistake());
    }
}

test "a program sets the limits of a run and can stop it" {
    const loop = "def main() -> None:\n    for i in range(100000):\n        pass\n";
    var fixture: Fixture = .{};
    const configuration = try fixture.init(.{ .steps_max = 1000, .heap_bytes = 4 << 20 });
    defer fixture.deinit();
    try std.testing.expectError(error.Failed, configuration.call("loop.star", loop, "main", .{}));
    try expect_equal(.step_limit, configuration.evaluator.failure.kind);
    configuration.reset();
    try std.testing.expectError(error.Failed, configuration.run("large.star", "x = \"a\" * (5 << 20)\n"));
    try expect_equal(.heap_full, configuration.evaluator.failure.kind);
    configuration.reset();
    configuration.evaluator.cancel();
    try std.testing.expectError(error.Failed, configuration.run("empty.star", ""));
    try expect_equal(.cancelled, configuration.evaluator.failure.kind);
    configuration.reset();
    try configuration.run("empty.star", "");
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
