# An application, its database and the monitoring servers of a company, each in a VPC of its own.

project(name = "connected-vpcs")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

def network(name: str, prefix: str) -> struct:
    vpc = aws.vpc(name = name, region = virginia, cidr_block = prefix + ".0.0/16")
    subnet = aws.subnet(
        name              = name + "-a",
        vpc               = vpc,
        cidr_block        = prefix + ".0.0/24",
        availability_zone = "us-east-1a",
    )
    routes = aws.route_table(name = name, vpc = vpc)
    aws.subnet_route_table_association(subnet = subnet, route_table = routes)
    return struct(vpc = vpc, subnet = subnet, routes = routes)

app = network("app", "10.0")
database = network("database", "10.1")
monitoring = network("monitoring", "10.2")

# The way from the offices to the application, through the internet.
gateway = aws.internet_gateway(name = "app", region = virginia)
aws.vpc_gateway_attachment(vpc = app.vpc, internet_gateway = gateway)
aws.route(
    route_table            = app.routes,
    destination_cidr_block = "0.0.0.0/0",
    internet_gateway       = gateway,
)

# The application reaches the database through a peering connection. Each side needs a route to the other one.
peering = aws.vpc_peering_connection(name = "app-database", vpc = app.vpc, peer_vpc = database.vpc)
aws.route(
    route_table            = app.routes,
    destination_cidr_block = "10.1.0.0/16",
    vpc_peering_connection = peering,
)
aws.route(
    route_table            = database.routes,
    destination_cidr_block = "10.0.0.0/16",
    vpc_peering_connection = peering,
)

# The monitoring servers reach both VPCs through a transit gateway. One more VPC needs one more
# attachment, and no connection to each of the others.
hub = aws.transit_gateway(
    name        = "hub",
    region      = virginia,
    description = "Connects the monitoring VPC with the others",
)

def attach(name: str, network: struct, destination: str) -> None:
    aws.transit_gateway_attachment(
        name            = name,
        transit_gateway = hub,
        vpc             = network.vpc,
        subnets         = [network.subnet],
    )
    aws.route(
        route_table            = network.routes,
        destination_cidr_block = destination,
        transit_gateway        = hub,
    )

attach("app", app, "10.2.0.0/16")
attach("database", database, "10.2.0.0/16")
# This block has the addresses of the application and of the database.
attach("monitoring", monitoring, "10.0.0.0/15")

# The offices, in one list. A change of the list changes each rule that names it.
offices = aws.prefix_list(
    name           = "offices",
    region         = virginia,
    address_family = "IPv4",
    max_entries    = 10,
    entries        = [
        PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon"),
        PrefixListEntry(cidr = "198.51.100.0/24", description = "Austin"),
    ],
)

# The monitoring servers can ping each server. A ping is type 8 of ICMP, and -1 is for all codes of the type.
ping = Ingress(
    ip_protocol = "icmp",
    from_port   = 8,
    to_port     = -1,
    cidr_ip     = "10.2.0.0/16",
    description = "Ping from the monitoring servers",
)
servers = aws.security_group(
    name        = "app",
    vpc         = app.vpc,
    description = "The servers of the application",
    ingress     = [ping, Ingress(from_port = 443, to_port = 443, source_prefix_list = offices)],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)
aws.security_group(
    name        = "database",
    vpc         = database.vpc,
    description = "Lets the servers of the application reach the database",
    ingress     = [
        ping,
        Ingress(from_port = 5432, to_port = 5432, source_security_group = servers),
    ],
    egress      = [],
)
