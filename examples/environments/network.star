# The network of an environment. production.star, staging.star and staging.json each give main their own values.

def main(
    environment: str,
    account_id: str,
    region: str,
    cidr_block: str,
    zones: list[str],
) -> None:
    account = aws_account(name = environment, id = account_id)
    vpc = aws_vpc(
        name       = environment,
        region     = aws_region(account = account, name = region),
        cidr_block = cidr_block,
    )
    for index, zone in enumerate(zones):
        aws_subnet(
            name              = "%s-%s" % (environment, zone),
            vpc               = vpc,
            cidr_block        = cidr_subnet(
                cidr_block    = cidr_block,
                prefix_length = 20,
                index         = index,
            ),
            availability_zone = region + zone,
        )
