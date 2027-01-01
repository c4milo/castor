# What `castor adopt --vpc <ID> --account-name production --project shop` prints for a network that another tool
# made. castor chose each variable from the name of the resource. A name is the tag Name, or the ID without this tag, as for
# the gateway for IPv6. A security group keeps the name that it has at AWS.

project(name = "shop")

account = aws.account(name = "production", id = "222222222222")
ca_central_1 = aws.region(account = account, name = "ca-central-1")

web_vpc = aws.vpc(
    name       = "web",
    region     = ca_central_1,
    cidr_block = "10.0.0.0/16",
    tags       = {"Name": "web"},
)

aws.vpc_cidr_block(vpc = web_vpc, cidr_block = "10.8.0.0/16")

private_subnet = aws.subnet(
    name              = "private",
    vpc               = web_vpc,
    cidr_block        = "10.8.0.0/24",
    availability_zone = "ca-central-1a",
    tags              = {"Name": "private"},
)
public_subnet = aws.subnet(
    name                    = "public",
    vpc                     = web_vpc,
    cidr_block              = "10.0.0.0/24",
    availability_zone       = "ca-central-1a",
    map_public_ip_on_launch = True,
    tags                    = {"Name": "public"},
)

web_internet_gateway = aws.internet_gateway(
    name   = "web",
    region = ca_central_1,
    tags   = {"Name": "web"},
)

aws.vpc_gateway_attachment(vpc = web_vpc, internet_gateway = web_internet_gateway)

eigw_706c34724ac4c99a0 = aws.egress_only_internet_gateway(
    name = "eigw-706c34724ac4c99a0",
    vpc  = web_vpc,
)

nat_eip = aws.eip(name = "nat", region = ca_central_1, tags = {"Name": "nat"})

web_nat_gateway = aws.nat_gateway(
    name   = "web",
    subnet = public_subnet,
    eip    = nat_eip,
    tags   = {"Name": "web"},
)

private_route_table = aws.route_table(name = "private", vpc = web_vpc, tags = {"Name": "private"})
public_route_table = aws.route_table(name = "public", vpc = web_vpc, tags = {"Name": "public"})

aws.route(
    route_table            = public_route_table,
    destination_cidr_block = "0.0.0.0/0",
    internet_gateway       = web_internet_gateway,
)
aws.route(
    route_table            = private_route_table,
    destination_cidr_block = "0.0.0.0/0",
    nat_gateway            = web_nat_gateway,
)
aws.route(
    route_table                  = private_route_table,
    destination_ipv6_cidr_block  = "::/0",
    egress_only_internet_gateway = eigw_706c34724ac4c99a0,
)

aws.subnet_route_table_association(subnet = public_subnet, route_table = public_route_table)
aws.subnet_route_table_association(subnet = private_subnet, route_table = private_route_table)

web_security_group = aws.security_group(
    name        = "web",
    vpc         = web_vpc,
    description = "Web servers",
    ingress     = [Ingress(
        from_port   = 443,
        to_port     = 443,
        cidr_ip     = "0.0.0.0/0",
        description = "HTTPS",
    )],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)
database_security_group = aws.security_group(
    name        = "database",
    vpc         = web_vpc,
    description = "Database",
    ingress     = [Ingress(
        from_port             = 5432,
        to_port               = 5432,
        source_security_group = web_security_group,
    )],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)

# These calls give the IDs of the resources. castor needs them until the first castor apply gives each
# resource its tags castor:project and castor:name. After that, you can delete them.
adopt(resource = web_vpc, id = "vpc-cf708356884579196")
adopt(resource = private_subnet, id = "subnet-73989703ee3c8fa61")
adopt(resource = public_subnet, id = "subnet-94b7f74feac082d78")
adopt(resource = web_internet_gateway, id = "igw-69aba709f3638ec20")
adopt(resource = eigw_706c34724ac4c99a0, id = "eigw-706c34724ac4c99a0")
adopt(resource = nat_eip, id = "eipalloc-a9ecfd74f02a1a3b6")
adopt(resource = web_nat_gateway, id = "nat-5cddd92060ef27aa7")
adopt(resource = private_route_table, id = "rtb-fd50658d0570684cb")
adopt(resource = public_route_table, id = "rtb-8d3f1a381413b9695")
adopt(resource = web_security_group, id = "sg-a6d0797dec6a4aa94")
adopt(resource = database_security_group, id = "sg-cd88255e428b5f70b")
