//! The message for each mistake of a file, and the files that are right at the edge of a rule. show_test.zig has the output.
const std = @import("std");
const castor = @import("castor");
const support = @import("mistake_support.zig");

const expect_failure = support.expect_failure;
const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

test "accounts and regions" {
    const nine_regions = "['us-east-1', 'us-east-2', 'us-west-1', 'us-west-2', 'eu-west-1', 'eu-west-2', 'eu-west-3', 'eu-north-1', 'sa-east-1']";
    try expect_failures(&.{
        .{ "aws.account(name = 'x', id = '22222222222')", "aws.account: for parameter id: \"22222222222\" is not an ID of 12 digits" },
        .{ "aws.account(name = 'x', id = '22222222222a')", "aws.account: for parameter id: \"22222222222a\" is not an ID of 12 digits" },
        .{ "aws.account(name = '', id = '444444444444')", "aws.account: for parameter name: the text is empty" },
        .{ "aws.account(name = 'x', id = '222222222222')", "aws.account: the account 222222222222 has the name production already" },
        .{ "aws.account(name = 'production', id = '444444444444')", "aws.account: the account 222222222222 has the name production already" },
        .{ "aws.region(account = production, name = 'Virginia')", "aws.region: for parameter name: \"Virginia\" is not a region that castor knows, such as us-east-1" },
        .{ "aws.region(account = production, name = 'us-east-3')", "aws.region: for parameter name: \"us-east-3\" is not a region that castor knows, such as us-east-1" },
        .{ "aws.region(account = production, name = 'cn-north-1')", "aws.region: for parameter name: no account has both us-east-1 and cn-north-1, which are in two partitions of AWS" },
        .{ "[aws.account(name = str(i), id = str(100000000000 + i)) for i in range(63)]", "aws.account: the files name more than 64 accounts" },
        .{ "[aws.region(account = aws.account(name = str(i), id = str(100000000000 + i)), name = name) for i in range(60) for name in " ++ nine_regions ++ "]", "aws.region: the files name more than 512 regions" },
    });
}

test "a second call for the same account and region gives the same place" {
    try expect_failure(
        \\again = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "us-east-1")
        \\aws.vpc(name = "a", region = again, cidr_block = "10.2.0.0/16")
    , "aws.vpc: a.star:5:14 already declares one with the same name");
}

test "names and tags" {
    const long = "a" ** 257;
    try expect_failures(&.{
        .{ "aws.internet_gateway(name = '', region = virginia)", "aws.internet_gateway: for parameter name: the text is empty" },
        .{ "aws.internet_gateway(name = '" ++ long ++ "', region = virginia)", "aws.internet_gateway: for parameter name: the text has 257 characters, and the limit is 256" },
        .{ "aws.internet_gateway(name = 'a\\n', region = virginia)", "aws.internet_gateway: for parameter name: the text has a control character, or is not UTF-8" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'': 'x'})", "aws.internet_gateway: for parameter tags: the text is empty" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'aws:x': 'x'})", "aws.internet_gateway: for parameter tags: castor or AWS sets the tag aws:x" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'castor:name': 'x'})", "aws.internet_gateway: for parameter tags: castor or AWS sets the tag castor:name" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'AWS:x': 'x'})", "aws.internet_gateway: for parameter tags: castor or AWS sets the tag AWS:x" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'x': 'a;b'})", "aws.internet_gateway: for parameter tags: \"a;b\" can have only letters, digits, spaces and these characters: _.:/=+-@" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'x': '" ++ long ++ "'})", "aws.internet_gateway: for parameter tags: the value of x has 257 characters, and the limit is 256" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {'x': 'a\\n'})", "aws.internet_gateway: for parameter tags: the value of x has a control character, or is not UTF-8" },
        .{ "aws.internet_gateway(name = 'x', region = virginia, tags = {str(i): '' for i in range(47)})", "aws.internet_gateway: for parameter tags: 47 tags are more than 46. AWS allows 50, and castor keeps 4" },
    });
}

test "two resources that castor could not tell apart" {
    try expect_failures(&.{
        .{ "aws.subnet(name = 'a', vpc = other_vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a')", "aws.subnet: a.star:7:20 already declares one with the same name" },
        .{ "aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = aws.internet_gateway(name = 'b', region = virginia))", "aws.vpc_gateway_attachment: a.star:21:27 already declares one with the same vpc. A VPC can have one internet_gateway" },
        .{ "[aws.route(route_table = routes, destination_cidr_block = '0.0.0.0/0', internet_gateway = gateway) for i in range(2)]", "aws.route: a.star:22:11 already declares one with the same route_table and destination_cidr_block" },
        .{ "[aws.s3_bucket(name = 'files', region = region) for region in [virginia, ireland]]", "aws.s3_bucket: a.star:22:15 already declares one with the same name" },
        .{ "aws.iam_role(name = 'A', account = production, assume_role_policy = trust)", "aws.iam_role: a.star:15:20 already declares one with the same name. AWS ignores case" },
        .{ "aws.security_group(name = 'A', vpc = vpc, description = 'x', ingress = [], egress = [])", "aws.security_group: a.star:12:27 already declares one with the same name. AWS ignores case" },
        .{ "[aws.volume_attachment(volume = volume, instance = instance, device = '/dev/sd' + letter) for letter in ['f', 'g']]", "aws.volume_attachment: a.star:22:23 already declares one with the same volume" },
    });
}

test "networks" {
    try expect_failures(&.{
        .{ "aws.vpc(name = 'x', region = virginia, cidr_block = '10.0.0.0')", "aws.vpc: for parameter cidr_block: \"10.0.0.0\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ "aws.vpc(name = 'x', region = virginia, cidr_block = '10.0.0.1/16')", "aws.vpc: for parameter cidr_block: 10.0.0.1/16 does not start at the first address of its block" },
        .{ "aws.vpc(name = 'x', region = virginia, cidr_block = '10.0.0.0/8')", "aws.vpc: for parameter cidr_block: 10.0.0.0/8 is not between /16 and /28" },
        .{ "aws.vpc(name = 'x', region = virginia, cidr_block = '10.0.0.0/29')", "aws.vpc: for parameter cidr_block: 10.0.0.0/29 is not between /16 and /28" },
        .{ "aws.vpc(name = 'x', region = virginia, cidr_block = '127.0.0.0/16')", "aws.vpc: for parameter cidr_block: 127.0.0.0/16 is inside 127.0.0.0/8, which AWS does not allow" },
        .{ "aws.vpc(name = 'x', region = virginia, cidr_block = '10.0.0.0/16', enable_dns_support = False, enable_dns_hostnames = True)", "aws.vpc: for parameter enable_dns_hostnames: it needs enable_dns_support" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a')", "aws.subnet: for parameter cidr_block: 10.1.0.0/24 is outside 10.0.0.0/16, the block of the VPC a" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'eu-west-1a')", "aws.subnet: for parameter availability_zone: \"eu-west-1a\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1')", "aws.subnet: for parameter availability_zone: \"us-east-1\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-10a')", "aws.subnet: for parameter availability_zone: \"us-east-10a\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1z')", "aws.subnet: for parameter availability_zone: \"us-east-1z\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.0.0.128/25', availability_zone = 'us-east-1a')", "aws.subnet: for parameter cidr_block: 10.0.0.128/25 overlaps 10.0.0.0/24, the block of the subnet a" },
        .{ "aws.subnet(name = 'x', vpc = vpc, cidr_block = '10.0.0.0/20', availability_zone = 'us-east-1a')", "aws.subnet: for parameter cidr_block: 10.0.0.0/20 overlaps 10.0.0.0/24, the block of the subnet a" },
        .{ "aws.vpc_gateway_attachment(vpc = other_vpc, internet_gateway = gateway)", "aws.vpc_gateway_attachment: for parameter internet_gateway: it is attached to the VPC a already" },
        .{ "aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = far_gateway)", "aws.vpc_gateway_attachment: for parameter internet_gateway: a is in another account or region" },
    });
}

