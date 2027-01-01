# Two web servers that cloud-init sets up from the same function. Each one shows its own name.

project(name = "web-servers")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
gateway = aws.internet_gateway(name = "web", region = virginia)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws.route_table(name = "web", vpc = vpc)
aws.route(route_table = routes, destination_cidr_block = "0.0.0.0/0", internet_gateway = gateway)

web = aws.security_group(
    name        = "web",
    vpc         = vpc,
    description = "Lets anybody open the website, and the office log in",
    ingress     = [
        Ingress(from_port = 80, to_port = 80, cidr_ip = "0.0.0.0/0"),
        Ingress(from_port = 22, to_port = 22, cidr_ip = "192.0.2.0/24"),
    ],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)

def admin(name: str, key: str) -> cloud_init.User:
    """A person who can log in with an SSH key, and use sudo."""
    return cloud_init.User(
        name                = name,
        shell               = "/bin/bash",
        sudo                = "ALL=(ALL) NOPASSWD:ALL",
        ssh_authorized_keys = [key],
    )

# These are public keys, so other people can read them.
admins = [
    admin(
        "ana",
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExampleExample ana",
    ),
    admin(
        "bo",
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIExampleExampleExampleExampleExampleSample bo",
    ),
]

def web_server_setup(name: str) -> str:
    """The user data of one server, for an image of Ubuntu 24.04."""
    return cloud_config(
        hostname       = name,
        # Without "default", cloud-init does not create the user of the image.
        users          = admins,
        package_update = True,
        packages       = ["nginx"],
        write_files    = [
            cloud_init.WriteFile(
                path        = "/var/www/html/index.html",
                content     = "<h1>Welcome to %s</h1>\n" % name,
                permissions = "0644",
                # After the packages, so that nginx makes its own folder first.
                defer       = True,
            ),
        ],
        # The time server of AWS, which every VPC has.
        ntp            = cloud_init.Ntp(servers = ["169.254.169.123"]),
        runcmd         = [["systemctl", "enable", "--now", "nginx"]],
    )

def web_server(index: int, zone: str) -> None:
    name = "web-%d" % (index + 1)
    subnet = aws.subnet(
        name                    = name,
        vpc                     = vpc,
        cidr_block              = cidr_subnet(
            cidr_block    = "10.0.0.0/16",
            prefix_length = 24,
            index         = index,
        ),
        availability_zone       = zone,
        # cloud-init needs the internet at the first start, to install nginx.
        map_public_ip_on_launch = True,
    )
    aws.subnet_route_table_association(subnet = subnet, route_table = routes)
    aws.instance(
        name            = name,
        subnet          = subnet,
        image_id        = "ami-0123456789abcdef0",
        instance_type   = "m7a.large",
        security_groups = [web],
        user_data       = web_server_setup(name),
    )

web_server(index = 0, zone = "us-east-1a")
web_server(index = 1, zone = "us-east-1b")
