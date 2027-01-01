# A payments API that other accounts reach without the internet, through AWS PrivateLink.

project(name = "private-link")

payments = aws.account(name = "payments", id = "111122223333")
shop = aws.account(name = "shop", id = "444455556666")

# The provider: an API behind an internal load balancer.
api_vpc = aws.vpc(
    name       = "payments",
    region     = aws.region(account = payments, name = "us-east-1"),
    cidr_block = "10.0.0.0/16",
)
api_subnet = aws.subnet(
    name              = "payments-a",
    vpc               = api_vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)
# The load balancer sees the private addresses of the servers of the shop, and not those of the endpoint.
front = aws.security_group(
    name        = "payments-front",
    vpc         = api_vpc,
    description = "Lets the servers of the shop reach the API",
    ingress     = [Ingress(from_port = 443, to_port = 443, cidr_ip = "10.0.0.0/16")],
    egress      = [Egress(from_port = 8443, to_port = 8443, cidr_ip = "10.0.0.0/16")],
)
balancer = aws.load_balancer(
    name            = "payments",
    type            = "network",
    scheme          = "internal",
    subnet_mappings = [SubnetMapping(subnet = api_subnet)],
    security_groups = [front],
)
servers = aws.target_group(name = "payments", vpc = api_vpc, protocol = "TCP", port = 8443)
aws.listener(load_balancer = balancer, port = 443, protocol = "TCP", target_group = servers)

# Only the account of the shop can make an endpoint for the API. A person then accepts the endpoint.
service = aws.vpc_endpoint_service(name = "payments", network_load_balancers = [balancer])
aws.vpc_endpoint_service_permissions(
    service            = service,
    allowed_principals = ["arn:aws:iam::444455556666:root"],
)

# The consumer: a VPC without a way to the internet. Its block can be the same as that of the provider.
shop_vpc = aws.vpc(
    name                 = "shop",
    region               = aws.region(account = shop, name = "us-east-1"),
    cidr_block           = "10.0.0.0/16",
    enable_dns_hostnames = True,
)
shop_subnet = aws.subnet(
    name              = "shop-a",
    vpc               = shop_vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)
endpoints = aws.security_group(
    name        = "shop-endpoints",
    vpc         = shop_vpc,
    description = "Lets the shop use its endpoints",
    ingress     = [Ingress(from_port = 443, to_port = 443, cidr_ip = "10.0.0.0/16")],
    egress      = [],
)
aws.vpc_endpoint(
    name              = "payments",
    vpc               = shop_vpc,
    vpc_endpoint_type = "Interface",
    service           = service,
    subnets           = [shop_subnet],
    security_groups   = [endpoints],
)

# The shop also reads its secrets from AWS without the internet. No file declares this service, so the endpoint takes its
# service_name. With private_dns_enabled, the default DNS name of the service leads to the endpoint inside the VPC.
aws.vpc_endpoint(
    name                = "secrets",
    vpc                 = shop_vpc,
    vpc_endpoint_type   = "Interface",
    service_name        = "com.amazonaws.us-east-1.secretsmanager",
    subnets             = [shop_subnet],
    security_groups     = [endpoints],
    private_dns_enabled = True,
)
