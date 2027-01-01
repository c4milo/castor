# A VPC with a private, a public and a database subnet in each of three zones. castor computes their blocks.

project(name = "subnets")

VPC_BLOCK = "10.0.0.0/16"

# The number of each zone. A new zone gets a new number. Never change a number, because the subnets of the zone would
# move to other addresses.
ZONES = {"us-east-1a": 0, "us-east-1b": 1, "us-east-1c": 2}

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")
vpc = aws.vpc(name = "shop", region = virginia, cidr_block = VPC_BLOCK)

# One block for each kind of subnet. The /18 has the addresses of the first four /20, so the next /20 has the index 4.
# It has space for private subnets in four zones.
private_block = cidr_subnet(cidr_block = VPC_BLOCK, prefix_length = 18, index = 0)
public_block = cidr_subnet(cidr_block = VPC_BLOCK, prefix_length = 20, index = 4)
database_block = cidr_subnet(cidr_block = VPC_BLOCK, prefix_length = 20, index = 5)

def make_subnets(kind: str, cidr_block: str, prefix_length: int) -> list[Subnet]:
    return [
        aws.subnet(
            name              = "%s-%s" % (kind, zone),
            vpc               = vpc,
            cidr_block        = cidr_subnet(
                cidr_block    = cidr_block,
                prefix_length = prefix_length,
                index         = index,
            ),
            availability_zone = zone,
        )
        for zone, index in ZONES.items()
    ]

private = make_subnets("private", private_block, 20)
public = make_subnets("public", public_block, 24)
database = make_subnets("database", database_block, 24)

# The route to the internet. Only the public subnets use it.
gateway = aws.internet_gateway(name = "shop", region = virginia)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws.route_table(name = "public", vpc = vpc)
aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
[aws.subnet_route_table_association(subnet = subnet, route_table = routes) for subnet in public]

# One rule covers the private subnets of every zone.
aws.security_group(
    name        = "database",
    vpc         = vpc,
    description = "Lets the private subnets reach the databases",
    ingress     = [Ingress(from_port = 5432, to_port = 5432, cidr_ip = private_block)],
    egress      = [],
)
