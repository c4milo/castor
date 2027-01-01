# The proxies of a cell. They keep no data, so AWS can start and replace them. A load balancer gives them fixed
# addresses, and a DNS name.

load("cells/access.star", "access")

POSTGRES = 5432

def proxy(
    name: str,
    account: Account,
    region: Region,
    net: struct,
    zone: Route53HostedZone,
    domain: str,
    image_id: str,
) -> SecurityGroup:
    anybody = [Ingress(from_port = POSTGRES, to_port = POSTGRES, cidr_ip = "0.0.0.0/0")]
    front = aws.security_group(
        name        = name + "-front",
        vpc         = net.vpc,
        description = "Lets anybody reach the load balancer",
        ingress     = anybody,
        egress      = [Egress(cidr_ip = "0.0.0.0/0")],
    )
    shared = access(
        name     = name,
        account  = account,
        vpc      = net.vpc,
        ingress  = [Ingress(
            from_port             = POSTGRES,
            to_port               = POSTGRES,
            source_security_group = front,
        )],
        policies = [],
    )

    balancer = aws.load_balancer(
        name            = name,
        type            = "network",
        scheme          = "internet-facing",
        subnet_mappings = [
            SubnetMapping(
                subnet = subnet,
                eip    = aws.eip(name = "%s-%d" % (name, index + 1), region = region),
            )
            for index, subnet in enumerate(net.public)
        ],
        security_groups = [front],
    )
    targets = aws.target_group(
        name                    = name,
        vpc                     = net.vpc,
        protocol                = "TCP",
        port                    = POSTGRES,
        # AWS puts a proxy protocol header, with the address of the client, before the data of each connection.
        target_group_attributes = {"proxy_protocol_v2.enabled": "true"},
    )
    aws.listener(
        load_balancer = balancer,
        port          = POSTGRES,
        protocol      = "TCP",
        target_group  = targets,
    )
    aws.route53_record_set(
        hosted_zone  = zone,
        name         = "*." + domain,
        type         = "A",
        alias_target = AliasTarget(load_balancer = balancer),
    )

    template = aws.launch_template(
        name                 = name,
        region               = region,
        image_id             = image_id,
        instance_type        = "m7a.large",
        security_groups      = [shared.group],
        iam_instance_profile = shared.profile,
    )
    aws.auto_scaling_group(
        name                      = name,
        launch_template           = template,
        subnets                   = net.private,
        min_size                  = 2,
        max_size                  = 6,
        target_groups             = [targets],
        health_check_type         = "ELB",
        health_check_grace_period = 60,
    )
    return shared.group
