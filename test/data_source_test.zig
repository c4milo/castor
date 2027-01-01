//! Data sources before castor has read them: the mistakes, and the checks that wait for the read.
const std = @import("std");
const castor = @import("castor");
const mistakes = @import("mistake_support.zig");

const expect_failures = mistakes.expect_failures;
const testing = std.testing;

const shared =
    \\shared = aws.data.vpc(region = virginia, id = "vpc-0123456789abcdef0")
    \\
;

const near =
    \\near = aws.data.subnet(region = virginia, id = "subnet-0123456789abcdef0")
    \\
;

/// The subnet of the preamble can overlap each subnet that castor has not read.
const subnet_waits = "cidr_block cidr_block after_read\n";

/// Runs the source, and compares the checks that castor did not do with `expected`: the parameter, what it needs, and why.
fn expect_unchecked(source: []const u8, expected: []const u8) !void {
    const gpa = testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(gpa, u8, &.{ mistakes.preamble, source });
    defer gpa.free(whole);
    configuration.run("a.star", whole) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
    var found: std.Io.Writer.Allocating = .init(gpa);
    defer found.deinit();
    for (configuration.resources.unchecked.items) |unchecked| try found.writer.print("{s} {s} {t}\n", .{ unchecked.parameter, unchecked.needs, unchecked.reason });
    try testing.expectEqualStrings(expected, found.written());
}

test "a call needs exactly one selector" {
    try expect_failures(&.{
        .{ "aws.data.vpc(region = virginia)", "aws.data.vpc: the call needs exactly one of id and tags" },
        .{ "aws.data.vpc(region = virginia, tags = {})", "aws.data.vpc: the call needs exactly one of id and tags" },
        .{ "aws.data.subnet(region = virginia, id = 'subnet-0123456789abcdef0', tags = {'a': 'b'})", "aws.data.subnet: the call needs exactly one of id and tags" },
        .{ "aws.data.vpc(region = virginia, id = 'subnet-0123456789abcdef0')", "aws.data.vpc: for parameter id: \"subnet-0123456789abcdef0\" is not an ID such as vpc-0123456789abcdef0" },
        .{ "aws.data.security_group(region = virginia, id = 'sg-XYZ')", "aws.data.security_group: for parameter id: \"sg-XYZ\" is not an ID such as sg-0123456789abcdef0" },
    });
}

test "a tag that selects can be one of castor's own" {
    try mistakes.expect_success("aws.data.vpc(region = virginia, tags = {'castor:name': 'network'})");
    try mistakes.expect_success("aws.data.vpc(region = virginia, tags = {'aws:cloudformation:stack-name': 'network'})");
}

test "the values that a file says about a data source" {
    try expect_failures(&.{
        .{ "aws.data.vpc(region = virginia, id = 'vpc-0123456789abcdef0', cidr_block = '10.0.0.0/8')", "aws.data.vpc: for parameter cidr_block: 10.0.0.0/8 is not between /16 and /28" },
        .{ "aws.data.subnet(region = virginia, id = 'subnet-0123456789abcdef0', availability_zone = 'eu-west-1a')", "aws.data.subnet: for parameter availability_zone: \"eu-west-1a\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.data.subnet(region = virginia, id = 'subnet-0123456789abcdef0', vpc = vpc)", "aws.data.subnet: for parameter vpc: the files declare the VPC a, and vpc takes only the result of aws.data.vpc. Leave out vpc, and castor reads it" },
        .{ shared ++ "aws.data.security_group(region = ireland, id = 'sg-0123456789abcdef0', vpc = shared)", "aws.data.security_group: for parameter vpc: the VPC vpc-0123456789abcdef0 is in us-east-1 of the account production, and the call is for eu-west-1 of the account production" },
    });
}

test "castor only reads a data source" {
    try expect_failures(&.{
        .{ shared ++ "aws.vpc_cidr_block(vpc = shared, cidr_block = '10.1.0.0/16')", "aws.vpc_cidr_block: for parameter vpc: castor only reads the VPC vpc-0123456789abcdef0, and this call would change it" },
        .{ shared ++ "aws.vpc_gateway_attachment(vpc = shared, internet_gateway = gateway)", "aws.vpc_gateway_attachment: for parameter vpc: castor only reads the VPC vpc-0123456789abcdef0, and this call would change it" },
        .{ near ++ "aws.subnet_route_table_association(subnet = near, route_table = routes)", "aws.subnet_route_table_association: for parameter subnet: castor only reads the subnet subnet-0123456789abcdef0, and this call would change it" },
        .{ near ++ "aws.subnet_network_acl_association(subnet = near, network_acl = aws.network_acl(name = 'a', vpc = vpc))", "aws.subnet_network_acl_association: for parameter subnet: castor only reads the subnet subnet-0123456789abcdef0, and this call would change it" },
        .{ shared ++ "options = aws.dhcp_options(name = 'a', region = virginia, domain_name_servers = ['AmazonProvidedDNS'])\naws.vpc_dhcp_options_association(vpc = shared, dhcp_options = options)", "aws.vpc_dhcp_options_association: for parameter vpc: castor only reads the VPC vpc-0123456789abcdef0, and this call would change it" },
    });
}

