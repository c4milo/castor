//! Mistakes with AWS PrivateLink: the endpoints of the types `Interface` and `GatewayLoadBalancer`, and endpoint services.
const std = @import("std");
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const interface = "aws_vpc_endpoint(name = 'x', vpc = vpc, vpc_endpoint_type = 'Interface', ";
const ec2 = "service_name = 'com.amazonaws.us-east-1.ec2', ";
const complete = "subnets = [subnet], security_groups = [group]";
const appliance = "aws_vpc_endpoint(name = 'x', vpc = vpc, vpc_endpoint_type = 'GatewayLoadBalancer', service_name = 'com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0', ";
const gateway = "aws_vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3', ";
/// Makes `second`, a subnet in another zone, and `twin`, one in the zone of `subnet`.
const subnets =
    \\second = aws_subnet(name = "b", vpc = vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1b")
    \\twin = aws_subnet(name = "c", vpc = vpc, cidr_block = "10.0.2.0/24", availability_zone = "us-east-1a")
    \\
;
/// Makes `service`, which the VPC `b` offers in us-east-1a.
const provider =
    \\other_subnet = aws_subnet(name = "d", vpc = other_vpc, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1a")
    \\balancer = aws_load_balancer(name = "a", type = "network", scheme = "internal", subnet_mappings = [SubnetMapping(subnet = other_subnet)], security_groups = [other_group])
    \\service = aws_vpc_endpoint_service(name = "a", network_load_balancers = [balancer])
    \\
;

test "interface endpoints" {
    try expect_success(interface ++ ec2 ++ complete ++ ")");
    try expect_success(subnets ++ interface ++ ec2 ++ "subnets = [subnet, second], security_groups = [group], private_dns_enabled = False)");
    // Not all names of services have the form com.amazonaws.<region>.<service>.
    for ([_][]const u8{ "'aws.api.us-east-1.freetier'", "'com.amazonaws.iam'", "'aws.sagemaker.us-east-1.studio'", "'com.amazonaws.us-east-1.ecr.dkr'", "'com.amazonaws.us-east-1.s3'" }) |name| {
        var buffer: [512]u8 = undefined;
        try expect_success(try std.fmt.bufPrint(&buffer, interface ++ "service_name = {s}, " ++ complete ++ ")", .{name}));
    }
    try expect_failures(&.{
        .{ interface ++ complete ++ ")", "aws_vpc_endpoint: the endpoint needs exactly one of service_name and service" },
        .{ interface ++ ec2 ++ "subnets = [subnet])", "aws_vpc_endpoint: for parameter security_groups: an interface endpoint needs a security group" },
        .{ interface ++ ec2 ++ "security_groups = [group])", "aws_vpc_endpoint: for parameter subnets: the endpoint needs a subnet" },
        .{ interface ++ ec2 ++ complete ++ ", route_tables = [routes])", "aws_vpc_endpoint: for parameter route_tables: only a gateway endpoint has them" },
        .{ interface ++ ec2 ++ "subnets = [subnet, subnet], security_groups = [group])", "aws_vpc_endpoint: for parameter subnets[1]: the list has it already" },
        .{ subnets ++ interface ++ ec2 ++ "subnets = [second, subnet, twin], security_groups = [group])", "aws_vpc_endpoint: for parameter subnets[2]: a and c are both in us-east-1a, and the list can have only one subnet for each availability zone" },
        .{ interface ++ ec2 ++ "subnets = [subnet], security_groups = [group, other_group])", "aws_vpc_endpoint: for parameter security_groups[1]: b is in the VPC b, and not in a" },
        .{ "aws_vpc_endpoint(name = 'x', vpc = other_vpc, vpc_endpoint_type = 'Interface', " ++ ec2 ++ "subnets = [subnet], security_groups = [other_group])", "aws_vpc_endpoint: for parameter subnets[0]: a is in the VPC a, and not in b" },
        .{ "aws_vpc_endpoint(name = 'x', vpc = vpc, vpc_endpoint_type = 'interface')", "\"interface\" is not a VpcEndpointType (did you mean \"Interface\"?)" },
    });
}

test "private DNS names" {
    const named =
        \\named = aws_vpc(name = "c", region = virginia, cidr_block = "10.2.0.0/16", enable_dns_hostnames = True)
        \\own = aws_subnet(name = "e", vpc = named, cidr_block = "10.2.0.0/24", availability_zone = "us-east-1a")
        \\guard = aws_security_group(name = "c", vpc = named, description = "c", ingress = [], egress = [])
        \\own_routes = aws_route_table(name = "c", vpc = named)
        \\
    ;
    const start = "aws_vpc_endpoint(name = 'x', vpc = named, vpc_endpoint_type = 'Interface', subnets = [own], security_groups = [guard], ";
    const s3 = start ++ "service_name = 'com.amazonaws.us-east-1.s3', private_dns_enabled = ";
    const s3_gateway = "aws_vpc_endpoint(name = 'y', vpc = named, service_name = 'com.amazonaws.us-east-1.s3', route_tables = [own_routes])\n";
    try expect_success(named ++ start ++ ec2 ++ "private_dns_enabled = True)");
    try expect_success(named ++ s3 ++ "False)");
    try expect_success(named ++ s3_gateway ++ s3 ++ "True)");
    const wrong = "aws_vpc_endpoint: for parameter private_dns_enabled: ";
    const no_gateway = wrong ++ "for S3, the VPC c needs an earlier call of aws_vpc_endpoint with the type \"Gateway\" and the same service_name";
    try expect_failures(&.{
        .{ interface ++ ec2 ++ complete ++ ", private_dns_enabled = True)", wrong ++ "the VPC a needs enable_dns_support and enable_dns_hostnames" },
        .{ provider ++ named ++ start ++ "service = service, private_dns_enabled = True)", wrong ++ "a service that a file declares has no private DNS name" },
        .{ named ++ s3 ++ "True)", no_gateway },
        .{ named ++ "aws_vpc_endpoint(name = 'y', vpc = named, service_name = 'com.amazonaws.us-east-1.dynamodb', route_tables = [own_routes])\n" ++ s3 ++ "True)", no_gateway },
        .{ named ++ gateway ++ "route_tables = [routes])\n" ++ s3 ++ "True)", no_gateway },
    });
}

test "names of services" {
    const wrong = "aws_vpc_endpoint: for parameter service_name: ";
    try expect_success(interface ++ "service_name = 'com.amazonaws.' + 'x' * 241, " ++ complete ++ ")");
    try expect_failures(&.{
        .{ interface ++ "service_name = 'com.amazonaws.' + 'x' * 242, " ++ complete ++ ")", wrong ++ "the text has 256 characters, and the limit is 255" },
        .{ interface ++ "service_name = '', " ++ complete ++ ")", wrong ++ "the text is empty" },
        .{ interface ++ "service_name = 'ec2', " ++ complete ++ ")", wrong ++ "\"ec2\" is not the name of a service such as com.amazonaws.us-east-1.ec2" },
        .{ interface ++ "service_name = 'com.amazonaws', " ++ complete ++ ")", wrong ++ "\"com.amazonaws\" is not the name of a service such as com.amazonaws.us-east-1.ec2" },
        .{ interface ++ "service_name = 'com.amazonaws..ec2', " ++ complete ++ ")", wrong ++ "\"com.amazonaws..ec2\" is not the name of a service such as com.amazonaws.us-east-1.ec2" },
        .{ interface ++ "service_name = 'com.amazonaws.us-east-1.', " ++ complete ++ ")", wrong ++ "\"com.amazonaws.us-east-1.\" is not the name of a service such as com.amazonaws.us-east-1.ec2" },
        .{ interface ++ "service_name = 'com.amazonaws.us-east-1.ec2 ', " ++ complete ++ ")", wrong ++ "\"com.amazonaws.us-east-1.ec2 \" can have only ASCII letters, digits and these characters: -_." },
        .{ interface ++ "service_name = 'com.amazonaws.eu-west-1.ec2', " ++ complete ++ ")", wrong ++ "\"com.amazonaws.eu-west-1.ec2\" is a service in eu-west-1, and the VPC is in us-east-1" },
        .{ interface ++ "service_name = 'com.amazonaws.vpce.eu-west-1.vpce-svc-0123456789abcdef0', " ++ complete ++ ")", wrong ++ "\"com.amazonaws.vpce.eu-west-1.vpce-svc-0123456789abcdef0\" is a service in eu-west-1, and the VPC is in us-east-1" },
    });
}

test "endpoints of the other types" {
    const needs_interface = "it needs vpc_endpoint_type = \"Interface\"";
    const needs_type = "a gateway endpoint has route_tables, and no subnets. Subnets need vpc_endpoint_type = \"Interface\" or \"GatewayLoadBalancer\"";
    try expect_success("aws_vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3express', route_tables = [routes])");
    try expect_success(gateway ++ "vpc_endpoint_type = 'Gateway', route_tables = [routes])");
    try expect_success(appliance ++ "subnets = [subnet])");
    try expect_failures(&.{
        .{ gateway ++ "route_tables = [routes], subnets = [subnet])", "aws_vpc_endpoint: for parameter subnets: " ++ needs_type },
        .{ gateway ++ "route_tables = [routes], security_groups = [group])", "aws_vpc_endpoint: for parameter security_groups: " ++ needs_interface },
        .{ gateway ++ "route_tables = [routes], private_dns_enabled = False)", "aws_vpc_endpoint: for parameter private_dns_enabled: " ++ needs_interface },
        .{ "aws_vpc_endpoint(name = 'x', vpc = vpc, service_name = 'com.amazonaws.us-east-1.s3')", "aws_vpc_endpoint: for parameter route_tables: the endpoint needs a route table" },
        // The person forgot the type.
        .{ "aws_vpc_endpoint(name = 'x', vpc = vpc, " ++ ec2 ++ complete ++ ")", "aws_vpc_endpoint: for parameter subnets: " ++ needs_type },
        .{ appliance ++ ")", "aws_vpc_endpoint: for parameter subnets: the endpoint needs a subnet" },
        .{ subnets ++ appliance ++ "subnets = [subnet, second])", "aws_vpc_endpoint: for parameter subnets: an endpoint for a Gateway Load Balancer has exactly one subnet" },
        .{ appliance ++ "subnets = [subnet], route_tables = [routes])", "aws_vpc_endpoint: for parameter route_tables: only a gateway endpoint has them" },
        .{ appliance ++ complete ++ ")", "aws_vpc_endpoint: for parameter security_groups: " ++ needs_interface },
        .{ appliance ++ "subnets = [subnet], private_dns_enabled = True)", "aws_vpc_endpoint: for parameter private_dns_enabled: " ++ needs_interface },
    });
}

test "endpoints for a service of the files" {
    const far =
        \\far_vpc = aws_vpc(name = "a", region = ireland, cidr_block = "10.0.0.0/16")
        \\far_subnet = aws_subnet(name = "a", vpc = far_vpc, cidr_block = "10.0.0.0/24", availability_zone = "eu-west-1a")
        \\far_group = aws_security_group(name = "a", vpc = far_vpc, description = "a", ingress = [], egress = [])
        \\
    ;
    const customer =
        \\customer_vpc = aws_vpc(name = "a", region = aws_region(account = test, name = "us-east-1"), cidr_block = "10.0.0.0/16")
        \\customer_subnet = aws_subnet(name = "a", vpc = customer_vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1c")
        \\customer_group = aws_security_group(name = "a", vpc = customer_vpc, description = "a", ingress = [], egress = [])
        \\
    ;
    try expect_success(provider ++ interface ++ "service = service, " ++ complete ++ ")");
    // The zones of two accounts can have different names for one place.
    try expect_success(provider ++ customer ++ "aws_vpc_endpoint(name = 'x', vpc = customer_vpc, vpc_endpoint_type = 'Interface', service = service, subnets = [customer_subnet], security_groups = [customer_group])");
    try expect_failures(&.{
        .{ provider ++ interface ++ ec2 ++ "service = service, " ++ complete ++ ")", "aws_vpc_endpoint: the endpoint needs exactly one of service_name and service" },
        .{ provider ++ "aws_vpc_endpoint(name = 'x', vpc = vpc, service = service, route_tables = [routes])", "aws_vpc_endpoint: for parameter service: it needs vpc_endpoint_type = \"Interface\"" },
        .{ provider ++ "aws_vpc_endpoint(name = 'x', vpc = vpc, vpc_endpoint_type = 'GatewayLoadBalancer', service = service, subnets = [subnet])", "aws_vpc_endpoint: for parameter service: it needs vpc_endpoint_type = \"Interface\"" },
        .{ provider ++ subnets ++ interface ++ "service = service, subnets = [subnet, second], security_groups = [group])", "aws_vpc_endpoint: for parameter subnets[1]: the subnet b is in us-east-1b, where the service a has no load balancer" },
        .{ provider ++ far ++ "aws_vpc_endpoint(name = 'x', vpc = far_vpc, vpc_endpoint_type = 'Interface', service = service, subnets = [far_subnet], security_groups = [far_group])", "aws_vpc_endpoint: for parameter service: a is in us-east-1, and the VPC is in eu-west-1" },
    });
}

test "endpoint services" {
    const another = "another = aws_load_balancer(name = 'b', type = 'network', scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = subnet)], security_groups = [group])\n";
    const far = "far_vpc = aws_vpc(name = 'a', region = ireland, cidr_block = '10.0.0.0/16')\nfar = aws_load_balancer(name = 'a', type = 'network', scheme = 'internal', subnet_mappings = [SubnetMapping(subnet = aws_subnet(name = 'a', vpc = far_vpc, cidr_block = '10.0.0.0/24', availability_zone = 'eu-west-1a'))], security_groups = [aws_security_group(name = 'a', vpc = far_vpc, description = 'a', ingress = [], egress = [])])\n";
    try expect_success(provider ++ another ++ "aws_vpc_endpoint_service(name = 'b', network_load_balancers = [another], acceptance_required = False)");
    try expect_failures(&.{
        .{ "aws_vpc_endpoint_service(name = 'b', network_load_balancers = [])", "aws_vpc_endpoint_service: for parameter network_load_balancers: the service needs a load balancer" },
        .{ another ++ "aws_vpc_endpoint_service(name = 'b', network_load_balancers = [another, another])", "aws_vpc_endpoint_service: for parameter network_load_balancers[1]: the list has it already" },
        .{ provider ++ another ++ "aws_vpc_endpoint_service(name = 'b', network_load_balancers = [another, balancer])", "aws_vpc_endpoint_service: for parameter network_load_balancers[1]: a belongs to the endpoint service a already" },
        .{ far ++ another ++ "aws_vpc_endpoint_service(name = 'b', network_load_balancers = [another, far])", "aws_vpc_endpoint_service: for parameter network_load_balancers[1]: a is in another account or region" },
        .{ provider ++ another ++ "aws_vpc_endpoint_service(name = 'a', network_load_balancers = [another])", "aws_vpc_endpoint_service: a.star:24:35 already declares one with the same name" },
    });
}

test "permissions of endpoint services" {
    const root = "'arn:aws:iam::333333333333:root'";
    const permissions = provider ++ "aws_vpc_endpoint_service_permissions(service = service, allowed_principals = ";
    try expect_success(permissions ++ "[" ++ root ++ ", 'arn:aws:iam::333333333333:role/web'])");
    try expect_success(permissions ++ "['*'])");
    const no_principal = "is not \"*\" or the ARN of an account, a role or a user, such as arn:aws:iam::111122223333:root";
    try expect_failures(&.{
        .{ permissions ++ "[])", "aws_vpc_endpoint_service_permissions: for parameter allowed_principals: the list needs a principal" },
        .{ permissions ++ "[" ++ root ++ ", " ++ root ++ "])", "aws_vpc_endpoint_service_permissions: for parameter allowed_principals[1]: the list has it already" },
        .{ permissions ++ "['*', '333333333333'])", "aws_vpc_endpoint_service_permissions: for parameter allowed_principals[1]: \"333333333333\" " ++ no_principal },
        .{ permissions ++ "['arn:aws:iam::333333333333:role/teams/web'])", "aws_vpc_endpoint_service_permissions: for parameter allowed_principals[0]: \"arn:aws:iam::333333333333:role/teams/web\" " ++ no_principal },
        .{ permissions ++ "['*'])\naws_vpc_endpoint_service_permissions(service = service, allowed_principals = [" ++ root ++ "])", "aws_vpc_endpoint_service_permissions: a.star:25:37 already declares one with the same service" },
    });
}
