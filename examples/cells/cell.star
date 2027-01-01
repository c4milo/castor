# A cell: a network with proxies, a manager and storage. Anybody can reach the load balancer of the proxies. The
# manager accepts traffic only from the proxies, and the storage only from the manager and from itself.

load("cells/network.star", "network")
load("cells/proxy.star", "proxy")
load("cells/service.star", "service")

def port(number: int, caller: SecurityGroup) -> Ingress:
    return Ingress(from_port = number, to_port = number, source_security_group = caller)

def cell(
    name: str,
    account: Account,
    region_name: str,
    prefix: str,
    image_id: str,
    domain: str,
) -> None:
    region = aws.region(account = account, name = region_name)
    net = network(name, region, region_name, prefix)
    zone = aws.route53_hosted_zone(name = domain, account = account)

    files = "example-%s-files" % name
    aws.s3_bucket(name = files, region = region, versioning = "Enabled")
    read_files = aws.iam_managed_policy(
        name       = files + "-read",
        account    = account,
        statements = [
            Statement(actions = ["s3:ListBucket"], resources = ["arn:aws:s3:::" + files]),
            Statement(actions = ["s3:GetObject"], resources = ["arn:aws:s3:::%s/*" % files]),
        ],
    )
    write_files = aws.iam_managed_policy(
        name       = files + "-write",
        account    = account,
        statements = [Statement(
            actions   = ["s3:PutObject", "s3:DeleteObject"],
            resources = ["arn:aws:s3:::%s/*" % files],
        )],
    )

    proxies = proxy(name + "-proxy", account, region, net, zone, domain, image_id)
    manager = service(
        name          = name + "-manager",
        account       = account,
        region        = region,
        vpc           = net.vpc,
        subnets       = net.private,
        zones         = net.zones,
        image_id      = image_id,
        instance_type = "m7a.large",
        count         = 1,
        volume_size   = 50,
        ingress       = [port(8443, proxies)],
        policies      = [read_files],
    )
    service(
        name          = name + "-storage",
        account       = account,
        region        = region,
        vpc           = net.vpc,
        subnets       = net.private,
        zones         = net.zones,
        image_id      = image_id,
        instance_type = "m7a.2xlarge",
        count         = 3,
        volume_size   = 200,
        ingress       = [
            port(8443, manager),
            Ingress(from_port = 5433, to_port = 5434, self = True),
        ],
        policies      = [read_files, write_files],
    )
