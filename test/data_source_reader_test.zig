//! Reads data sources from the fake EC2, and runs the files again with them.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const fake = @import("fake");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const make_group = support.make_group;
const named = support.named;
const Problem = castor.DataSourceProblem;
const Test = support.Test;
const testing = std.testing;

pub const preamble =
    \\production = aws.account(name = "production", id = "111122223333")
    \\region = aws.region(account = production, name = "us-east-1")
    \\ireland = aws.region(account = production, name = "eu-west-1")
    \\
;

/// Has one file, and what castor reads for it.
pub const Lookup = struct {
    shared: *Test,
    reader: castor.DataSourceReader,
    source: []const u8,

    pub fn start(source: []const u8) !Lookup {
        const shared: *Test = try .start(source);
        errdefer shared.end();
        return .{ .shared = shared, .reader = try .init(testing.allocator), .source = shared.source };
    }

    pub fn end(lookup: *Lookup) void {
        lookup.reader.deinit(testing.allocator);
        lookup.shared.end();
    }

    fn read(lookup: *Lookup) !void {
        // The answers must not point into a page.
        defer @memset(lookup.reader.page_answer, 0xaa);
        try lookup.reader.read(&lookup.shared.configuration.resources, &lookup.shared.client);
    }

    /// Reads, and runs the file again.
    fn read_and_run(lookup: *Lookup) !void {
        try lookup.read();
        try lookup.run_again();
    }

    fn run_again(lookup: *Lookup) !void {
        try testing.expectEqual(0, lookup.reader.problems.items.len);
        const configuration = &lookup.shared.configuration;
        configuration.reset_with_answers(lookup.reader.answers.items);
        try configuration.run("a.star", lookup.source);
    }

    fn expect_mistake(lookup: *Lookup, expected: []const u8) !void {
        try testing.expectError(error.Failed, lookup.run_again());
        try testing.expectEqualStrings(expected, lookup.shared.configuration.evaluator.failure.message());
    }

    fn expect_problems(lookup: *Lookup, expected: []const u8) !void {
        try lookup.read();
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        const report: castor.LookupReport = .{ .configuration = &lookup.shared.configuration, .reader = &lookup.reader, .sources = &.{lookup.source} };
        var found: std.Io.Writer.Allocating = .init(testing.allocator);
        defer found.deinit();
        for (try report.find_problems(arena.allocator())) |problem| {
            const place = problem.found.shown.place.?;
            try found.writer.print("{d}:{d} {t}: {s}\n    {s}\n", .{ place.line, place.column, problem.reason, problem.found.text, problem.found.parts.help.? });
        }
        try testing.expectEqualStrings(expected, found.written());
    }

    pub fn expect_lines(lookup: *Lookup, expected: []const u8) !void {
        try lookup.read();
        var arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer arena.deinit();
        var output: std.Io.Writer.Allocating = .init(testing.allocator);
        defer output.deinit();
        const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
        try json.show_lookup_problems(.{ .configuration = &lookup.shared.configuration, .reader = &lookup.reader, .sources = &.{lookup.source} }, arena.allocator());
        try testing.expectEqualStrings(expected, output.written());
    }
};

pub fn make_vpc(session: *fake.Session, cidr_block: []const u8, tags: []const ec2.Tag) ![]const u8 {
    const output = try session.call(ec2.CreateVpc{ .cidr_block = cidr_block, .tag_specifications = &.{.{ .resource_type = .vpc, .tags = tags }} });
    return support.lasting(session, output.vpc.vpc_id);
}

pub const network_tag = [_]ec2.Tag{.{ .key = "team", .value = "network" }};

