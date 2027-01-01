# A server that keeps its addresses when you replace it. They belong to a network interface, and not to the instance.

project(name = "network-interface")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

# Two subnets in one zone: one for the servers, and one for the addresses that stay.
vpc = aws.vpc(name = "logs", region = virginia, cidr_block = "10.0.0.0/16")
servers = aws.subnet(
    name              = "servers",
    vpc               = vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)
addresses = aws.subnet(
    name              = "addresses",
    vpc               = vpc,
    cidr_block        = "10.0.1.0/24",
    availability_zone = "us-east-1a",
)

# The way to the internet.
gateway = aws.internet_gateway(name = "logs", region = virginia)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws.route_table(name = "addresses", vpc = vpc)
aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
aws.subnet_route_table_association(subnet = addresses, route_table = routes)

# The routers of an office send their logs to the server. It starts no connection of its own.
logs = aws.security_group(
    name        = "logs",
    vpc         = vpc,
    description = "Lets the office send logs",
    ingress     = [Ingress(from_port = 6514, to_port = 6514, cidr_ip = "203.0.113.0/24")],
    egress      = [],
)

# The operating system must set up the second network interface and its routes. Amazon Linux does this by itself.
instance = aws.instance(
    name            = "logs-1",
    subnet          = servers,
    image_id        = "ami-0123456789abcdef0",
    instance_type   = "m7a.large",
    security_groups = [logs],
    # The image has rsyslog and its settings. cloud-init starts it when the instance starts for the first time.
    user_data       = """#cloud-config
runcmd:
  - systemctl enable --now rsyslog
""",
)

# The private address and the elastic IP stay with this network interface.
interface = aws.network_interface(
    name               = "logs",
    subnet             = addresses,
    security_groups    = [logs],
    description        = "The addresses of the log server",
    private_ip_address = "10.0.1.10",
)
address = aws.eip(name = "logs", region = virginia)
aws.eip_association(eip = address, network_interface = interface)

# To replace the server, attach the network interface to the new instance. AWS keeps it when it terminates the old one.
aws.network_interface_attachment(
    network_interface     = interface,
    instance              = instance,
    device_index          = 1,
    delete_on_termination = False,
)