test "a subnet waits for the block of its VPC" {
    try expect_unchecked(shared ++ "aws.subnet(name = 'b', vpc = shared, cidr_block = '10.9.0.0/24', availability_zone = 'us-east-1a')", "cidr_block cidr_block after_read\ncidr_block subnet not_read\nvpc owner after_read\n");
}

test "a block that the file says is enough for a subnet inside it" {
    const stated = "stated = aws.data.vpc(region = virginia, id = 'vpc-0123456789abcdef0', cidr_block = '10.8.0.0/16')\n";
    try expect_unchecked(stated ++ "aws.subnet(name = 'b', vpc = stated, cidr_block = '10.8.0.0/24', availability_zone = 'us-east-1a')", "cidr_block subnet not_read\nvpc owner after_read\n");
    // The VPC can have more blocks than the first one.
    try expect_unchecked(stated ++ "aws.subnet(name = 'b', vpc = stated, cidr_block = '10.9.0.0/24', availability_zone = 'us-east-1a')", "cidr_block cidr_block after_read\ncidr_block subnet not_read\nvpc owner after_read\n");
}

test "a subnet cannot overlap one that castor only reads, in each order" {
    const read = "aws.data.subnet(region = virginia, id = 'subnet-0123456789abcdef0', vpc = shared, cidr_block = '10.8.0.0/24')\n";
    const declared = "aws.subnet(name = 'b', vpc = shared, cidr_block = '10.8.0.0/20', availability_zone = 'us-east-1a')\n";
    try expect_failures(&.{
        .{ shared ++ read ++ declared, "aws.subnet: for parameter cidr_block: 10.8.0.0/20 overlaps 10.8.0.0/24, the block of the subnet subnet-0123456789abcdef0" },
        .{ shared ++ declared ++ read, "aws.data.subnet: 10.8.0.0/24, the block of the subnet subnet-0123456789abcdef0, overlaps 10.8.0.0/20, the block of the aws.subnet b" },
    });
}

test "two data sources with one ID are one resource for a check, and two for the file" {
    const same = "same = aws.data.security_group(region = virginia, id = 'sg-0123456789abcdef0')\nother = aws.data.security_group(region = virginia, id = 'sg-0123456789abcdef0')\n";
    try expect_failures(&.{
        .{ near ++ same ++ "aws.instance(name = 'b', subnet = near, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [same, other])", "aws.instance: for parameter security_groups[1]: the list has it already" },
        .{ same ++ "def look() -> None:\n    if same == other:\n        fail('one')\n    else:\n        fail('two')\nlook()", "fail: two" },
    });
}

test "one ID in two regions is one VPC in each" {
    // An account that shares a VPC and one that uses it have the same ID too.
    try expect_unchecked(shared ++
        \\far = aws.data.vpc(region = ireland, id = "vpc-0123456789abcdef0")
        \\aws.subnet(name = "b", vpc = far, cidr_block = "10.9.0.0/24", availability_zone = "eu-west-1a")
    , "cidr_block cidr_block after_read\ncidr_block subnet not_read\nvpc owner after_read\n");
}

