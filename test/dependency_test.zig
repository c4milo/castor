//! What each resource waits for: the resources that its arguments name, and those that only a check finds.
const std = @import("std");
const castor = @import("castor");
const expect_failure = @import("mistake_support.zig").expect_failure;

const testing = std.testing;

const preamble =
    \\production = aws.account(name = "production", id = "222222222222")
    \\virginia = aws.region(account = production, name = "us-east-1")
    \\vpc = aws.vpc(name = "a", region = virginia, cidr_block = "10.0.0.0/16", enable_dns_hostnames = True)
    \\subnet = aws.subnet(name = "a", vpc = vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws.internet_gateway(name = "a", region = virginia)
    \\routes = aws.route_table(name = "a", vpc = vpc)
    \\group = aws.security_group(name = "a", vpc = vpc, description = "a", ingress = [], egress = [])
    \\address = aws.eip(name = "a", region = virginia)
    \\def instance(subnet: Subnet) -> Instance:
    \\    return aws.instance(name = "a", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    \\
;

const attachment = "aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)\n";

/// Runs the source after the preamble, and compares the functions of what the last resource waits for, in their order.
fn expect_dependencies(source: []const u8, expected: []const []const u8) !void {
    const gpa = testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(gpa, u8, &.{ preamble, source });
    defer gpa.free(whole);
    configuration.run("a.star", whole) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
    const entries = configuration.resources.entries.items;
    var functions: std.ArrayList([]const u8) = .empty;
    defer functions.deinit(gpa);
    for (entries[entries.len - 1].dependencies) |index| try functions.append(gpa, @tagName(entries[index].resource));
    errdefer std.debug.print("for: {s}\n", .{source});
    try testing.expectEqualDeep(expected, functions.items);
}

test "a resource waits for those that its arguments name" {
    try expect_dependencies("aws.vpc(name = 'b', region = virginia, cidr_block = '10.1.0.0/16')", &.{});
    try expect_dependencies("aws.route_table(name = 'b', vpc = vpc)", &.{"aws.vpc"});
    // Two rules name one group, and the rules are records in a list.
    try expect_dependencies("aws.security_group(name = 'b', vpc = vpc, description = 'b', ingress = [Ingress(from_port = port, to_port = port, source_security_group = group) for port in [80, 443]], egress = [])", &.{ "aws.vpc", "aws.security_group" });
    // The policies of a role are lists of records in a dict, and a principal is a record in one of these.
    try expect_dependencies(
        \\trust = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")]
        \\first = aws.iam_role(name = "a", account = production, assume_role_policy = trust)
        \\aws.iam_role(name = "b", account = production, assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principals = [Principal(role = first)])])
    , &.{"aws.iam_role"});
}

test "a public address waits for the internet gateway of the VPC" {
    try expect_dependencies(attachment ++ "aws.nat_gateway(name = 'a', subnet = subnet, eip = address)", &.{ "aws.subnet", "aws.eip", "aws.vpc_gateway_attachment" });
    try expect_dependencies(attachment ++ "aws.eip(name = 'b', region = virginia, instance = instance(subnet))", &.{ "aws.vpc_gateway_attachment", "aws.instance" });
    try expect_dependencies(attachment ++
        \\interface = aws.network_interface(name = "a", subnet = subnet, security_groups = [group])
        \\aws.eip_association(eip = address, network_interface = interface)
    , &.{ "aws.eip", "aws.vpc_gateway_attachment", "aws.network_interface" });
    try expect_dependencies(attachment ++
        \\other = aws.subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1b")
        \\aws.load_balancer(name = "a", type = "application", scheme = "internet-facing", subnet_mappings = [SubnetMapping(subnet = one) for one in [subnet, other]], security_groups = [group])
    , &.{ "aws.subnet", "aws.security_group", "aws.vpc_gateway_attachment", "aws.subnet" });
}

test "a route waits for the attachment of its gateway" {
    try expect_dependencies(attachment ++ "aws.route(route_table = routes, destination_cidr_block = '0.0.0.0/0', internet_gateway = gateway)", &.{ "aws.internet_gateway", "aws.route_table", "aws.vpc_gateway_attachment" });
    try expect_dependencies(
        \\side = aws.vpn_gateway(name = "a", region = virginia)
        \\aws.vpc_gateway_attachment(vpc = vpc, vpn_gateway = side)
        \\aws.route(route_table = routes, destination_cidr_block = "192.168.0.0/16", vpn_gateway = side)
    , &.{ "aws.route_table", "aws.vpn_gateway", "aws.vpc_gateway_attachment" });
    try expect_dependencies(
        \\hub = aws.transit_gateway(name = "a", region = virginia)
        \\aws.transit_gateway_attachment(name = "a", transit_gateway = hub, vpc = vpc, subnets = [subnet])
        \\aws.route(route_table = routes, destination_cidr_block = "192.168.0.0/16", transit_gateway = hub)
    , &.{ "aws.route_table", "aws.transit_gateway", "aws.transit_gateway_attachment" });
}