test "a data source has the values of AWS in the second run" {
    var lookup: Lookup = try .start(preamble ++
        \\shared = aws.data.vpc(region = region, tags = {"team": "network"})
        \\subnet = aws.data.subnet(region = region, tags = {"castor:name": "web-a"})
        \\aws.subnet(name = "b", vpc = shared, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1a")
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16", &network_tag);
    _ = try make_vpc(session, "10.5.0.0/16", &.{.{ .key = "team", .value = "networks" }});
    const subnet_id = try support.make_subnet(session, vpc_id);
    try testing.expectEqual(4, lookup.shared.configuration.resources.unchecked.items.len);

    try lookup.read_and_run();
    const resources = &lookup.shared.configuration.resources;
    const sources = resources.providers.aws.data_sources.items;
    // castor never reads the other subnets of the VPC.
    try testing.expectEqual(1, resources.unchecked.items.len);
    try testing.expectEqual(.not_read, resources.unchecked.items[0].reason);
    try testing.expectEqual(3, sources.len);
    try testing.expectEqualStrings(vpc_id, sources[0].answer.?.id);
    try testing.expectEqualStrings("10.0.0.0/16", sources[0].known.vpc.cidr_block.?);
    try testing.expectEqualStrings(subnet_id, sources[1].known.subnet.name);
    try testing.expectEqualStrings("us-east-1a", sources[1].known.subnet.availability_zone.?);
    // The VPC of the subnet is the first data source, so a check finds one VPC and not two.
    try testing.expectEqual(resources.entries.items[0].resource.@"aws.subnet".vpc, sources[1].known.subnet.vpc);
}

test "the second run finds a mistake that needs the read" {
    var lookup: Lookup = try .start(preamble ++
        \\shared = aws.data.vpc(region = region, tags = {"team": "network"})
        \\aws.subnet(name = "b", vpc = shared, cidr_block = "10.9.1.0/24", availability_zone = "us-east-1a")
    );
    defer lookup.end();
    _ = try make_vpc(lookup.shared.client.virginia, "10.0.0.0/16", &network_tag);
    try testing.expectError(error.Failed, lookup.read_and_run());
    try testing.expectEqualStrings("aws.subnet: for parameter cidr_block: 10.9.1.0/24 is outside 10.0.0.0/16, the block of the VPC vpc-00000000000000001", lookup.shared.configuration.evaluator.failure.message());
}

test "a security group in another VPC than the subnet" {
    var lookup: Lookup = try .start(preamble ++
        \\near = aws.data.subnet(region = region, tags = {"castor:name": "web-a"})
        \\far = aws.data.security_group(region = region, tags = {"castor:name": "far"})
        \\aws.instance(name = "b", subnet = near, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [far])
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try support.make_subnet(session, try make_vpc(session, "10.0.0.0/16", &network_tag));
    _ = try make_group(session, try make_vpc(session, "10.1.0.0/16", &named("far")), "far", "Far", &named("far"));
    // AWS takes the group when somebody associated it with the VPC, which castor does not read.
    try lookup.read_and_run();
    const unchecked = lookup.shared.configuration.resources.unchecked.items;
    try testing.expectEqual(1, unchecked.len);
    try testing.expectEqualStrings("security_group_vpc_association", unchecked[0].needs);
    try testing.expectEqual(.not_read, unchecked[0].reason);
}

test "a file takes the same path in both runs" {
    var lookup: Lookup = try .start(preamble ++
        \\a = aws.data.vpc(region = region, tags = {"team": "network"})
        \\b = aws.data.vpc(region = region, tags = {"stage": "live"})
        \\def look() -> None:
        \\    if a == b:
        \\        aws.data.vpc(region = ireland, tags = {"team": "other"})
        \\look()
        \\near = aws.data.subnet(region = region, tags = {"castor:name": "web-a"}, vpc = b)
        \\aws.subnet(name = "b", vpc = a, cidr_block = "10.0.0.0/20", availability_zone = "us-east-1a")
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    const tags = network_tag ++ [_]ec2.Tag{.{ .key = "stage", .value = "live" }};
    _ = try support.make_subnet(session, try make_vpc(session, "10.0.0.0/16", &tags));
    try lookup.read();
    // `a` and `b` are one VPC for the checks.
    try lookup.expect_mistake("aws.subnet: for parameter cidr_block: 10.0.0.0/20 overlaps 10.0.0.0/24, the block of the subnet subnet-00000000000000002");
}

test "a subnet of a declared VPC" {
    var lookup: Lookup = try .start(preamble ++
        \\web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\near = aws.data.subnet(region = region, tags = {"tier": "private"})
        \\group = aws.security_group(name = "web", vpc = web, description = "web", ingress = [], egress = [])
        \\aws.instance(name = "b", subnet = near, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try session.call(ec2.CreateSubnet{
        .vpc_id = try support.make_vpc(session, "10.0.0.0/16"),
        .cidr_block = "10.0.0.0/24",
        .availability_zone = "us-east-1a",
        .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &.{.{ .key = "tier", .value = "private" }} }},
    });
    try lookup.read_and_run();
    try testing.expectEqual(0, lookup.shared.configuration.resources.unchecked.items.len);
}

test "a data source finds its VPC in a later call" {
    var lookup: Lookup = try .start(preamble ++
        \\near = aws.data.subnet(region = region, tags = {"tier": "public"})
        \\web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = aws.internet_gateway(name = "web", region = region))
        \\aws.nat_gateway(name = "web", subnet = near, eip = aws.eip(name = "web", region = region))
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try session.call(ec2.CreateSubnet{
        .vpc_id = try support.make_vpc(session, "10.0.0.0/16"),
        .cidr_block = "10.0.0.0/24",
        .availability_zone = "us-east-1a",
        .tag_specifications = &.{.{ .resource_type = .subnet, .tags = &.{.{ .key = "tier", .value = "public" }} }},
    });
    try lookup.read_and_run();
    try testing.expectEqual(0, lookup.shared.configuration.resources.unchecked.items.len);
}

test "only the owner of a shared VPC can add a subnet" {
    var lookup: Lookup = try .start(preamble ++
        \\shared = aws.data.vpc(region = region, tags = {"team": "network"})
        \\aws.security_group(name = "web", vpc = shared, description = "web", ingress = [], egress = [])
        \\aws.subnet(name = "b", vpc = shared, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1a")
    );
    defer lookup.end();
    _ = try make_vpc(lookup.shared.client.virginia, "10.0.0.0/16", &network_tag);
    try lookup.read();
    lookup.reader.answers.items[0].owner_id = "444455556666";
    try lookup.expect_mistake("aws.subnet: for parameter vpc: the account 444455556666 shares the VPC vpc-00000000000000001 with 111122223333, and only its owner can add this resource");
}

const blocks_source = preamble ++
    \\shared = aws.data.vpc(region = region, tags = {"team": "network"})
    \\aws.subnet(name = "b", vpc = shared, cidr_block = "10.8.1.0/24", availability_zone = "us-east-1a", ipv6_cidr_block_index = 1)
;
const second_block = "<item><associationId>vpc-cidr-assoc-2</associationId><cidrBlock>10.8.0.0/16</cidrBlock><cidrBlockState><state>associated</state></cidrBlockState></item>";

/// The XML of an IPv6 block of a VPC.
fn ipv6_item(comptime block: []const u8) []const u8 {
    return "<item><associationId>vpc-cidr-assoc-3</associationId><ipv6CidrBlock>" ++ block ++ "</ipv6CidrBlock><ipv6CidrBlockState><state>associated</state></ipv6CidrBlockState></item>";
}

/// Reads a VPC with a second IPv4 block and these IPv6 blocks.
fn start_blocks(ipv6_items: []const u8) !Lookup {
    var lookup: Lookup = try .start(blocks_source);
    errdefer lookup.end();
    const session = lookup.shared.client.virginia;
    const vpc = session.service.find(try make_vpc(session, "10.0.0.0/16", &network_tag)).?;
    vpc.ipv4_associations = .from(second_block);
    vpc.ipv6_associations = .from(ipv6_items);
    try lookup.read();
    return lookup;
}

test "a subnet in the second IPv4 block and in the IPv6 block of a VPC" {
    var lookup = try start_blocks(ipv6_item("2001:db8:1234:1a00::/56"));
    defer lookup.end();
    try testing.expectEqual(2, lookup.reader.answers.items[0].cidr_blocks.len);
    try lookup.run_again();
}

test "an index needs exactly one IPv6 block with 256 subnets" {
    var none = try start_blocks("");
    defer none.end();
    try none.expect_mistake("aws.subnet: for parameter ipv6_cidr_block_index: the VPC vpc-00000000000000001 has no IPv6 block");
    var small = try start_blocks(ipv6_item("2001:db8:1234:1a00::/60"));
    defer small.end();
    try small.expect_mistake("aws.subnet: for parameter ipv6_cidr_block_index: castor needs exactly one IPv6 block of the size /56 in the VPC vpc-00000000000000001");
}

const zone_source = preamble ++
    \\shared = aws.data.vpc(region = region, tags = {"team": "network"})
    \\same = aws.data.vpc(region = region, tags = {"stage": "live"})
    \\aws.route53_hosted_zone(name = "a.internal", account = production, vpcs = [shared])
    \\aws.route53_hosted_zone(name = "b.internal", account = production, vpcs = [same])
;

fn start_zones(has_hostnames: bool) !Lookup {
    var lookup: Lookup = try .start(zone_source);
    errdefer lookup.end();
    const session = lookup.shared.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16", &(network_tag ++ [_]ec2.Tag{.{ .key = "stage", .value = "live" }}));
    try session.call(ec2.ModifyVpcAttribute{ .vpc_id = vpc_id, .attribute = .{ .enable_dns_hostnames = .{ .value = has_hostnames } } });
    return lookup;
}

test "a private zone needs the attributes for DNS of its VPC" {
    var right = try start_zones(true);
    defer right.end();
    try right.read_and_run();
    try testing.expectEqual(0, right.shared.configuration.resources.unchecked.items.len);

    var wrong = try start_zones(false);
    defer wrong.end();
    try wrong.read();
    try wrong.expect_mistake("aws.route53_hosted_zone: for parameter vpcs[0]: the VPC vpc-00000000000000001 needs enable_dns_support = True and enable_dns_hostnames = True for a private zone");
}

test "a missing permission for the attributes for DNS" {
    var lookup = try start_zones(true);
    defer lookup.end();
    var client: RefusingClient = .{ .session = lookup.shared.client.virginia, .allowed = 2 };
    try lookup.reader.read(&lookup.shared.configuration.resources, &client);
    try testing.expectEqualDeep(&[_]Problem{
        .{ .data_source = 0, .reason = .{ .no_permission = "ec2:DescribeVpcAttribute" } },
        .{ .data_source = 1, .reason = .{ .no_permission = "ec2:DescribeVpcAttribute" } },
    }, lookup.reader.problems.items);
}

/// Answers as AWS does when it shows no VPC.
const BlindClient = struct {
    session: *fake.Session,

    pub fn call(client: *BlindClient, _: anytype, _: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        if (@TypeOf(operation) == ec2.DescribeVpcs) return .{};
        return client.session.call_into(operation, answer);
    }
};

test "AWS does not show the VPC of a subnet" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.data.subnet(region = region, tags = {"castor:name": "web-a"})
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try support.make_subnet(session, try make_vpc(session, "10.0.0.0/16", &network_tag));
    var client: BlindClient = .{ .session = session };
    try lookup.reader.read(&lookup.shared.configuration.resources, &client);
    try testing.expectEqualDeep(&[_]Problem{.{ .data_source = 0, .reason = .{ .no_vpc = "vpc-00000000000000001" } }}, lookup.reader.problems.items);
}

test "a subnet in another VPC than the file says" {
    var lookup: Lookup = try .start(preamble ++
        \\far = aws.data.vpc(region = region, tags = {"team": "other"})
        \\aws.data.subnet(region = region, tags = {"castor:name": "web-a"}, vpc = far)
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try support.make_subnet(session, try make_vpc(session, "10.0.0.0/16", &network_tag));
    _ = try make_vpc(session, "10.1.0.0/16", &.{.{ .key = "team", .value = "other" }});
    try lookup.expect_problems(
        \\5:73 other_value: aws.data.subnet: for parameter vpc: the subnet subnet-00000000000000002 has vpc-00000000000000001, and not vpc-00000000000000003
        \\    Correct the value, or leave out vpc. castor reads it
        \\
    );
}

test "castor compares a resource in a VPC that it only reads" {
    var lookup: Lookup = try .start(preamble ++
        \\shared = aws.data.vpc(region = region, tags = {"team": "network"})
        \\aws.subnet(name = "web-a", vpc = shared, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try support.make_subnet(session, try make_vpc(session, "10.0.0.0/16", &network_tag));
    try testing.expectError(error.DataSourcesNotRead, lookup.shared.compare());
    try lookup.read_and_run();
    try lookup.shared.compare();
    try testing.expectEqual(.found, std.meta.activeTag(lookup.shared.states()[0]));
    try testing.expectEqual(0, lookup.shared.differences(0).len);
    try testing.expectEqual(0, lookup.shared.comparison.undeclared.items.len);
}

test "each problem has the place of its value" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.data.vpc(region = region, id = "vpc-0123456789abcdef0")
        \\aws.data.vpc(region = region, tags = {"team": "network"})
        \\aws.data.subnet(region = region, tags = {"castor:name": "web-a"}, availability_zone = "us-east-1b")
        \\aws.data.vpc(region = ireland, tags = {"team": "network", "stage": "live"})
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    const vpc_id = try make_vpc(session, "10.0.0.0/16", &network_tag);
    _ = try make_vpc(session, "10.1.0.0/16", &network_tag);
    _ = try support.make_subnet(session, vpc_id);
    try lookup.expect_problems(
        \\4:36 no_match: aws.data.vpc: for parameter id: no VPC has the ID vpc-0123456789abcdef0
        \\    castor asked for it in us-east-1, in the account 111122223333. Another region or account can have it
        \\5:38 several_matches: aws.data.vpc: for parameter tags: 2 VPCs have this tag
        \\    Add a tag, or give the id of one of them: vpc-00000000000000001, vpc-00000000000000002
        \\6:87 other_value: aws.data.subnet: for parameter availability_zone: the subnet subnet-00000000000000003 has us-east-1a, and not us-east-1b
        \\    Correct the value, or leave out availability_zone. castor reads it
        \\7:39 no_match: aws.data.vpc: for parameter tags: no VPC has these tags
        \\    castor asked for it in eu-west-1, in the account 111122223333. Another region or account can have it. For a resource that another account shares, give id, because AWS does not show its tags
        \\
    );
}

test "a file cannot both declare a resource and only read it" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\aws.data.vpc(region = region, tags = {"team": "web"})
    );
    defer lookup.end();
    _ = try support.make_vpc(lookup.shared.client.virginia, "10.0.0.0/16");
    try lookup.expect_problems(
        \\5:38 declared: aws.data.vpc: for parameter tags: the VPC vpc-00000000000000001 is aws.vpc "web", which the files declare
        \\    Use the result of that call, and remove this data source
        \\
    );
}

test "a file can read a resource of another project with the name of a declared one" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\aws.data.vpc(region = region, tags = {"team": "web"})
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    try testing.expect(session.service.find(vpc_id).?.set_tag("castor:project", "blog"));
    try lookup.read_and_run();
}

test "a problem as JSON" {
    var lookup: Lookup = try .start(preamble ++
        \\def find() -> None:
        \\    aws.data.vpc(region = region, tags = {"team": "network"})
        \\
        \\find()
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    for (0..2) |_| _ = try make_vpc(session, "10.0.0.0/16", &network_tag);
    try lookup.expect_lines(
        \\{"type":"error","kind":"lookup","message":"aws.data.vpc: for parameter tags: 2 VPCs have this tag","file":"a.star","line":5,"column":42,"headline":"2 VPCs have this tag","function":"aws.data.vpc","parameter":"tags","help":"Add a tag, or give the id of one of them: vpc-00000000000000001, vpc-00000000000000002","reason":"several_matches","matches":["vpc-00000000000000001","vpc-00000000000000002"],"calls":[{"function":"find","file":"a.star","line":5,"column":17},{"function":"<toplevel>","file":"a.star","line":7,"column":5}]}
        \\
    );
}

/// Refuses each request as EC2 does without the permission for it, or lets the ones before `allowed` through.
pub const RefusingClient = struct {
    session: *fake.Session,
    allowed: usize,
    code: []const u8 = "UnauthorizedOperation",
    service_error: struct { code: []const u8 } = .{ .code = "" },

    pub fn call(client: *RefusingClient, _: anytype, _: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        if (client.allowed == 0) {
            client.service_error = .{ .code = client.code };
            return error.ServiceError;
        }
        client.allowed -= 1;
        return client.session.call_into(operation, answer);
    }
};

test "a missing permission is a problem of the calls that need it" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.data.vpc(region = region, tags = {"team": "network"})
        \\aws.data.subnet(region = region, tags = {"castor:name": "web-a"})
    );
    defer lookup.end();
    var client: RefusingClient = .{ .session = lookup.shared.client.virginia, .allowed = 1 };
    try lookup.reader.read(&lookup.shared.configuration.resources, &client);
    try testing.expectEqualDeep(&[_]Problem{
        .{ .data_source = 0, .reason = .no_match },
        .{ .data_source = 1, .reason = .{ .no_permission = "ec2:DescribeSubnets" } },
    }, lookup.reader.problems.items);
}

test "a subnet has the problem of its VPC, which no file names" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.data.subnet(region = region, tags = {"castor:name": "web-a"})
    );
    defer lookup.end();
    const session = lookup.shared.client.virginia;
    _ = try support.make_subnet(session, try make_vpc(session, "10.0.0.0/16", &network_tag));
    var client: RefusingClient = .{ .session = session, .allowed = 1 };
    try lookup.reader.read(&lookup.shared.configuration.resources, &client);
    try testing.expectEqualDeep(&[_]Problem{.{ .data_source = 0, .reason = .{ .no_permission = "ec2:DescribeVpcs" } }}, lookup.reader.problems.items);
}

