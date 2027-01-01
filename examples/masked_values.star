# A server that sends its logs to a private address. mask() keeps the address out of castor's output, which more people
# can read in the log of a CI job. The address is still in this file and in git.

project(name = "masked-values")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

vpc = aws.vpc(name = "orders", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(
    name              = "orders-a",
    vpc               = vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)
orders = aws.security_group(
    name        = "orders",
    vpc         = vpc,
    description = "Lets the network of the company in",
    ingress     = [Ingress(from_port = 443, to_port = 443, cidr_ip = "10.0.0.0/8")],
    egress      = [Egress(cidr_ip = "0.0.0.0/0")],
)

# mask() takes the whole text. castor also hides the strings inside its parentheses when it prints a line with a mistake.
aws.instance(
    name            = "orders-1",
    subnet          = subnet,
    image_id        = "ami-0123456789abcdef0",
    instance_type   = "m7a.large",
    security_groups = [orders],
    user_data       = mask("""#cloud-config
write_files:
  - path: /etc/rsyslog.d/50-forward.conf
    content: '*.* @@10.20.30.40:6514'
runcmd:
  - [systemctl, restart, rsyslog]
"""),
)