test "a route to a subnet waits for the subnet" {
    try expect_dependencies(
        \\firewall = aws.network_interface(name = "a", subnet = subnet, security_groups = [group], source_dest_check = False)
        \\aws.subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1a")
        \\aws.route(route_table = routes, destination_cidr_block = "10.0.1.0/24", network_interface = firewall)
    , &.{ "aws.route_table", "aws.network_interface", "aws.subnet" });
}

test "a route to a network interface waits for its attachment" {
    try expect_dependencies(
        \\firewall = aws.network_interface(name = "a", subnet = subnet, security_groups = [group], source_dest_check = False)
        \\aws.network_interface_attachment(network_interface = firewall, instance = instance(subnet), device_index = 1)
        \\aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", network_interface = firewall)
    , &.{ "aws.route_table", "aws.network_interface", "aws.network_interface_attachment" });
}

test "a subnet waits for the block of the VPC that it needs, and for no other" {
    const blocks =
        \\aws.vpc_cidr_block(vpc = vpc, cidr_block = "10.1.0.0/16")
        \\aws.vpc_cidr_block(vpc = vpc, amazon_provided_ipv6_cidr_block = True)
        \\
    ;
    try expect_dependencies(blocks ++ "aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1a')", &.{"aws.vpc"});
    try expect_dependencies(blocks ++ "aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a')", &.{ "aws.vpc", "aws.vpc_cidr_block" });
    try expect_dependencies(blocks ++ "aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a', ipv6_cidr_block_index = 1)", &.{ "aws.vpc", "aws.vpc_cidr_block", "aws.vpc_cidr_block" });
}

test "a block of a VPC, and a peering connection, wait for the earlier blocks" {
    const blocks =
        \\peer = aws.vpc(name = "b", region = virginia, cidr_block = "10.1.0.0/16")
        \\aws.vpc_cidr_block(vpc = vpc, cidr_block = "10.2.0.0/16")
        \\aws.vpc_cidr_block(vpc = peer, cidr_block = "10.3.0.0/16")
        \\
    ;
    try expect_dependencies(blocks ++ "aws.vpc_cidr_block(vpc = vpc, cidr_block = '10.4.0.0/16')", &.{ "aws.vpc", "aws.vpc_cidr_block" });
    try expect_dependencies(blocks ++ "aws.vpc_cidr_block(vpc = vpc, amazon_provided_ipv6_cidr_block = True)", &.{ "aws.vpc", "aws.vpc_cidr_block" });
    try expect_dependencies(blocks ++ "aws.vpc_peering_connection(name = 'a', vpc = vpc, peer_vpc = peer)", &.{ "aws.vpc", "aws.vpc", "aws.vpc_cidr_block", "aws.vpc_cidr_block" });
}

