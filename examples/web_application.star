# A shop on the internet, behind an application load balancer. The path of a request says which servers answer it.

project(name = "web-application")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

# A certificate that AWS Certificate Manager has already. castor cannot declare one yet.
CERTIFICATE_ARN = "arn:aws:acm:us-east-1:222222222222:certificate/12345678-1234-1234-1234-123456789012"

vpc = aws.vpc(name = "shop", region = virginia, cidr_block = "10.0.0.0/16")
gateway = aws.internet_gateway(name = "shop", region = virginia)
aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
routes = aws.route_table(name = "shop-public", vpc = vpc)
aws.route(
    route_table            = routes,
    destination_cidr_block = "0.0.0.0/0",
    internet_gateway       = gateway,
)

def public_subnet(zone: str, cidr_block: str) -> Subnet:
    subnet = aws.subnet(
        name              = "shop-" + zone,
        vpc               = vpc,
        cidr_block        = cidr_block,
        availability_zone = zone,
    )
    aws.subnet_route_table_association(subnet = subnet, route_table = routes)
    return subnet

front = aws.security_group(
    name        = "shop-front",
    vpc         = vpc,
    description = "Lets browsers reach the load balancer",
    ingress     = [
        Ingress(from_port = port, to_port = port, cidr_ip = "0.0.0.0/0")
        for port in [80, 443]
    ],
    egress      = [Egress(from_port = 8080, to_port = 8080, cidr_ip = "10.0.0.0/16")],
)
balancer = aws.load_balancer(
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
    return aws.target_group(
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
aws.listener(
    load_balancer   = balancer,
    port            = 80,
    protocol        = "HTTP",
    redirect_config = RedirectConfig(status_code = "HTTP_301", protocol = "HTTPS", port = "443"),
)
secure = aws.listener(
    load_balancer   = balancer,
    port            = 443,
    protocol        = "HTTPS",
    certificate_arn = CERTIFICATE_ARN,
    target_group    = pages,
)

# AWS starts with the lowest priority number. This rule answers 404 for the paths of the operators.
aws.listener_rule(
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
aws.listener_rule(
    listener     = secure,
    priority     = 20,
    conditions   = [
        RuleCondition(field = "host-header", values = ["shop.example.com"]),
        RuleCondition(field = "path-pattern", values = ["/api/*"]),
    ],
    target_group = api,
)