/// A subnet of the VPC that has no internet gateway.
const other_subnet =
    \\other_subnet = aws.subnet(name = "b", vpc = other_vpc, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1b")
    \\
;

/// A NAT gateway, for the files that need one.
const nat =
    \\address = aws.eip(name = "a", region = virginia)
    \\nat = aws.nat_gateway(name = "a", subnet = subnet, eip = address)
    \\
;

/// A VPC with one subnet that has all of its addresses, and a NAT gateway there.
const whole_subnet =
    \\whole = aws.vpc(name = "c", region = virginia, cidr_block = "10.2.0.0/16")
    \\whole_gateway = aws.internet_gateway(name = "c", region = virginia)
    \\aws.vpc_gateway_attachment(vpc = whole, internet_gateway = whole_gateway)
    \\whole_subnet = aws.subnet(name = "c", vpc = whole, cidr_block = "10.2.0.0/16", availability_zone = "us-east-1a")
    \\whole_nat = aws.nat_gateway(name = "c", subnet = whole_subnet, eip = aws.eip(name = "c", region = virginia))
    \\whole_routes = aws.route_table(name = "c", vpc = whole)
    \\
;

test "routes" {
    try expect_failures(&.{
        .{ "aws.route(route_table = routes, destination_cidr_block = '169.254.169.254/32', internet_gateway = gateway)", "aws.route: for parameter destination_cidr_block: 169.254.169.254/32 is inside 169.254.168.0/22, which AWS keeps for its services" },
        .{ "aws.route(route_table = routes, destination_cidr_block = 'all', internet_gateway = gateway)", "aws.route: for parameter destination_cidr_block: \"all\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ "aws.route(route_table = routes, destination_cidr_block = '10.0.0.0/16', internet_gateway = gateway)", "aws.route: for parameter destination_cidr_block: 10.0.0.0/16 is the block of the VPC, and each route table has a route for it already" },
        .{ "aws.route(route_table = routes, destination_cidr_block = '10.0.0.0/24', internet_gateway = gateway)", "aws.route: for parameter destination_cidr_block: 10.0.0.0/24 is inside 10.0.0.0/16, the block of the VPC. The route needs a nat_gateway, a network_interface or a vpc_endpoint, and an earlier call of aws.subnet with exactly this block" },
        .{ "aws.route(route_table = routes, destination_cidr_block = '10.0.1.0/24', internet_gateway = gateway)", "aws.route: for parameter destination_cidr_block: 10.0.1.0/24 is inside 10.0.0.0/16, the block of the VPC. The route needs a nat_gateway, a network_interface or a vpc_endpoint, and an earlier call of aws.subnet with exactly this block" },
        .{ nat ++ "aws.route(route_table = routes, destination_cidr_block = '10.0.0.0/25', nat_gateway = nat)", "aws.route: for parameter destination_cidr_block: 10.0.0.0/25 is inside 10.0.0.0/16, the block of the VPC. The route needs a nat_gateway, a network_interface or a vpc_endpoint, and an earlier call of aws.subnet with exactly this block" },
        .{ whole_subnet ++ "aws.route(route_table = whole_routes, destination_cidr_block = '10.2.0.0/16', nat_gateway = whole_nat)", "aws.route: for parameter destination_cidr_block: 10.2.0.0/16 is the block of the VPC, and each route table has a route for it already" },
        .{ "aws.route(route_table = routes, destination_cidr_block = '0.0.0.0/0', internet_gateway = far_gateway)", "aws.route: for parameter internet_gateway: the route needs an earlier call of aws.vpc_gateway_attachment for this gateway" },
        .{ "aws.route(route_table = other_routes, destination_cidr_block = '0.0.0.0/0', internet_gateway = gateway)", "aws.route: for parameter internet_gateway: it is attached to another VPC than that of the route table b" },
        .{ "aws.route(route_table = routes, destination_cidr_block = '0.0.0.0/0')", "aws.route: the route needs exactly one of internet_gateway, egress_only_internet_gateway, nat_gateway, network_interface, vpc_peering_connection, transit_gateway, vpc_endpoint and vpn_gateway" },
        .{ nat ++ "aws.route(route_table = routes, destination_cidr_block = '0.0.0.0/0', internet_gateway = gateway, nat_gateway = nat)", "aws.route: the route needs exactly one of internet_gateway, egress_only_internet_gateway, nat_gateway, network_interface, vpc_peering_connection, transit_gateway, vpc_endpoint and vpn_gateway" },
        .{ nat ++ "aws.route(route_table = other_routes, destination_cidr_block = '0.0.0.0/0', nat_gateway = nat)", "aws.route: for parameter nat_gateway: a is in the VPC a, and not in b" },
        .{ nat ++ other_subnet ++ "aws.route(route_table = other_routes, destination_cidr_block = '10.1.0.0/24', nat_gateway = nat)", "aws.route: for parameter nat_gateway: a is in the VPC a, and not in b" },
        .{ nat ++ "aws.nat_gateway(name = 'b', subnet = subnet, eip = address)", "aws.nat_gateway: for parameter eip: a is the address of the NAT gateway a" },
        .{ "aws.nat_gateway(name = 'b', subnet = subnet, eip = aws.eip(name = 'b', region = virginia, instance = instance))", "aws.nat_gateway: for parameter eip: b is the address of the instance a" },
        .{ "aws.nat_gateway(name = 'b', subnet = subnet, eip = aws.eip(name = 'b', region = ireland))", "aws.nat_gateway: for parameter eip: b is in another account or region" },
        .{ other_subnet ++ "aws.nat_gateway(name = 'b', subnet = other_subnet, eip = aws.eip(name = 'b', region = virginia))", "aws.nat_gateway: for parameter subnet: the VPC b needs an earlier call of aws.vpc_gateway_attachment with an internet_gateway" },
        .{ "aws.subnet_route_table_association(subnet = subnet, route_table = other_routes)", "aws.subnet_route_table_association: for parameter route_table: b is in the VPC b, and not in a" },
        .{ "aws.vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.eu-west-1.s3', route_tables = [routes])", "aws.vpc_endpoint: for parameter service_name: \"com.amazonaws.eu-west-1.s3\" is not com.amazonaws.us-east-1.s3, com.amazonaws.us-east-1.s3express or com.amazonaws.us-east-1.dynamodb" },
        .{ "aws.vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.ec2', route_tables = [routes])", "aws.vpc_endpoint: for parameter service_name: \"com.amazonaws.us-east-1.ec2\" is not com.amazonaws.us-east-1.s3, com.amazonaws.us-east-1.s3express or com.amazonaws.us-east-1.dynamodb" },
        .{ "aws.vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [routes, other_routes])", "aws.vpc_endpoint: for parameter route_tables[1]: b is in the VPC b, and not in a" },
        .{ "aws.vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [routes, routes])", "aws.vpc_endpoint: for parameter route_tables[1]: the list has it already" },
        .{ "aws.vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [])", "aws.vpc_endpoint: for parameter route_tables: the endpoint needs a route table" },
        .{ "[aws.vpc_endpoint(name = name, vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [routes]) for name in ['x', 'y']]", "aws.vpc_endpoint: for parameter route_tables[0]: a leads to com.amazonaws.us-east-1.s3 already, through x" },
    });
}

fn group_with(comptime rules: []const u8) []const u8 {
    return "aws.security_group(name = 'x', vpc = vpc, description = 'x', " ++ rules ++ ")";
}

test "security group rules" {
    const no_ports = "aws.security_group: for parameter ingress[0]: the rule needs from_port and to_port, or ip_protocol = \"-1\" for all traffic";
    const no_source = "aws.security_group: for parameter ingress[0]: the rule needs exactly one of cidr_ip, cidr_ipv6, source_security_group, source_prefix_list, source_prefix_list_id and self";
    try expect_failures(&.{
        .{ "aws.security_group(name = 'x', vpc = vpc, description = 'x', ingress = [])", "aws.security_group: missing argument for egress" },
        .{ "aws.security_group(name = 'x', vpc = vpc, description = 'a|b', ingress = [], egress = [])", "aws.security_group: for parameter description: \"a|b\" can have only ASCII letters, digits and these characters: ._-:/()#,@[]+=&;{}!$* " },
        .{ "aws.security_group(name = 'é', vpc = vpc, description = 'x', ingress = [], egress = [])", "aws.security_group: for parameter name: \"é\" can have only ASCII letters, digits and these characters: ._-:/()#,@[]+=&;{}!$* " },
        .{ "aws.security_group(name = 'a' * 256, vpc = vpc, description = 'x', ingress = [], egress = [])", "aws.security_group: for parameter name: the text has 256 characters, and the limit is 255" },
        .{ "aws.security_group(name = 'SG-x', vpc = vpc, description = 'x', ingress = [], egress = [])", "aws.security_group: for parameter name: AWS keeps the names that start with sg-" },
        .{ "aws.security_group(name = 'Default', vpc = vpc, description = 'x', ingress = [], egress = [])", "aws.security_group: for parameter name: each VPC already has a group with the name default" },
        .{ "aws.security_group(name = 'x ', vpc = vpc, description = 'x', ingress = [], egress = [])", "aws.security_group: for parameter name: \"x \" ends with a space" },
        .{ group_with("ingress = [Ingress(from_port = 1, to_port = 1, self = True), Ingress(ip_protocol = 'tcp', from_port = 1, to_port = 1, self = True, description = 'x')], egress = []"), "aws.security_group: for parameter ingress[1]: ingress[0] allows the same" },
        .{ group_with("ingress = [], egress = [Egress(cidr_ip = '0.0.0.0/0'), Egress(self = True), Egress(ip_protocol = '-1', cidr_ip = '0.0.0.0/0')]"), "aws.security_group: for parameter egress[2]: egress[0] allows the same" },
        .{ group_with("ingress = [], egress = [Egress(destination_security_group = group), Egress(destination_security_group = group)]"), "aws.security_group: for parameter egress[1]: egress[0] allows the same" },
        .{ group_with("ingress = [], egress = [Egress(self = True)] * 1001"), "aws.security_group: for parameter egress: 1001 elements are more than 1000" },
        .{ group_with("ingress = [Ingress(cidr_ip = '0.0.0.0/0')], egress = []"), no_ports },
        .{ group_with("ingress = [Ingress(ip_protocol = 'tcp', cidr_ip = '0.0.0.0/0')], egress = []"), no_ports },
        .{ group_with("ingress = [Ingress(from_port = 1, cidr_ip = '0.0.0.0/0')], egress = []"), "aws.security_group: for parameter ingress[0]: the rule needs both from_port and to_port" },
        .{ group_with("ingress = [Ingress(from_port = 2, to_port = 1, cidr_ip = '0.0.0.0/0')], egress = []"), "aws.security_group: for parameter ingress[0]: from_port 2 is after to_port 1" },
        .{ group_with("ingress = [Ingress(ip_protocol = '-1', from_port = 1, to_port = 1, self = True)], egress = []"), "aws.security_group: for parameter ingress[0]: ip_protocol = \"-1\" takes no ports" },
        .{ group_with("ingress = [Ingress(from_port = 1, to_port = 1)], egress = []"), no_source },
        .{ group_with("ingress = [Ingress(from_port = 1, to_port = 1, cidr_ip = '0.0.0.0/0', self = True)], egress = []"), no_source },
        .{ group_with("ingress = [Ingress(from_port = 1, to_port = 1, source_security_group = other_group)], egress = []"), "aws.security_group: for parameter ingress[0].source_security_group: b is in the VPC b, and the rule needs an earlier call of aws.vpc_peering_connection between a and b" },
        .{ group_with("ingress = [Ingress(from_port = 1, to_port = 1, cidr_ip = '10.0.0.0')], egress = []"), "aws.security_group: for parameter ingress[0].cidr_ip: \"10.0.0.0\" is not an IPv4 CIDR block such as 10.0.0.0/16" },
        .{ group_with("ingress = [], egress = [Egress(self = True), Egress(ip_protocol = 'udp', self = True)]"), "aws.security_group: for parameter egress[1]: udp needs from_port and to_port" },
        .{ group_with("ingress = [], egress = [Egress()]"), "aws.security_group: for parameter egress[0]: the rule needs exactly one of cidr_ip, cidr_ipv6, destination_security_group, destination_prefix_list, destination_prefix_list_id and self" },
        .{ group_with("ingress = [], egress = [Egress(self = True, description = 'a|b')]"), "aws.security_group: for parameter egress[0].description: \"a|b\" can have only ASCII letters, digits and these characters: ._-:/()#,@[]+=&;{}!$* " },
    });
}

fn instance_with(comptime fields: []const u8) []const u8 {
    return "aws.instance(name = 'x', subnet = subnet, " ++ fields ++ ")";
}

test "instances and addresses" {
    const image = "image_id = 'ami-0123456789abcdef0', ";
    try expect_failures(&.{
        .{ instance_with("image_id = 'ubuntu', instance_type = 'm7a.large', security_groups = [group]"), "aws.instance: for parameter image_id: \"ubuntu\" is not an ID such as ami-0123456789abcdef0" },
        .{ instance_with("image_id = 'ami-0g', instance_type = 'm7a.large', security_groups = [group]"), "aws.instance: for parameter image_id: \"ami-0g\" is not an ID such as ami-0123456789abcdef0" },
        .{ instance_with("image_id = 'ami-0123', instance_type = 'm7a.large', security_groups = [group]"), "aws.instance: for parameter image_id: \"ami-0123\" is not an ID such as ami-0123456789abcdef0" },
        .{ instance_with(image ++ "instance_type = 'm7a.large ', security_groups = [group]"), "aws.instance: for parameter instance_type: \"m7a.large \" is not a type such as m7a.large" },
        .{ instance_with(image ++ "instance_type = 'm7a.large', security_groups = []"), "aws.instance: for parameter security_groups: an instance needs a security group" },
        .{ instance_with(image ++ "instance_type = 'm7a.large', security_groups = [group, other_group]"), "aws.instance: for parameter security_groups[1]: b is in the VPC b, and not in a" },
        .{ instance_with(image ++ "instance_type = 'm7a.large', security_groups = [group, group]"), "aws.instance: for parameter security_groups[1]: the list has it already" },
        .{ instance_with(image ++ "instance_type = 'm7a.large', security_groups = [group], iam_instance_profile = test_profile"), "aws.instance: for parameter iam_instance_profile: a is in another account" },
        .{ instance_with(image ++ "instance_type = 'm7a.large', security_groups = [group], user_data = 'a' * 16385"), "aws.instance: for parameter user_data: 16385 bytes are more than 16384" },
        .{ "[aws.eip(name = name, region = virginia, instance = instance) for name in ['x', 'y']]", "aws.eip: for parameter instance: the instance a has the address x already" },
        .{ "aws.eip(name = 'x', region = ireland, instance = instance)", "aws.eip: for parameter instance: a is in another account or region" },
        .{ other_subnet ++ "aws.eip(name = 'x', region = virginia, instance = aws.instance(name = 'x', subnet = other_subnet, " ++ image ++ "instance_type = 'm7a.large', security_groups = [other_group]))", "aws.eip: for parameter instance: the VPC b needs an earlier call of aws.vpc_gateway_attachment with an internet_gateway" },
    });
}

fn instance_with_user_data(comptime text: []const u8) []const u8 {
    return instance_with("image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group], user_data = " ++ text);
}

test "the first line of user data" {
    const cloud_config_failure = "for parameter user_data: the first line has white space after the \"#\", so cloud-init ignores the whole text. Write \"#cloud-config\"";
    const script_failure = "for parameter user_data: the text has white space or a line break before \"#!\", so Linux cannot run the script. Start the text with \"#!\", directly after the opening quotes";
    inline for (.{ "'# cloud-config'", "'# cloud-config\\npackages: [nginx]'", "'#\\tcloud-config \\r\\n'", "' \\n#  Cloud-Config\\n'" }) |text| {
        try expect_failure(instance_with_user_data(text), "aws.instance: " ++ cloud_config_failure);
    }
    inline for (.{ "' #!/bin/sh'", "'\\n#!/bin/sh\\necho hi'", "'\\r\\n\\t#!/bin/sh'" }) |text| {
        try expect_failure(instance_with_user_data(text), "aws.instance: " ++ script_failure);
    }
    try expect_failures(&.{
        .{ template_with("name = 'web', security_groups = [group], user_data = '# cloud-config'"), "aws.launch_template: " ++ cloud_config_failure },
        .{ template_with("name = 'web', security_groups = [group], user_data = ' #!/bin/sh'"), "aws.launch_template: " ++ script_failure },
    });
    inline for (.{
        "''",
        "' \\n'",
        "'#'",
        "'#cloud-config\\npackages: [nginx]'",
        "'\\n #Cloud-Config\\n'",
        "'#!/bin/sh\\n# cloud-config\\n #!'",
        "'## template: jinja\\n#cloud-config'",
        // Bottlerocket takes TOML, where these lines are comments.
        "'# cloud-config is for other images\\n[settings]'",
        "'# The settings of the host\\n[settings]'",
        "'<powershell>\\n</powershell>'",
        "'MIME-Version: 1.0\\n'",
        // The first byte of a text that gzip compressed.
        "'\\x1f'",
    }) |text| try expect_success(instance_with_user_data(text));
}

test "volumes" {
    try expect_failures(&.{
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-west-1a', size = 1)", "aws.volume: for parameter availability_zone: \"us-west-1a\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 0)", "aws.volume: for parameter size: 0 is not between 1 and 65536" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 124, volume_type = 'st1')", "aws.volume: for parameter size: 124 is not between 125 and 16384" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, iops = 2999)", "aws.volume: for parameter iops: 2999 is not between 3000 and 80000" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, throughput = 2001)", "aws.volume: for parameter throughput: 2001 is not between 125 and 2000" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = 'gp2', throughput = 125)", "aws.volume: for parameter throughput: only the type gp3 takes it" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = 'gp2', iops = 100)", "aws.volume: for parameter iops: the type gp2 does not take it" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 4, volume_type = 'io2')", "aws.volume: missing argument for iops, which the type io2 needs" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 6, iops = 3001)", "aws.volume: for parameter iops: 3001 is more than 3000, the most for 6 GiB of gp3" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 10, volume_type = 'io1', iops = 501)", "aws.volume: for parameter iops: 501 is more than 500, the most for 10 GiB of io1" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 100, iops = 3003, throughput = 751)", "aws.volume: for parameter throughput: 751 needs an iops of 3004 or more, and the volume has 3003" },
        .{ "aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1 a', size = 1)", "aws.volume: for parameter availability_zone: \"us-east-1 a\" is not a zone of us-east-1 that castor knows, such as us-east-1a" },
        .{ "aws.volume_attachment(volume = far_volume, instance = instance, device = '/dev/sdf')", "aws.volume_attachment: for parameter instance: a is in us-east-1a, and the volume b is in us-east-1b" },
        .{ "[aws.volume_attachment(volume = v, instance = instance, device = '/dev/sdf') for v in [volume, aws.volume(name = 'c', region = virginia, availability_zone = 'us-east-1a', size = 1)]]", "aws.volume_attachment: for parameter device: /dev/sdf of a is the volume a already" },
        .{ "[aws.volume_attachment(volume = v, instance = instance, device = d) for v, d in [(volume, '/dev/sdf'), (aws.volume(name = 'c', region = virginia, availability_zone = 'us-east-1a', size = 1), '/dev/xvdf')]]", "aws.volume_attachment: for parameter device: /dev/xvdf is the same device as /dev/sdf, and /dev/sdf of a is the volume a already" },
        .{ "aws.volume_attachment(volume = volume, instance = instance, device = 'sdf')", "aws.volume_attachment: for parameter device: \"sdf\" is not a name such as /dev/sdf" },
        .{ "aws.volume_attachment(volume = volume, instance = instance, device = '/dev/')", "aws.volume_attachment: for parameter device: \"/dev/\" is not a name such as /dev/sdf" },
        .{ "aws.volume_attachment(volume = volume, instance = instance, device = '/dev/sda1')", "aws.volume_attachment: for parameter device: AWS keeps /dev/sda1 for the root volume of the instance" },
    });
}

test "buckets, roles and profiles" {
    try expect_failures(&.{
        .{ "aws.s3_bucket(name = 'Files', region = virginia)", "aws.s3_bucket: for parameter name: \"Files\" is not a bucket name: 3 to 63 lowercase letters, digits, dots and hyphens, with a letter or a digit at each end, and no two dots together" },
        .{ "aws.s3_bucket(name = '192.168.5.4', region = virginia)", "aws.s3_bucket: for parameter name: S3 reserves names such as \"192.168.5.4\"" },
        .{ "aws.s3_bucket(name = 'files', region = virginia, versioning = 'enabled')", "\"enabled\" is not a Versioning (did you mean \"Enabled\"?)" },
        .{ "aws.iam_role(name = 'a b', account = production, assume_role_policy = trust)", "aws.iam_role: for parameter name: \"a b\" can have only ASCII letters, digits and these characters: _+=,.@-" },
        .{ "aws.iam_role(name = 'a' * 65, account = production, assume_role_policy = trust)", "aws.iam_role: for parameter name: the text has 65 characters, and the limit is 64" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [])", "aws.iam_role: for parameter assume_role_policy: the role needs a statement that says who can assume it" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRole'])])", "aws.iam_role: for parameter assume_role_policy[0]: the statement needs principals or principal_service" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRole'], principal_service = 'ec2.amazonaws.com', resources = ['*'])])", "aws.iam_role: for parameter assume_role_policy[0]: the statement takes no resources" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': trust})", "aws.iam_role: for parameter policies.files[0]: the statement takes no principal_service" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': []})", "aws.iam_role: for parameter policies: the policy files needs a statement" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': trust * 1001})", "aws.iam_role: for parameter policies: 1001 elements are more than 1000" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': [Statement(actions = ['s3:GetObject'], resources = ['arn:aws:s3:files'])]})", "aws.iam_role: for parameter policies.files[0].resources: \"arn:aws:s3:files\" is not \"*\" or a complete ARN such as arn:aws:s3:::files/*" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': [Statement(actions = ['s3:GetObject'], resources = ['arn:aws:s*:::files'])]})", "aws.iam_role: for parameter policies.files[0].resources: \"arn:aws:s*:::files\" is not \"*\" or a complete ARN such as arn:aws:s3:::files/*" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': [Statement(actions = ['s3:GetObject'], resources = ['arn:aws:s3:::' + 'é'[0:1]])]})", "aws.iam_role: for parameter policies.files[0].resources: \"arn:aws:s3:::\xc3\" is not \"*\" or a complete ARN such as arn:aws:s3:::files/*" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRole'], principal_service = 'ec2')])", "aws.iam_role: for parameter assume_role_policy[0].principal_service: \"ec2\" is not a service such as ec2.amazonaws.com" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRole'], principal_service = 'ec2.amazonaws.community')])", "aws.iam_role: for parameter assume_role_policy[0].principal_service: \"ec2.amazonaws.community\" is not a service such as ec2.amazonaws.com" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['s3:GetObject'], principal_service = 'ec2.amazonaws.com')])", "aws.iam_role: for parameter assume_role_policy[0].actions: \"s3:GetObject\" does not start with sts:, as in sts:AssumeRole" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, tags = {'Team': 'a', 'team': 'b'})", "aws.iam_role: for parameter tags: Team and team are one key for a role" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, tags = {'team': 'aws:x'})", "aws.iam_role: for parameter tags: the value of team starts with aws:, which AWS keeps for itself" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': [Statement(actions = ['s3:GetObject'])]})", "aws.iam_role: for parameter policies.files[0]: the statement needs resources or not_resources" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': [Statement(actions = ['s3:Get Object'], resources = ['*'])]})", "aws.iam_role: for parameter policies.files[0].actions: \"s3:Get Object\" is not an action such as s3:GetObject" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, policies = {'files': [Statement(actions = [], resources = ['*'])]})", "aws.iam_role: for parameter policies.files[0]: the statement needs actions or not_actions" },
        .{ "aws.iam_instance_profile(name = 'a/b', role = role)", "aws.iam_instance_profile: for parameter name: \"a/b\" can have only ASCII letters, digits and these characters: _+=,.@-" },
    });
}