test "an endpoint for a declared service waits for its permissions, also in another account" {
    const service =
        \\balancer = aws.load_balancer(name = "a", type = "network", scheme = "internal", subnet_mappings = [SubnetMapping(subnet = subnet)], security_groups = [group])
        \\service = aws.vpc_endpoint_service(name = "a", network_load_balancers = [balancer])
        \\aws.vpc_endpoint_service_permissions(service = service, allowed_principals = ["*"])
        \\
    ;
    try expect_dependencies(service ++ "aws.vpc_endpoint(name = 'a', vpc = vpc, vpc_endpoint_type = 'Interface', service = service, subnets = [subnet], security_groups = [group])", &.{ "aws.vpc", "aws.subnet", "aws.security_group", "aws.vpc_endpoint_service", "aws.vpc_endpoint_service_permissions" });
    try expect_dependencies(service ++
        \\shop = aws.account(name = "shop", id = "444455556666")
        \\shop_vpc = aws.vpc(name = "shop", region = aws.region(account = shop, name = "us-east-1"), cidr_block = "10.0.0.0/16")
        \\shop_subnet = aws.subnet(name = "shop", vpc = shop_vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\shop_group = aws.security_group(name = "shop", vpc = shop_vpc, description = "a", ingress = [], egress = [])
        \\aws.vpc_endpoint(name = "a", vpc = shop_vpc, vpc_endpoint_type = "Interface", service = service, subnets = [shop_subnet], security_groups = [shop_group])
    , &.{ "aws.vpc_endpoint_service", "aws.vpc_endpoint_service_permissions", "aws.vpc", "aws.subnet", "aws.security_group" });
}

test "a rule for the group of a peer VPC waits for the peering connection" {
    try expect_dependencies(
        \\peer = aws.vpc(name = "b", region = virginia, cidr_block = "10.1.0.0/16")
        \\aws.vpc_peering_connection(name = "a", vpc = vpc, peer_vpc = peer)
        \\aws.security_group(name = "b", vpc = peer, description = "b", ingress = [Ingress(from_port = 443, to_port = 443, source_security_group = group)], egress = [])
    , &.{ "aws.security_group", "aws.vpc", "aws.vpc_peering_connection" });
}

test "the private DNS name of S3 waits for the gateway endpoint" {
    try expect_dependencies(
        \\aws.vpc_endpoint(name = "a", vpc = vpc, service_name = "com.amazonaws.us-east-1.s3", route_tables = [routes])
        \\aws.vpc_endpoint(name = "b", vpc = vpc, vpc_endpoint_type = "Interface", service_name = "com.amazonaws.us-east-1.s3", subnets = [subnet], security_groups = [group], private_dns_enabled = True)
    , &.{ "aws.vpc", "aws.subnet", "aws.security_group", "aws.vpc_endpoint" });
}

/// The network of the subnet, and parts of the VPC that the subnet does not use.
const subnet_network = attachment ++
    \\aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
    \\aws.subnet_route_table_association(subnet = subnet, route_table = routes)
    \\acl = aws.network_acl(name = "a", vpc = vpc)
    \\aws.network_acl_entry(network_acl = acl, rule_number = 1, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
    \\aws.subnet_network_acl_association(subnet = subnet, network_acl = acl)
    \\options = aws.dhcp_options(name = "a", region = virginia, domain_name_servers = ["10.0.0.2"])
    \\aws.vpc_dhcp_options_association(vpc = vpc, dhcp_options = options)
    \\aws.vpc_endpoint(name = "a", vpc = vpc, service_name = "com.amazonaws.us-east-1.s3", route_tables = [routes])
    \\other_routes = aws.route_table(name = "b", vpc = vpc)
    \\aws.route(route_table = other_routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
    \\
;
const subnet_network_functions = [_][]const u8{ "aws.route", "aws.subnet_route_table_association", "aws.network_acl_entry", "aws.subnet_network_acl_association", "aws.vpc_dhcp_options_association", "aws.vpc_endpoint" };

test "the programs in a subnet wait for its network" {
    try expect_dependencies(subnet_network ++ "instance(subnet)", &([_][]const u8{ "aws.subnet", "aws.security_group" } ++ subnet_network_functions));
    try expect_dependencies(subnet_network ++
        \\template = aws.launch_template(name = "web", region = virginia, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
        \\aws.auto_scaling_group(name = "a", launch_template = template, subnets = [subnet], min_size = 1, max_size = 1)
    , &([_][]const u8{"aws.subnet"} ++ subnet_network_functions ++ [_][]const u8{"aws.launch_template"}));
}

test "a group waits for the network of each of its subnets" {
    try expect_dependencies(attachment ++
        \\aws.subnet_route_table_association(subnet = subnet, route_table = routes)
        \\public = aws.subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1b", map_public_ip_on_launch = True)
        \\public_routes = aws.route_table(name = "b", vpc = vpc)
        \\aws.route(route_table = public_routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
        \\aws.subnet_route_table_association(subnet = public, route_table = public_routes)
        \\template = aws.launch_template(name = "web", region = virginia, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
        \\aws.auto_scaling_group(name = "a", launch_template = template, subnets = [subnet, public], min_size = 1, max_size = 1)
    , &.{ "aws.subnet", "aws.vpc_gateway_attachment", "aws.subnet_route_table_association", "aws.subnet", "aws.route", "aws.subnet_route_table_association", "aws.launch_template" });
}

test "an instance behind a NAT gateway waits for the network of the gateway" {
    try expect_dependencies(attachment ++
        \\nat = aws.nat_gateway(name = "a", subnet = subnet, eip = address)
        \\aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
        \\aws.subnet_route_table_association(subnet = subnet, route_table = routes)
        \\private = aws.subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1a")
        \\private_routes = aws.route_table(name = "b", vpc = vpc)
        \\aws.route(route_table = private_routes, destination_cidr_block = "0.0.0.0/0", nat_gateway = nat)
        \\aws.subnet_route_table_association(subnet = private, route_table = private_routes)
        \\instance(private)
    , &.{ "aws.security_group", "aws.route", "aws.subnet_route_table_association", "aws.subnet", "aws.route", "aws.subnet_route_table_association" });
}

test "an instance waits for the internet gateway only when its subnet gives it a public address" {
    try expect_dependencies(attachment ++ "instance(subnet)", &.{ "aws.subnet", "aws.security_group" });
    try expect_dependencies(attachment ++ "instance(aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1a', map_public_ip_on_launch = True))", &.{ "aws.security_group", "aws.vpc_gateway_attachment", "aws.subnet" });
}

test "a writer of logs waits for the policy of their bucket" {
    const logs =
        \\logs = aws.s3_bucket(name = "example-logs", region = virginia)
        \\aws.s3_bucket_policy(bucket = logs, statements = [Statement(actions = ["s3:PutObject"], resources = ["arn:aws:s3:::example-logs/*"], principal_service = "logging.s3.amazonaws.com")])
        \\
    ;
    try expect_dependencies(logs ++ "aws.s3_bucket(name = 'example-files', region = virginia, logging_configuration = LoggingConfiguration(destination_bucket = logs))", &.{ "aws.s3_bucket", "aws.s3_bucket_policy" });
    try expect_dependencies(logs ++ "aws.flow_log(name = 'a', vpc = vpc, traffic_type = 'ALL', log_destination = logs)", &.{ "aws.vpc", "aws.s3_bucket", "aws.s3_bucket_policy" });
}

test "castor waits for no data source, and for what the files add around one" {
    const read =
        \\shared = aws.data.vpc(region = virginia, id = "vpc-0123456789abcdef0")
        \\near = aws.data.subnet(region = virginia, id = "subnet-0123456789abcdef0", vpc = shared)
        \\office = aws.data.security_group(region = virginia, id = "sg-0123456789abcdef0", vpc = shared)
        \\
    ;
    try expect_dependencies(read ++ "aws.security_group(name = 'b', vpc = shared, description = 'b', ingress = [Ingress(from_port = 80, to_port = 80, source_security_group = office)], egress = [])", &.{});
    const server = "web = aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [office])\naws.auto_scaling_group(name = 'a', launch_template = web, subnets = [near], min_size = 1, max_size = 1)";
    try expect_dependencies(read ++ server, &.{"aws.launch_template"});
    const endpoint = "aws.vpc_endpoint(name = 'a', vpc = shared, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [aws.route_table(name = 'b', vpc = shared)])\n";
    try expect_dependencies(read ++ endpoint ++ server, &.{ "aws.vpc_endpoint", "aws.launch_template" });
    // The traffic of the subnet goes through a NAT gateway in a subnet that castor only reads.
    try expect_dependencies(read ++
        \\far = aws.subnet(name = "b", vpc = shared, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1a")
        \\out = aws.route_table(name = "b", vpc = shared)
        \\aws.subnet_route_table_association(subnet = far, route_table = out)
        \\aws.route(route_table = out, destination_cidr_block = "0.0.0.0/0", nat_gateway = aws.nat_gateway(name = "b", subnet = near, eip = address))
        \\aws.instance(name = "b", subnet = far, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [office])
    , &.{ "aws.subnet", "aws.subnet_route_table_association", "aws.route" });
}

test "a second run starts with no dependencies" {
    const gpa = testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    // The check of the NAT gateway finds the attachment, and then refuses the address in use.
    try testing.expectError(error.Failed, configuration.run("a.star", preamble ++ attachment ++ "[aws.nat_gateway(name = name, subnet = subnet, eip = address) for name in ['a', 'b']]"));
    configuration.resources.clear();
    try testing.expectEqual(0, configuration.resources.dependencies.of_earlier_resources.items.len);
    try testing.expectEqual(0, configuration.resources.dependencies.of_checked_resource.count());
}

test "resources that wait for too many others" {
    // Each instance waits for the 500 routes of its subnet, and for three more.
    try expect_failure(
        \\aws.subnet_route_table_association(subnet = subnet, route_table = routes)
        \\[aws.route(route_table = routes, destination_cidr_block = "192.168." + str(i // 250) + "." + str(i % 250) + "/32", internet_gateway = gateway) for i in range(500)]
        \\[aws.instance(name = str(i), subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group]) for i in range(530)]
    , "aws.instance: the resources of the files have more than 262144 dependencies in total");
}