test "two parts of VPCs that castor does not know yet" {
    // One VPC has one ID, so castor needs no read for the same data source.
    try expect_unchecked(shared ++
        \\office = aws.data.security_group(region = virginia, id = "sg-0123456789abcdef0", vpc = shared)
        \\aws.security_group(name = "c", vpc = shared, description = "c", ingress = [Ingress(from_port = 443, to_port = 443, source_security_group = office)], egress = [])
    , "");
    try expect_unchecked(
        \\near = aws.data.subnet(region = virginia, id = "subnet-0123456789abcdef0")
        \\aws.instance(name = "b", subnet = near, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    , subnet_waits ++ "security_groups vpc after_read\n");
}

test "a launch template can have a group of another VPC that castor only reads" {
    const far = shared ++ "far = aws.data.security_group(region = virginia, id = 'sg-0123456789abcdef0', vpc = shared)\n";
    const other_near = "away = aws.data.vpc(region = virginia, id = 'vpc-0aaaaaaaaaaaaaaa0')\nnear = aws.data.subnet(region = virginia, id = 'subnet-0123456789abcdef0', vpc = away)\n";
    const template = "template = aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [";
    const scale = "aws.auto_scaling_group(name = 'a', launch_template = template, subnets = [near], min_size = 1, max_size = 1)";
    const waiting = "security_groups security_group_vpc_association not_read\n";
    const own = "own = aws.vpc(name = 'own', region = virginia, cidr_block = '10.7.0.0/16')\nweb = aws.security_group(name = 'web', vpc = own, description = 'web', ingress = [], egress = [])\n";
    // castor needs the tag of the VPC to know that it is not the declared one.
    try expect_unchecked(far ++ own ++ template ++ "far, web])", "security_groups tags after_read\n");
    try expect_unchecked(far ++ own ++ template ++ "web, far])", "security_groups tags after_read\n");
    try expect_unchecked(far ++ other_near ++ template ++ "far])\n" ++ scale, subnet_waits ++ "launch_template security_group_vpc_association not_read\n");
    const second = "away = aws.data.vpc(region = virginia, id = 'vpc-0aaaaaaaaaaaaaaa0')\nfar_too = aws.data.security_group(region = virginia, id = 'sg-0aaaaaaaaaaaaaaa0', vpc = away)\n";
    try expect_unchecked(far ++ second ++ template ++ "far, far_too])", waiting);
}

test "the groups and the subnets of a launch template are in its region" {
    const near_group = shared ++ "near_group = aws.data.security_group(region = virginia, id = 'sg-0123456789abcdef0', vpc = shared)\n";
    const abroad = "abroad = aws.data.vpc(region = ireland, id = 'vpc-0aaaaaaaaaaaaaaa0')\n";
    const far_group = abroad ++ "far = aws.security_group(name = 'far', vpc = abroad, description = 'a', ingress = [], egress = [])\n";
    const template = "template = aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [";
    const read = "far = aws.data.subnet(region = ireland, id = 'subnet-0123456789abcdef0', vpc = abroad)\n";
    const declared = "far = aws.subnet(name = 'far', vpc = abroad, cidr_block = '10.9.0.0/24', availability_zone = 'eu-west-1a')\n";
    const scale = "near_group])\naws.auto_scaling_group(name = 'a', launch_template = template, subnets = [far], min_size = 1, max_size = 1)";
    try expect_failures(&.{
        .{ near_group ++ far_group ++ template ++ "near_group, far])", "aws.launch_template: for parameter security_groups[1]: far is in another account or region" },
        .{ near_group ++ far_group ++ template ++ "far, near_group])", "aws.launch_template: for parameter security_groups[0]: far is in another account or region" },
        .{ near_group ++ abroad ++ read ++ template ++ scale, "aws.auto_scaling_group: for parameter subnets[0]: subnet-0123456789abcdef0 is in eu-west-1, and not in us-east-1" },
        .{ near_group ++ abroad ++ declared ++ template ++ scale, "aws.auto_scaling_group: for parameter subnets[0]: far is in eu-west-1, and not in us-east-1" },
    });
}

test "an auto scaling group can use a subnet that another account shares" {
    try expect_unchecked(shared ++
        \\owner = aws.account(name = "owner", id = "444455556666")
        \\theirs = aws.data.vpc(region = aws.region(account = owner, name = "us-east-1"), id = "vpc-0123456789abcdef0")
        \\private = aws.subnet(name = "private", vpc = theirs, cidr_block = "10.9.0.0/24", availability_zone = "us-east-1a")
        \\web = aws.security_group(name = "web", vpc = shared, description = "web", ingress = [], egress = [])
        \\template = aws.launch_template(name = "web", region = virginia, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [web])
        \\aws.auto_scaling_group(name = "a", launch_template = template, subnets = [private], min_size = 1, max_size = 1)
    , "cidr_block cidr_block after_read\ncidr_block subnet not_read\nvpc owner after_read\n");
}

test "a subnet does not wait for one of another region" {
    const far = "aws.data.subnet(region = ireland, tags = {'tier': 'a'})\n";
    const declared = "aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1a')\n";
    try expect_unchecked(far ++ declared ++ far, "");
}

test "a database cannot have a group of another VPC" {
    const far = shared ++ "far = aws.data.security_group(region = virginia, id = 'sg-0123456789abcdef0', vpc = shared)\n";
    const away = "away = aws.data.vpc(region = virginia, id = 'vpc-0aaaaaaaaaaaaaaa0')\n" ++
        "nears = [aws.data.subnet(region = virginia, id = 'subnet-0123456789abcdef' + zone, vpc = away, availability_zone = 'us-east-1' + zone) for zone in ['a', 'b']]\n" ++
        "subnets = aws.db_subnet_group(name = 'a', description = 'a', subnets = nears)\n";
    try expect_failures(&.{.{ far ++ away ++ "aws.db_instance(name = 'x', engine = 'mysql', engine_version = '8.4.4', db_instance_class = 'db.m7g.large', allocated_storage = 20, db_subnet_group = subnets, vpc_security_groups = [far], master_username = 'owner')", "aws.db_instance: for parameter vpc_security_groups[0]: sg-0123456789abcdef0 is in the VPC vpc-0123456789abcdef0, and not in vpc-0aaaaaaaaaaaaaaa0" }});
}

test "a subnet waits for the block or the VPC of one that castor only reads" {
    const declared = "aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1a')\n";
    const unknown_vpc = "aws.data.subnet(region = virginia, tags = {'tier': 'a'}, cidr_block = '10.0.1.0/24')\n";
    try expect_unchecked(unknown_vpc ++ declared, "cidr_block vpc after_read\n");
    try expect_unchecked(declared ++ unknown_vpc, "cidr_block vpc after_read\n");
    const unknown_block = "aws.data.subnet(region = virginia, tags = {'tier': 'b'})\n";
    // The file has one more subnet, which castor compares too.
    try expect_unchecked(declared ++ unknown_block ++ unknown_block, "cidr_block cidr_block after_read\ncidr_block cidr_block after_read\n");
}

test "an address in a subnet that castor only reads" {
    try expect_unchecked(shared ++
        \\given = aws.data.subnet(region = virginia, id = "subnet-0123456789abcdef0", vpc = shared, cidr_block = "10.8.0.0/24")
        \\inside = aws.data.security_group(region = virginia, id = "sg-0123456789abcdef0", vpc = shared)
        \\aws.network_interface(name = "a", subnet = given, security_groups = [inside], private_ip_address = "10.8.0.9")
    , "private_ip_address network_interface not_read\n");
}

test "each resource that only the owner of a VPC can make waits for the owner" {
    const cases = [_][2][]const u8{
        .{ "aws.route_table(name = 'c', vpc = shared)", "vpc owner after_read\n" },
        .{ "aws.network_acl(name = 'c', vpc = shared)", "vpc owner after_read\n" },
        .{ "aws.egress_only_internet_gateway(name = 'c', vpc = shared)", "vpc owner after_read\n" },
        .{ "aws.flow_log(name = 'c', vpc = shared, traffic_type = 'ALL', log_group_name = 'a', deliver_logs_permission = role)", "vpc owner after_read\n" },
        .{ "aws.flow_log(name = 'c', subnet = near, traffic_type = 'ALL', log_group_name = 'a', deliver_logs_permission = role)", "subnet owner after_read\n" },
        .{ "aws.nat_gateway(name = 'c', subnet = near, eip = aws.eip(name = 'c', region = virginia))", "subnet internet_gateway not_read\neip availability_zone after_read\nsubnet owner after_read\n" },
        .{ "aws.route53_hosted_zone(name = 'a.internal', account = production, vpcs = [shared])", "vpcs enable_dns_support after_read\nvpcs enable_dns_hostnames after_read\nvpcs owner after_read\n" },
        .{ "aws.vpc_peering_connection(name = 'c', vpc = vpc, peer_vpc = shared)", "peer_vpc cidr_block after_read\npeer_vpc owner after_read\n" },
        .{ "aws.vpc_endpoint(name = 'c', vpc = shared, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [aws.route_table(name = 'c', vpc = shared)])", "vpc owner after_read\nvpc owner after_read\n" },
        .{ "aws.transit_gateway_attachment(name = 'c', vpc = shared, transit_gateway = aws.transit_gateway(name = 'c', region = virginia), subnets = [near])", "subnets vpc after_read\nsubnets availability_zone after_read\nvpc owner after_read\n" },
    };
    inline for (cases) |case| try expect_unchecked(shared ++ near ++ case[0], subnet_waits ++ case[1]);
}
