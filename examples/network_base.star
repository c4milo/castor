# The start of a network whose servers will reach a partner from two fixed addresses, those of the NAT gateways. castor apply
# can create every resource in this file. It prints the ID of each elastic IP, and `aws ec2 describe-addresses` shows its
# address. castor cannot create a route table yet, so the subnets have no route to the internet.

# castor writes each create into this folder before it sends it. After a crash, the next run first looks for the resource.
project(name = "network-base", state = LocalState(path = ".castor"))

ZONES = ["us-east-1a", "us-east-1b"]
VPC_BLOCK = "10.20.0.0/16"

production = aws.account(name = "production", id = "222222222222")
region = aws.region(account = production, name = "us-east-1")

vpc = aws.vpc(name = "base", region = region, cidr_block = VPC_BLOCK, enable_dns_hostnames = True)
gateway = aws.internet_gateway(name = "base", region = region)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)

def subnet(kind: str, zone: str, index: int, is_public: bool) -> Subnet:
    return aws.subnet(
        name                    = "%s-%s" % (kind, zone[-1]),
        vpc                     = vpc,
        cidr_block              = cidr_subnet(
            cidr_block    = VPC_BLOCK,
            prefix_length = 20,
            index         = index,
        ),
        availability_zone       = zone,
        map_public_ip_on_launch = is_public,
    )

def zone_network(zone: str, index: int) -> None:
    public = subnet("public", zone, index, True)
    subnet("private", zone, index + len(ZONES), False)
    address = aws.eip(name = "nat-%s" % zone[-1], region = region)
    aws.nat_gateway(name = "nat-%s" % zone[-1], subnet = public, eip = address)

[zone_network(zone, index) for index, zone in enumerate(ZONES)]
