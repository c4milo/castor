//! The message for each mistake in a network interface, its attachment or its elastic IP.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const interface = "interface = aws.network_interface(name = 'a', subnet = subnet, security_groups = [group])\n";
const second_interface = "second = aws.network_interface(name = 'b', subnet = subnet, security_groups = [group])\n";
const address = "address = aws.eip(name = 'a', region = virginia)\n";
const far_interface =
    \\far_vpc = aws.vpc(name = "far", region = ireland, cidr_block = "10.0.0.0/16")
    \\far_subnet = aws.subnet(name = "far", vpc = far_vpc, cidr_block = "10.0.0.0/24", availability_zone = "eu-west-1a")
    \\far_group = aws.security_group(name = "far", vpc = far_vpc, description = "far", ingress = [], egress = [])
    \\far = aws.network_interface(name = "far", subnet = far_subnet, security_groups = [far_group])
    \\
;

fn with_address(comptime text: []const u8) []const u8 {
    return "aws.network_interface(name = 'x', subnet = subnet, security_groups = [group], private_ip_address = '" ++ text ++ "')";
}

test "network interfaces" {
    try expect_failures(&.{
        .{ "aws.network_interface(name = 'x', subnet = subnet, security_groups = [])", "aws.network_interface: for parameter security_groups: a network interface needs a security group" },
        .{ "aws.network_interface(name = 'x', subnet = subnet, security_groups = [other_group])", "aws.network_interface: for parameter security_groups[0]: b is in the VPC b, and not in a" },
        .{ "aws.network_interface(name = 'x', subnet = subnet, security_groups = [group, group])", "aws.network_interface: for parameter security_groups[1]: the list has it already" },
        .{ "aws.network_interface(name = 'x', subnet = subnet, security_groups = [group], description = 'x' * 256)", "aws.network_interface: for parameter description: the text has 256 characters, and the limit is 255" },
        .{ interface ++ "aws.network_interface(name = 'a', subnet = subnet, security_groups = [group])", "aws.network_interface: a.star:22:34 already declares one with the same name" },
        .{ with_address("10.0.0.10/32"), "aws.network_interface: for parameter private_ip_address: \"10.0.0.10/32\" is not an IPv4 address such as 10.0.0.10" },
        .{ with_address("10.0.1.10"), "aws.network_interface: for parameter private_ip_address: 10.0.1.10 is outside 10.0.0.0/24, the block of the subnet a" },
        .{ with_address("10.0.0.3"), "aws.network_interface: for parameter private_ip_address: AWS keeps 10.0.0.3, because it is one of the first four addresses of the subnet, or the last one" },
        .{ with_address("10.0.0.255"), "aws.network_interface: for parameter private_ip_address: AWS keeps 10.0.0.255, because it is one of the first four addresses of the subnet, or the last one" },
        .{ "[aws.network_interface(name = name, subnet = subnet, security_groups = [group], private_ip_address = '10.0.0.10') for name in ['x', 'y']]", "aws.network_interface: for parameter private_ip_address: 10.0.0.10 is the address of the network interface x" },
    });
    try expect_success(with_address("10.0.0.4"));
    try expect_success(with_address("10.0.0.254"));
}

test "attachments of network interfaces" {
    try expect_failures(&.{
        .{ interface ++ "aws.network_interface_attachment(network_interface = interface, instance = instance, device_index = 0)", "aws.network_interface_attachment: for parameter device_index: 0 is the network interface that AWS makes with the instance. Use 1 or more" },
        .{ interface ++ second_interface ++ "[aws.network_interface_attachment(network_interface = i, instance = instance, device_index = 1) for i in [interface, second]]", "aws.network_interface_attachment: for parameter device_index: 1 of a is the network interface a already" },
        .{ interface ++ "[aws.network_interface_attachment(network_interface = interface, instance = instance, device_index = i) for i in [1, 2]]", "aws.network_interface_attachment: a.star:23:34 already declares one with the same network_interface" },
        .{ far_interface ++ "aws.network_interface_attachment(network_interface = far, instance = instance, device_index = 1)", "aws.network_interface_attachment: for parameter instance: a is in another account or region" },
        .{ "zone_b = aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1b')\naws.network_interface_attachment(network_interface = aws.network_interface(name = 'x', subnet = zone_b, security_groups = [group]), instance = instance, device_index = 1)", "aws.network_interface_attachment: for parameter instance: a is in us-east-1a, and the network interface x is in us-east-1b" },
    });
    try expect_success(interface ++ second_interface ++ "[aws.network_interface_attachment(network_interface = i, instance = instance, device_index = d) for i, d in [(interface, 1), (second, 2)]]");
    // AWS lets an instance have a network interface in another VPC of the same zone.
    try expect_success("other_subnet = aws.subnet(name = 'b', vpc = other_vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a')\naws.network_interface_attachment(network_interface = aws.network_interface(name = 'x', subnet = other_subnet, security_groups = [other_group]), instance = instance, device_index = 1)");
}

