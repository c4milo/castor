# The network of a company: an office reaches the production VPC and the test VPC through a VPN. The two VPCs cannot reach
# each other.

project(name = "office-vpn")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

# The router of the office. It exchanges routes with AWS through BGP, and announces 10.0.0.0/8.
office = aws.customer_gateway(
    name        = "lisbon",
    region      = virginia,
    ip_address  = "192.0.2.1",
    bgp_asn     = 65010,
    device_name = "lisbon-router",
)

# Without the default route table, each attachment gets only the routes that this file gives it.
hub = aws.transit_gateway(
    name                            = "hub",
    region                          = virginia,
    default_route_table_association = "disable",
    default_route_table_propagation = "disable",
)

# AWS makes the keys of the two tunnels, and keeps them in Secrets Manager. Each tunnel accepts only IKEv2.
tunnel = VpnTunnelOptionsSpecification(
    ike_versions            = ["ikev2"],
    phase1_dh_group_numbers = [20],
    phase2_dh_group_numbers = [20],
    startup_action          = "start",
)
office_vpn = aws.vpn_connection(
    name                              = "lisbon",
    customer_gateway                  = office,
    transit_gateway                   = hub,
    pre_shared_key_storage            = "SecretsManager",
    vpn_tunnel_options_specifications = [tunnel, tunnel],
)

# The office follows one table, which has a route to each VPC. The VPCs follow the other one, which leads to the office.
from_office = aws.transit_gateway_route_table(name = "from-office", transit_gateway = hub)
from_vpcs = aws.transit_gateway_route_table(name = "from-vpcs", transit_gateway = hub)
aws.transit_gateway_route_table_association(
    transit_gateway_route_table = from_office,
    vpn_connection              = office_vpn,
)
aws.transit_gateway_route_table_propagation(
    transit_gateway_route_table = from_vpcs,
    vpn_connection              = office_vpn,
)

# This block has the addresses of both VPCs. Without this route, the traffic from one to the other would go to the office,
# because 10.0.0.0/8 has them too.
aws.transit_gateway_route(
    transit_gateway_route_table = from_vpcs,
    destination_cidr_block      = "10.100.0.0/15",
    blackhole                   = True,
)

def network(name: str, prefix: str) -> Vpc:
    vpc = aws.vpc(
        name                 = name,
        region               = virginia,
        cidr_block           = prefix + ".0.0/16",
        enable_dns_hostnames = True,
    )
    subnet = aws.subnet(
        name              = name + "-a",
        vpc               = vpc,
        cidr_block        = prefix + ".0.0/24",
        availability_zone = "us-east-1a",
    )
    attachment = aws.transit_gateway_attachment(
        name            = name,
        transit_gateway = hub,
        vpc             = vpc,
        subnets         = [subnet],
    )
    aws.transit_gateway_route_table_association(
        transit_gateway_route_table = from_vpcs,
        transit_gateway_attachment  = attachment,
    )
    aws.transit_gateway_route_table_propagation(
        transit_gateway_route_table = from_office,
        transit_gateway_attachment  = attachment,
    )
    routes = aws.route_table(name = name, vpc = vpc)
    aws.subnet_route_table_association(subnet = subnet, route_table = routes)
    aws.route(
        route_table            = routes,
        destination_cidr_block = "10.0.0.0/8",
        transit_gateway        = hub,
    )
    return vpc

vpcs = [network("production", "10.100"), network("test", "10.101")]

# Names that only the two VPCs can resolve.
internal = aws.route53_hosted_zone(name = "corp.example.com", account = production, vpcs = vpcs)
aws.route53_record_set(
    hosted_zone      = internal,
    name             = "wiki.corp.example.com",
    type             = "A",
    ttl              = 300,
    resource_records = ["10.100.0.10"],
)
