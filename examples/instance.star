# One instance that serves a website, from AWS resources alone.

project(name = "instance")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(
    name              = "web-a",
    vpc               = vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)

# The way to the internet.
gateway = aws.internet_gateway(name = "web", region = virginia)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws.route_table(name = "web", vpc = vpc)
aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
aws.subnet_route_table_association(subnet = subnet, route_table = routes)

web = aws.security_group(
    name        = "web",
    vpc         = vpc,
    description = "Lets anybody open the website",
    ingress     = [Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)
instance = aws.instance(
    name            = "web-1",
    subnet          = subnet,
    image_id        = "ami-0123456789abcdef0",
    instance_type   = "m7a.large",
    security_groups = [web],
)
aws.eip(name = "web-1", region = virginia, instance = instance)