test "policies" {
    const policy = "policy = aws.iam_managed_policy(name = 'a', account = test, statements = [Statement(actions = ['s3:GetObject'], resources = ['*'])])\n";
    const arn = "aws.iam_role: for parameter managed_policy_arns[0]: ";
    try expect_failures(&.{
        .{ "aws.iam_managed_policy(name = 'a b', account = production, statements = trust)", "aws.iam_managed_policy: for parameter name: \"a b\" can have only ASCII letters, digits and these characters: _+=,.@-" },
        .{ "aws.iam_managed_policy(name = 'a', account = production, statements = [])", "aws.iam_managed_policy: for parameter statements: the policy needs a statement" },
        .{ "aws.iam_managed_policy(name = 'a', account = production, statements = trust)", "aws.iam_managed_policy: for parameter statements[0]: the statement takes no principal_service" },
        .{ policy ++ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policies = [policy])", "aws.iam_role: for parameter managed_policies[0]: a is in another account" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['ReadOnlyAccess'])", arn ++ "\"ReadOnlyAccess\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['arn:aws:iam::aws:policy/'])", arn ++ "\"arn:aws:iam::aws:policy/\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['arn:aws:iam::aws:policy/*'])", arn ++ "\"arn:aws:iam::aws:policy/*\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['arn:awsx:iam::aws:policy/A'])", arn ++ "\"arn:awsx:iam::aws:policy/A\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['arn:aws:iam::aws:policy/A'] * 2)", "aws.iam_role: for parameter managed_policy_arns[1]: the list has it already" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['arn:aws:iam::policy/A'])", arn ++ "\"arn:aws:iam::policy/A\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, managed_policy_arns = ['arn:aws:iam::333333333333:policy/A'])", arn ++ "arn:aws:iam::333333333333:policy/A is not a policy of AWS or of the account 222222222222" },
    });
}

