# The servers of an application, in a VPC that another team owns. castor only reads the VPC, its two private subnets and the
# security group of the VPN. It makes the servers, their security group and two subnets for a database.

project(name = "shared-network")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

network = aws.data.vpc(
    region     = virginia,
    tags       = {"team": "network", "stage": "production"},
    cidr_block = "10.20.0.0/16",
)
subnets = {
    zone: aws.data.subnet(
        region            = virginia,
        vpc               = network,
        tags              = {"tier": "private", "zone": zone},
        availability_zone = "us-east-1" + zone,
    )
    for zone in ["a", "b"]
}
vpn = aws.data.security_group(
    region = virginia,
    vpc    = network,
    id     = "sg-0a1b2c3d4e5f60718",
)

web = aws.security_group(
    name        = "web",
    vpc         = network,
    description = "The web servers",
    ingress     = [Ingress(from_port = 443, to_port = 443, source_security_group = vpn)],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)

def add_servers() -> None:
    for zone, subnet in subnets.items():
        aws.instance(
            name            = "web-" + zone,
            subnet          = subnet,
            image_id        = "ami-0123456789abcdef0",
            instance_type   = "m7a.large",
            security_groups = [web],
        )

# The database of the application needs subnets of its own. These blocks must be free in the VPC.
def add_database_subnets() -> None:
    for zone, block in {"a": "10.20.200.0/28", "b": "10.20.200.16/28"}.items():
        aws.subnet(
            name              = "database-" + zone,
            vpc               = network,
            cidr_block        = block,
            availability_zone = "us-east-1" + zone,
        )

add_servers()
add_database_subnets()
