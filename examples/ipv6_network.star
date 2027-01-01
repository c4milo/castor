# A network with IPv4 and IPv6. No one can open a connection from the internet to its private subnets.

project(name = "ipv6-network")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

network = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
# AWS chooses the IPv6 block. No file can name it.
aws.vpc_cidr_block(vpc = network, amazon_provided_ipv6_cidr_block = True)
# A second IPv4 block, only for the containers.
aws.vpc_cidr_block(vpc = network, cidr_block = "100.64.0.0/16")

gateway = aws.internet_gateway(name = "web", region = virginia)
aws.vpc_gateway_attachment(vpc = network, internet_gateway = gateway)
# It lets the servers open connections over IPv6, and lets no one open a connection to them.
outbound = aws.egress_only_internet_gateway(name = "web", vpc = network)

# The partners, in a list that the network team keeps.
partners = aws.prefix_list(
    name           = "partners",
    region         = virginia,
    address_family = "IPv6",
    max_entries    = 10,
    entries        = [PrefixListEntry(cidr = "2001:db8:1000::/36", description = "Payments")],
)

public = aws.route_table(name = "public", vpc = network)
aws.route(route_table = public, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
aws.route(route_table = public, destination_ipv6_cidr_block = "::/0", internet_gateway = gateway)

# The servers reach the partners, and nothing else outside the VPC.
private = aws.route_table(name = "private", vpc = network)
aws.route(
    route_table                  = private,
    destination_prefix_list      = partners,
    egress_only_internet_gateway = outbound,
)

def subnet(name: str, block: str, index: int, routes: RouteTable) -> None:
    subnet = aws.subnet(
        name                            = name,
        vpc                             = network,
        cidr_block                      = block,
        availability_zone               = "us-east-1a",
        # The number of the /64 block in the IPv6 block of the VPC.
        ipv6_cidr_block_index           = index,
        assign_ipv6_address_on_creation = True,
    )
    aws.subnet_route_table_association(subnet = subnet, route_table = routes)

subnet("public-a", "10.0.0.0/24", 0, public)
subnet("servers-a", "10.0.1.0/24", 1, private)
subnet("containers-a", "100.64.0.0/18", 2, private)
