# A server that keeps its addresses when you replace it. They belong to a network interface, and not to the instance.

production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")

vpc = aws_vpc(name = "mail", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws_subnet(name = "mail-a", vpc = vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")

# The way to the internet.
gateway = aws_internet_gateway(name = "mail", region = virginia)
aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws_route_table(name = "mail", vpc = vpc)
aws_route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
aws_subnet_route_table_association(subnet = subnet, route_table = routes)

mail = aws_security_group(
    name = "mail",
    vpc = vpc,
    description = "Lets other mail servers deliver mail",
    ingress = [Ingress(from_port = 25, to_port = 25, cidr_ip = "0.0.0.0/0")],
    egress = [Egress(cidr_ip = "0.0.0.0/0")],
)
instance = aws_instance(
    name = "mail-1",
    subnet = subnet,
    image_id = "ami-0123456789abcdef0",
    instance_type = "m7a.large",
    security_groups = [mail],
)

# The private address and the elastic IP stay with this network interface.
interface = aws_network_interface(
    name = "mail",
    subnet = subnet,
    security_groups = [mail],
    description = "The addresses of the mail server",
    private_ip_address = "10.0.0.10",
)
address = aws_eip(name = "mail", region = virginia)
aws_eip_association(eip = address, network_interface = interface)

# To replace the server, attach the network interface to the new instance. AWS keeps it when it terminates the old one.
aws_network_interface_attachment(
    network_interface = interface,
    instance = instance,
    device_index = 1,
    delete_on_termination = False,
)