fn template_with(comptime fields: []const u8) []const u8 {
    return "aws.launch_template(region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', " ++ fields ++ ")";
}

fn scaling_group_with(comptime fields: []const u8) []const u8 {
    return balancing ++ "aws.auto_scaling_group(launch_template = template, " ++ fields ++ ")";
}

/// A load balancer and a launch template, for the files that need them.
const balancing = other_subnet ++
    \\address = aws.eip(name = "a", region = virginia)
    \\balancer = aws.load_balancer(name = "a", type = "network", scheme = "internet-facing", subnet_mappings = [SubnetMapping(subnet = subnet, eip = address)], security_groups = [group])
    \\targets = aws.target_group(name = "a", vpc = vpc, protocol = "TCP", port = 80)
    \\other_targets = aws.target_group(name = "b", vpc = other_vpc, protocol = "TCP", port = 80)
    \\fixed_targets = aws.target_group(name = "c", vpc = vpc, protocol = "TCP", port = 80, targets = [instance])
    \\second_subnet = aws.subnet(name = "c", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1b")
    \\free = aws.eip(name = "free", region = virginia)
    \\template = aws.launch_template(name = "web", region = virginia, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    \\
;

test "auto scaling" {
    try expect_failures(&.{
        .{ template_with("name = 'ab', security_groups = [group]"), "aws.launch_template: for parameter name: the text needs 3 characters or more" },
        .{ template_with("name = 'a b', security_groups = [group]"), "aws.launch_template: for parameter name: \"a b\" can have only ASCII letters, digits and these characters: ().-/_" },
        .{ template_with("name = 'web', security_groups = []"), "aws.launch_template: for parameter security_groups: an instance needs a security group" },
        .{ template_with("name = 'web', security_groups = [group, other_group]"), "aws.launch_template: for parameter security_groups[1]: b is in the VPC b, and not in a" },
        .{ template_with("name = 'web', security_groups = [group], iam_instance_profile = test_profile"), "aws.launch_template: for parameter iam_instance_profile: a is in another account" },
        .{ "aws.launch_template(name = 'web', region = ireland, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group])", "aws.launch_template: for parameter security_groups[0]: a is in another account or region" },
        .{ scaling_group_with("name = 'a:b', subnets = [subnet], min_size = 1, max_size = 1"), "aws.auto_scaling_group: for parameter name: \"a:b\" can have only ASCII characters, without spaces or colons" },
        .{ scaling_group_with("name = 'a', subnets = [], min_size = 1, max_size = 1"), "aws.auto_scaling_group: for parameter subnets: the group needs a subnet" },
        .{ scaling_group_with("name = 'a', subnets = [subnet] * 201, min_size = 1, max_size = 1"), "aws.auto_scaling_group: for parameter subnets: 201 subnets are more than 200" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 1, max_size = 1 << 31"), "aws.auto_scaling_group: for parameter max_size: 2147483648 is not between 0 and 2147483647" },
        .{ scaling_group_with("name = 'a', subnets = [subnet, other_subnet], min_size = 1, max_size = 1"), "aws.auto_scaling_group: for parameter subnets[1]: b is in the VPC b, and not in a" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 2, max_size = 1"), "aws.auto_scaling_group: min_size 2 is more than max_size 1" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 1, max_size = 2, desired_capacity = 0"), "aws.auto_scaling_group: for parameter desired_capacity: 0 is not between min_size 1 and max_size 2" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 1, max_size = 2, desired_capacity = 3"), "aws.auto_scaling_group: for parameter desired_capacity: 3 is not between min_size 1 and max_size 2" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 1, max_size = 1, health_check_type = 'ELB'"), "aws.auto_scaling_group: for parameter health_check_type: \"ELB\" needs target_groups" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 1, max_size = 1, target_groups = [other_targets]"), "aws.auto_scaling_group: for parameter target_groups[0]: b is in the VPC b, and not in a" },
        .{ scaling_group_with("name = 'a', subnets = [subnet], min_size = 1, max_size = 1, target_groups = [fixed_targets]"), "aws.auto_scaling_group: for parameter target_groups[0]: c has targets, but AWS adds the instances of the group by itself" },
    });
}

fn balancer_with(comptime fields: []const u8) []const u8 {
    return balancing ++ "aws.load_balancer(type = 'network', " ++ fields ++ ")";
}

test "load balancers" {
    const public = "name = 'b', scheme = 'internet-facing', ";
    const plain = "subnet_mappings = [SubnetMapping(subnet = subnet)], ";
    try expect_failures(&.{
        .{ balancer_with(plain ++ "name = 'a', security_groups = [group]"), "aws.load_balancer: missing argument for scheme" },
        .{ balancer_with(plain ++ "name = 'a_b', scheme = 'internal', security_groups = [group]"), "aws.load_balancer: for parameter name: \"a_b\" can have only ASCII letters, digits and these characters: -" },
        .{ balancer_with(plain ++ "name = 'a-', scheme = 'internal', security_groups = [group]"), "aws.load_balancer: for parameter name: \"a-\" starts or ends with a hyphen" },
        .{ balancer_with(plain ++ "name = '-a', scheme = 'internal', security_groups = [group]"), "aws.load_balancer: for parameter name: \"-a\" starts or ends with a hyphen" },
        .{ balancer_with(plain ++ "name = 'internal-a', scheme = 'internal', security_groups = [group]"), "aws.load_balancer: for parameter name: AWS keeps the names that start with internal-" },
        .{ balancer_with(plain ++ "name = 'a' * 33, scheme = 'internal', security_groups = [group]"), "aws.load_balancer: for parameter name: the text has 33 characters, and the limit is 32" },
        .{ balancer_with(plain ++ public ++ "security_groups = []"), "aws.load_balancer: for parameter security_groups: the load balancer needs a security group" },
        .{ balancer_with(plain ++ public ++ "security_groups = [other_group]"), "aws.load_balancer: for parameter security_groups[0]: b is in the VPC b, and not in a" },
        .{ balancer_with("name = 'b', scheme = 'internet-facing', subnet_mappings = [SubnetMapping(subnet = other_subnet)], security_groups = [other_group]"), "aws.load_balancer: for parameter scheme: the VPC b needs an earlier call of aws.vpc_gateway_attachment with an internet_gateway" },
        .{ balancer_with(plain ++ public ++ "security_groups = [group], load_balancer_attributes = {'': 'x'}"), "aws.load_balancer: for parameter load_balancer_attributes: the text is empty" },
        .{ balancer_with(plain ++ public ++ "security_groups = [group], load_balancer_attributes = {str(i): 'x' for i in range(21)}"), "aws.load_balancer: for parameter load_balancer_attributes: 21 attributes are more than 20" },
        .{ balancer_with(public ++ "subnet_mappings = [], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings: the load balancer needs a subnet" },
        .{ balancer_with(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = other_subnet)], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings[1].subnet: b is in the VPC b, and not in a" },
        .{ balancer_with(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet), SubnetMapping(subnet = subnet)], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings[1].subnet: a and a are both in us-east-1a" },
        .{ balancer_with(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet, eip = address)], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings[0].eip: a is the address of the load balancer a" },
        .{ balancer_with("name = 'b', scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet, eip = address)], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings[0].eip: an internal load balancer has no public address" },
        .{ balancer_with(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet, eip = aws.eip(name = 'x', region = ireland))], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings[0].eip: x is in another account or region" },
        .{ balancer_with(public ++ "subnet_mappings = [SubnetMapping(subnet = subnet, eip = free), SubnetMapping(subnet = second_subnet, eip = free)], security_groups = [group]"), "aws.load_balancer: for parameter subnet_mappings[1].eip: free is the address of another subnet" },
    });
}

fn target_group_with(comptime fields: []const u8) []const u8 {
    return "aws.target_group(name = 'x', vpc = vpc, protocol = 'TCP', " ++ fields ++ ")";
}

test "target groups and listeners" {
    try expect_failures(&.{
        .{ target_group_with("port = 0"), "aws.target_group: for parameter port: 0 is not between 1 and 65535" },
        .{ target_group_with("port = 80, health_check_port = 0"), "aws.target_group: for parameter health_check_port: 0 is not between 1 and 65535" },
        .{ target_group_with("port = 80, health_check_path = '/'"), "aws.target_group: for parameter health_check_path: it needs health_check_protocol = \"HTTP\" or \"HTTPS\"" },
        .{ target_group_with("port = 80, health_check_protocol = 'HTTP', health_check_path = 'up'"), "aws.target_group: for parameter health_check_path: \"up\" does not start with /" },
        .{ target_group_with("port = 80, health_check_protocol = 'HTTP', health_check_path = '/a b'"), "aws.target_group: for parameter health_check_path: \"/a b\" can have only ASCII characters, without spaces" },
        .{ target_group_with("port = 80, health_check_interval_seconds = 4"), "aws.target_group: for parameter health_check_interval_seconds: 4 is not between 5 and 300" },
        .{ target_group_with("port = 80, health_check_timeout_seconds = 121"), "aws.target_group: for parameter health_check_timeout_seconds: 121 is not between 2 and 120" },
        .{ target_group_with("port = 80, health_check_timeout_seconds = 31"), "aws.target_group: for parameter health_check_timeout_seconds: 31 is more than health_check_interval_seconds, 30" },
        .{ target_group_with("port = 80, health_check_interval_seconds = 9"), "aws.target_group: missing argument for health_check_timeout_seconds, which an interval of 9 seconds needs" },
        .{ target_group_with("port = 80, health_check_protocol = 'HTTPS', health_check_interval_seconds = 9"), "aws.target_group: missing argument for health_check_timeout_seconds, which an interval of 9 seconds needs" },
        .{ target_group_with("port = 80, health_check_protocol = 'HTTP', health_check_interval_seconds = 5"), "aws.target_group: missing argument for health_check_timeout_seconds, which an interval of 5 seconds needs" },
        .{ target_group_with("port = 80, health_check_interval_seconds = 5, health_check_timeout_seconds = 6"), "aws.target_group: for parameter health_check_timeout_seconds: 6 is more than health_check_interval_seconds, 5" },
        .{ target_group_with("port = 80, healthy_threshold_count = 1"), "aws.target_group: for parameter healthy_threshold_count: 1 is not between 2 and 10" },
        .{ target_group_with("port = 80, unhealthy_threshold_count = 11"), "aws.target_group: for parameter unhealthy_threshold_count: 11 is not between 2 and 10" },
        .{ "aws.target_group(name = 'x', vpc = other_vpc, protocol = 'TCP', port = 80, targets = [instance])", "aws.target_group: for parameter targets[0]: a is in the VPC a, and not in b" },
        .{ balancing ++ "aws.listener(load_balancer = balancer, port = 0, protocol = 'TCP', target_group = targets)", "aws.listener: for parameter port: 0 is not between 1 and 65535" },
        .{ balancing ++ "aws.listener(load_balancer = balancer, port = 80, protocol = 'TCP', target_group = other_targets)", "aws.listener: for parameter target_group: b is in the VPC b, and not in a" },
        .{ balancing ++ "aws.listener(load_balancer = balancer, port = 80, protocol = 'UDP', target_group = targets)", "aws.listener: for parameter target_group: a takes TCP, and not UDP" },
        .{ balancing ++ "second = aws.load_balancer(name = 'b', type = 'network', scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet)], security_groups = [group])\n[aws.listener(load_balancer = b, port = 80, protocol = 'TCP', target_group = targets) for b in [balancer, second]]", "aws.listener: for parameter target_group: a belongs to the load balancer a already" },
        .{ balancing ++ "[aws.listener(load_balancer = balancer, port = port, protocol = 'TCP', target_group = targets) for port in [80, 81, 80]]", "aws.listener: a.star:31:14 already declares one with the same load_balancer and port" },
    });
}

fn record_with(comptime fields: []const u8) []const u8 {
    return balancing ++ "zone = aws.route53_hosted_zone(name = 'example.com', account = production)\naws.route53_record_set(hosted_zone = zone, " ++ fields ++ ")";
}

test "DNS" {
    const no_value = "aws.route53_record_set: the record needs exactly one of resource_records and alias_target";
    const alias = "alias_target = AliasTarget(load_balancer = balancer)";
    try expect_failures(&.{
        .{ "aws.route53_hosted_zone(name = 'Example.com', account = production)", "aws.route53_hosted_zone: for parameter name: \"Example.com\" is not a domain name in lowercase letters, such as example.com" },
        .{ "aws.route53_hosted_zone(name = '.'.join(['a' * 63] * 4), account = production)", "aws.route53_hosted_zone: for parameter name: \"" ++ ("a" ** 63 ++ ".") ** 3 ++ "a" ** 63 ++ "\" is not a domain name in lowercase letters, such as example.com" },
        .{ record_with("name = 'www.example.org', type = 'A', ttl = 60, resource_records = ['192.0.2.1']"), "aws.route53_record_set: for parameter name: www.example.org is outside the zone example.com" },
        .{ record_with("name = 'myexample.com', type = 'A', ttl = 60, resource_records = ['192.0.2.1']"), "aws.route53_record_set: for parameter name: myexample.com is outside the zone example.com" },
        .{ record_with("name = 'a.*.example.com', type = 'A', ttl = 60, resource_records = ['192.0.2.1']"), "aws.route53_record_set: for parameter name: \"a.*.example.com\" is not a domain name in lowercase letters, such as example.com" },
        .{ record_with("name = '*.example.com', type = 'NS', ttl = 60, resource_records = ['ns.example.org']"), "aws.route53_record_set: for parameter name: AWS allows no wildcard for NS" },
        .{ "aws.route53_hosted_zone(name = 'com', account = production)", "aws.route53_hosted_zone: for parameter name: com is a top-level domain, which cannot be a zone at AWS" },
        .{ record_with("name = 'example.com', type = 'NS', ttl = 60, resource_records = ['ns.example.org']"), "aws.route53_record_set: for parameter type: the zone example.com itself cannot have a record of the type NS" },
        .{ record_with("name = 'example.com', type = 'CNAME', ttl = 60, resource_records = ['example.org']"), "aws.route53_record_set: for parameter type: the zone example.com itself cannot have a record of the type CNAME" },
        .{ record_with("name = 'www.example.com', type = 'A', ttl = 60"), no_value },
        .{ record_with("name = 'www.example.com', type = 'A', ttl = 60, resource_records = ['192.0.2.1'], " ++ alias), no_value },
        .{ record_with("name = 'www.example.com', type = 'A', ttl = 60, " ++ alias), "aws.route53_record_set: for parameter ttl: a record with alias_target takes none" },
        .{ record_with("name = 'www.example.com', type = 'AAAA', " ++ alias), "aws.route53_record_set: for parameter type: a record with alias_target has the type A" },
        .{ record_with("name = 'www.example.com', type = 'A', resource_records = ['192.0.2.1']"), "aws.route53_record_set: missing argument for ttl, which resource_records needs" },
        .{ record_with("name = 'www.example.com', type = 'A', ttl = 2147483648, resource_records = ['192.0.2.1']"), "aws.route53_record_set: for parameter ttl: 2147483648 is not between 0 and 2147483647" },
        .{ record_with("name = 'www.example.com', type = 'CNAME', ttl = 60, resource_records = ['a.example.org', 'b.example.org']"), "aws.route53_record_set: for parameter resource_records: a CNAME has one value" },
        .{ record_with("name = 'www.example.com', type = 'A', ttl = 60, resource_records = ['192.0.2.1', '192.0.2']"), "aws.route53_record_set: for parameter resource_records[1]: '192.0.2' is not a value of A, such as '192.0.2.1'" },
        .{ record_with("name = 'www.example.com', type = 'A', ttl = 60, resource_records = ['192.0.2.1', '192.0.2.1']"), "aws.route53_record_set: for parameter resource_records[1]: the list has it already" },
        .{ record_with("name = 'www.example.com', type = 'AAAA', ttl = 60, resource_records = ['2001:db8::1', '2001:DB8:0::1']"), "aws.route53_record_set: for parameter resource_records[1]: the list has it already" },
        .{ record_with("name = 'www.example.com', type = 'TXT', ttl = 60, resource_records = ['v=spf1 -all']"), "aws.route53_record_set: for parameter resource_records[0]: 'v=spf1 -all' is not a value of TXT, such as '\"v=spf1 -all\"'" },
        .{ record_with("name = 'www.example.com', type = 'TXT', ttl = 60, resource_records = ['\"a\"'])\naws.route53_record_set(hosted_zone = zone, name = 'www.example.com', type = 'CNAME', ttl = 60, resource_records = ['example.org']"), "aws.route53_record_set: for parameter type: www.example.com has a record of the type TXT already, and a CNAME allows no other" },
        .{ record_with("name = 'www.example.com', type = 'MX', ttl = 60, resource_records = ['']"), "aws.route53_record_set: for parameter resource_records[0]: the text is empty" },
    });
    try support.expect_parts(record_with("name = 'www.example.com', type = 'A', ttl = 60, " ++ alias), .{ .headline = "A record with alias_target takes no ttl" });
}

/// The statements of a policy whose JSON has this many characters.
fn statements_of(comptime characters: usize) []const u8 {
    const others = "{'Version':'2012-10-17','Statement':[{'Effect':'Allow','Action':['s3:GetObject'],'Resource':['arn:aws:s3:::']}]}".len;
    return std.fmt.comptimePrint("[Statement(actions = ['s3:GetObject'], resources = ['arn:aws:s3:::' + 'a' * {d}])]", .{characters - others});
}

test "the size and the number of the policies of IAM" {
    const of_5120 = comptime statements_of(5120);
    const of_5121 = comptime statements_of(5121);
    const of_6144 = comptime statements_of(6144);
    const of_6145 = comptime statements_of(6145);
    const role = "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, ";
    try expect_success("aws.iam_managed_policy(name = 'x', account = production, statements = " ++ of_6144 ++ ")");
    try expect_success(role ++ "policies = {'a': " ++ of_5120 ++ ", 'b': " ++ of_5120 ++ "})");
    try expect_success(role ++ "managed_policy_arns = ['arn:aws:iam::aws:policy/%d' % i for i in range(25)])");
    try expect_success(role ++ "managed_policy_arns = ['arn:aws-cn:iam::aws:policy/ReadOnlyAccess'])");
    try expect_failures(&.{
        .{ "aws.iam_managed_policy(name = 'x', account = production, statements = " ++ of_6145 ++ ")", "aws.iam_managed_policy: for parameter statements: the JSON has 6145 characters in total, without white space, and the limit is 6144" },
        .{ role ++ "policies = {'a': " ++ of_5120 ++ ", 'b': " ++ of_5121 ++ "})", "aws.iam_role: for parameter policies: the JSON has 10241 characters in total, without white space, and the limit is 10240" },
        .{ role ++ "managed_policy_arns = ['arn:aws:iam::aws:policy/%d' % i for i in range(26)])", "aws.iam_role: 26 managed policies are more than 25, the most for a role" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = trust * 100)", "aws.iam_role: for parameter assume_role_policy: the JSON has 9138 characters in total, without white space, and the limit is 8192" },
    });
}

test "the types of the resources" {
    try expect_failures(&.{
        .{ "aws.instance(name = 'x', subnet = vpc, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group])", "aws.instance: for parameter subnet: got Vpc, want Subnet" },
        .{ "print(vpc.id)", "Vpc has no .id field or method" },
        .{ "def f(x) -> None: pass", "f: parameter x needs a type" },
    });
}

test "the files declare a limited number of resources" {
    try expect_failure("[aws.internet_gateway(name = 'n%d' % i, region = virginia) for i in range(4096)]", "aws.internet_gateway: the files declare more than 4096 resources");
}

test "what is right at the edge of a rule" {
    const sources = [_][]const u8{
        // AWS allows a route inside the block of the VPC for a whole subnet, when it leads to a NAT gateway.
        "nat = aws.nat_gateway(name = 'b', subnet = subnet, eip = aws.eip(name = 'b', region = virginia))\naws.route(route_table = routes, destination_cidr_block = '10.0.0.0/24', nat_gateway = nat)",
        // The default timeout of a check over HTTP is 6 seconds.
        "aws.target_group(name = 'b', vpc = vpc, protocol = 'TCP', port = 80, health_check_protocol = 'HTTP', health_check_interval_seconds = 6)",
        "aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1-bos-1a')",
        "aws.internet_gateway(name = 'b', region = virginia, tags = {'empty': ''})",
        "aws.volume(name = 'c', region = virginia, availability_zone = 'us-east-1a', size = 1, iops = 3000)",
    };
    for (sources) |source| try expect_success(source);
}

test {
    _ = castor; // For the reason in comparison_test.zig.
    _ = @import("cidr_functions_test.zig");
    _ = @import("cloud_config_test.zig");
    _ = @import("connection_test.zig");
    _ = @import("coreweave_access_test.zig");
    _ = @import("coreweave_inference_test.zig");
    _ = @import("coreweave_sandbox_test.zig");
    _ = @import("coreweave_test.zig");
    _ = @import("database_test.zig");
    _ = @import("dhcp_options_test.zig");
    _ = @import("flow_log_test.zig");
    _ = @import("iam_test.zig");
    _ = @import("ipv6_network_test.zig");
    _ = @import("load_balancer_test.zig");
    _ = @import("network_acl_test.zig");
    _ = @import("network_interface_test.zig");
    _ = @import("private_link_test.zig");
    _ = @import("regex_test.zig");
    _ = @import("s3_bucket_test.zig");
    _ = @import("security_group_test.zig");
}
