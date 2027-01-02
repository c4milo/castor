# The network of an environment. production.star, staging.star and staging.json each give main their own values.

def main(
    environment: str,
    account_id: str,
    region: str,
    cidr_block: str,
    zones: list[str],
) -> None:
    account = aws.account(name = environment, id = account_id)
    home = aws.region(account = account, name = region)

    # Each environment is a project, because castor runs a file for each. Its state is in a bucket of its own account, so that only one
    # castor apply at a time works on it. castor does not create this bucket, so create it before the first castor apply.
    project(
        name  = "network-" + environment,
        state = aws.StateBucket(name = "acme-castor-" + account_id, region = home),
    )
    vpc = aws.vpc(name = environment, region = home, cidr_block = cidr_block)
    for index, zone in enumerate(zones):
        aws.subnet(
            name              = "%s-%s" % (environment, zone),
            vpc               = vpc,
            cidr_block        = cidr_subnet(
                cidr_block    = cidr_block,
                prefix_length = 20,
                index         = index,
            ),
            availability_zone = region + zone,
        )