test "elastic IPs of network interfaces" {
    const association = interface ++ address ++ "aws.eip_association(eip = address, network_interface = interface)\n";
    try expect_failures(&.{
        .{ association ++ second_interface ++ "aws.eip_association(eip = address, network_interface = second)", "aws.eip_association: for parameter eip: a is the address of the network interface a" },
        .{ association ++ "aws.eip_association(eip = aws.eip(name = 'b', region = virginia), network_interface = interface)", "aws.eip_association: for parameter network_interface: the network interface a has the address a already" },
        .{ association ++ "aws.nat_gateway(name = 'b', subnet = subnet, eip = address)", "aws.nat_gateway: for parameter eip: a is the address of the network interface a" },
        .{ interface ++ "aws.eip_association(eip = aws.eip(name = 'b', region = virginia, instance = instance), network_interface = interface)", "aws.eip_association: for parameter eip: b is the address of the instance a" },
        .{ interface ++ "aws.eip_association(eip = aws.eip(name = 'b', region = ireland), network_interface = interface)", "aws.eip_association: for parameter network_interface: a is in another account or region" },
        .{ address ++ "other_subnet = aws.subnet(name = 'b', vpc = other_vpc, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a')\naws.eip_association(eip = address, network_interface = aws.network_interface(name = 'x', subnet = other_subnet, security_groups = [other_group]))", "aws.eip_association: for parameter network_interface: the VPC b needs an earlier call of aws.vpc_gateway_attachment with an internet_gateway" },
    });
    try expect_success(association ++ second_interface ++ "aws.eip_association(eip = aws.eip(name = 'b', region = virginia), network_interface = second)");
}

test "no elastic IP goes to a local zone or a Wavelength zone" {
    const local_subnet = "local = aws.subnet(name = 'local', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1-bos-1a')\n";
    const phoenix =
        \\oregon = aws.region(account = production, name = "us-west-2")
        \\oregon_vpc = aws.vpc(name = "x", region = oregon, cidr_block = "10.0.0.0/16")
        \\aws.vpc_gateway_attachment(vpc = oregon_vpc, internet_gateway = aws.internet_gateway(name = "x", region = oregon))
        \\local = aws.subnet(name = "local", vpc = oregon_vpc, cidr_block = "10.0.1.0/24", availability_zone = "us-west-2-phx-2a")
        \\guard = aws.security_group(name = "x", vpc = oregon_vpc, description = "x", ingress = [], egress = [])
        \\
    ;
    const refusal = ": the subnet local is in us-east-1-bos-1a, and castor has no elastic IPs for a local zone or a Wavelength zone yet";
    try expect_failures(&.{
        .{ local_subnet ++ address ++ "aws.eip_association(eip = address, network_interface = aws.network_interface(name = 'x', subnet = local, security_groups = [group]))", "aws.eip_association: for parameter network_interface" ++ refusal },
        .{ local_subnet ++ "aws.eip(name = 'x', region = virginia, instance = aws.instance(name = 'x', subnet = local, image_id = 'ami-0123456789abcdef0', instance_type = 'm7a.large', security_groups = [group]))", "aws.eip: for parameter instance" ++ refusal },
        .{ local_subnet ++ address ++ "aws.nat_gateway(name = 'x', subnet = local, eip = address)", "aws.nat_gateway: for parameter eip" ++ refusal },
        // Phoenix is the only local zone that takes a network load balancer.
        .{ phoenix ++ "aws.load_balancer(name = 'x', type = 'network', scheme = 'internet-facing', subnet_mappings = [SubnetMapping(subnet = local, eip = aws.eip(name = 'x', region = oregon))], security_groups = [guard])", "aws.load_balancer: for parameter subnet_mappings[0].eip: the subnet local is in us-west-2-phx-2a, and castor has no elastic IPs for a local zone or a Wavelength zone yet" },
    });
    // The rule is about elastic IPs alone.
    try expect_success(local_subnet ++ "aws.network_interface(name = 'x', subnet = local, security_groups = [group])");
}
