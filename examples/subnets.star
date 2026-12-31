# A VPC with a private, a public and a database subnet in each of three zones. castor computes their blocks.

VPC_BLOCK = "10.0.0.0/16"
ZONES = ["us-east-1a", "us-east-1b", "us-east-1c"]

production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")
vpc = aws_vpc(name = "shop", region = virginia, cidr_block = VPC_BLOCK)

# One block for each kind of subnet. A new kind goes at the end of the list, and then the other blocks stay the same.
private_block, public_block, database_block = cidr_subnets(
    cidr_block     = VPC_BLOCK,
    prefix_lengths = [18, 20, 20],
)

# Each block has space for a fourth zone at the end of ZONES. The subnets of the other zones then stay the same too.
def make_subnets(kind: str, cidr_block: str, prefix_length: int) -> list[Subnet]:
    subnet_blocks = cidr_subnets(
        cidr_block     = cidr_block,
        prefix_lengths = [prefix_length] * len(ZONES),
    )
    return [
        aws_subnet(
            name              = "%s-%s" % (kind, zone),
            vpc               = vpc,
            cidr_block        = subnet_block,
            availability_zone = zone,
        )
        for zone, subnet_block in zip(ZONES, subnet_blocks)
    ]

private = make_subnets("private", private_block, 20)
public = make_subnets("public", public_block, 24)
database = make_subnets("database", database_block, 24)

# The route to the internet. Only the public subnets use it.
gateway = aws_internet_gateway(name = "shop", region = virginia)
aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws_route_table(name = "public", vpc = vpc)
aws_route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
[aws_subnet_route_table_association(subnet = subnet, route_table = routes) for subnet in public]

# One rule covers the private subnets of every zone.
aws_security_group(
    name        = "database",
    vpc         = vpc,
    description = "Lets the private subnets reach the databases",
    ingress     = [Ingress(from_port = 5432, to_port = 5432, cidr_ip = private_block)],
    egress      = [],
)
