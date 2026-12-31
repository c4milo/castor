# A shop on the internet, behind an application load balancer. The path of a request says which servers answer it.

production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")

# A certificate that AWS Certificate Manager has already. castor cannot declare one yet.
CERTIFICATE_ARN = "arn:aws:acm:us-east-1:222222222222:certificate/12345678-1234-1234-1234-123456789012"

vpc = aws_vpc(name = "shop", region = virginia, cidr_block = "10.0.0.0/16")
gateway = aws_internet_gateway(name = "shop", region = virginia)
aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws_route_table(name = "shop-public", vpc = vpc)
aws_route(
    route_table            = routes,
    destination_cidr_block = "0.0.0.0/0",
    internet_gateway       = gateway,
)

def public_subnet(zone: str, cidr_block: str) -> Subnet:
    subnet = aws_subnet(
        name              = "shop-" + zone,
        vpc               = vpc,
        cidr_block        = cidr_block,
        availability_zone = zone,
    )
    aws_subnet_route_table_association(subnet = subnet, route_table = routes)
    return subnet

front = aws_security_group(
    name        = "shop-front",
    vpc         = vpc,
    description = "Lets browsers reach the load balancer",
    ingress     = [
        Ingress(from_port = port, to_port = port, cidr_ip = "0.0.0.0/0")
        for port in [80, 443]
    ],
    egress      = [Egress(from_port = 8080, to_port = 8080, cidr_ip = "10.0.0.0/16")],
)
balancer = aws_load_balancer(
    name            = "shop",
    type            = "application",
    scheme          = "internet-facing",
    subnet_mappings = [
        SubnetMapping(subnet = public_subnet("us-east-1a", "10.0.0.0/24")),
        SubnetMapping(subnet = public_subnet("us-east-1b", "10.0.1.0/24")),
    ],
    security_groups = [front],
)

# Auto scaling groups name these target groups, and add their instances.
def servers(name: str) -> TargetGroup:
    return aws_target_group(
        name              = "shop-" + name,
        vpc               = vpc,
        protocol          = "HTTP",
        port              = 8080,
        health_check_path = "/health",
        matcher           = "200-299",
    )

pages = servers("pages")
api = servers("api")

# Browsers that start with HTTP go to HTTPS.
aws_listener(
    load_balancer   = balancer,
    port            = 80,
    protocol        = "HTTP",
    redirect_config = RedirectConfig(status_code = "HTTP_301", protocol = "HTTPS", port = "443"),
)
secure = aws_listener(
    load_balancer   = balancer,
    port            = 443,
    protocol        = "HTTPS",
    certificate_arn = CERTIFICATE_ARN,
    target_group    = pages,
)

# AWS starts with the lowest priority number. This rule answers 404 for the paths of the operators.
aws_listener_rule(
    listener              = secure,
    priority              = 10,
    conditions            = [RuleCondition(
        field  = "path-pattern",
        values = ["/api/admin", "/api/admin/*"],
    )],
    fixed_response_config = FixedResponseConfig(
        status_code  = "404",
        content_type = "text/plain",
        message_body = "Not found",
    ),
)
aws_listener_rule(
    listener     = secure,
    priority     = 20,
    conditions   = [
        RuleCondition(field = "host-header", values = ["shop.example.com"]),
        RuleCondition(field = "path-pattern", values = ["/api/*"]),
    ],
    target_group = api,
)
