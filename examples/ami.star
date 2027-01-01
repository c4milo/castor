# A web server that starts from an AMI of its own. The AMI has one program and a Linux kernel, and no distribution.

project(name = "ami")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(
    name              = "web-a",
    vpc               = vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)
gateway = aws.internet_gateway(name = "web", region = virginia)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws.route_table(name = "web", vpc = vpc)
aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)
aws.subnet_route_table_association(subnet = subnet, route_table = routes)

group = aws.security_group(
    name        = "web",
    vpc         = vpc,
    description = "Lets anybody open the website",
    ingress     = [Ingress(from_port = 80, to_port = 80, cidr_ip = "0.0.0.0/0")],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)

system = oci_image(
    name         = "web",
    files        = {"/usr/bin/server": "build/server-arm64"},
    architecture = "arm64",
    entrypoint   = ["/usr/bin/server"],
)
# castor compiles the kernel in a container. The kernel has the drivers for EC2. With ip=dhcp, Linux gets its address from
# the VPC before it starts the server.
disk = disk_image(
    name    = "web",
    image   = system,
    kernel  = linux_kernel(),
    cmdline = "console=ttyS0 panic=10 ip=dhcp",
)
snapshot = aws.ebs_snapshot(name = "web", region = virginia, disk_image = disk)
image = aws.image(name = "web", snapshot = snapshot)

server = aws.instance(
    name            = "web-1",
    subnet          = subnet,
    image           = image,
    instance_type   = "m7g.medium",
    security_groups = [group],
)
aws.eip(name = "web-1", region = virginia, instance = server)