test "another error of AWS stops the read" {
    var lookup: Lookup = try .start(preamble ++
        \\aws.data.vpc(region = region, tags = {"team": "network"})
    );
    defer lookup.end();
    var client: RefusingClient = .{ .session = lookup.shared.client.virginia, .allowed = 0, .code = "RequestLimitExceeded" };
    try testing.expectError(error.ServiceError, lookup.reader.read(&lookup.shared.configuration.resources, &client));
}

test "a second run with other data sources is a mistake, because a file of an image changed" {
    const expected = ": a file of an image changed while castor ran, and the files now use other data sources";
    var lookup: Lookup = try .start(preamble ++ "aws.data.vpc(region = region, tags = {'team': 'network'})");
    defer lookup.end();
    _ = try make_vpc(lookup.shared.client.virginia, "10.0.0.0/16", &network_tag);
    try lookup.read();
    lookup.source = preamble ++ "aws.data.vpc(region = ireland, tags = {'team': 'network'})";
    try lookup.expect_mistake("aws.data.vpc" ++ expected);
    lookup.source = preamble ++ "aws.data.subnet(region = region, id = 'subnet-0a1b2c3d4e5f60718')";
    try lookup.expect_mistake("aws.data.subnet" ++ expected);
    lookup.source = preamble ++ "[aws.data.vpc(region = region, tags = {'team': 'network'}) for _ in range(2)]";
    try lookup.expect_mistake("aws.data.vpc" ++ expected);
}
