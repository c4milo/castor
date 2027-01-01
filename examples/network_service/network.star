# The network of one customer. The service calls main with the values of a request.

production = aws.account(name = "production", id = "222222222222")

def main(customer: str, region: str, cidr_block: str, zones: list[Zone]) -> None:
    project(name = "network-" + customer)
    vpc = aws.vpc(
        name       = customer,
        region     = aws.region(account = production, name = region),
        cidr_block = cidr_block,
    )
    for zone in zones:
        aws.subnet(
            name                    = "%s-%s" % (customer, zone.name),
            vpc                     = vpc,
            cidr_block              = cidr_subnet(
                cidr_block    = cidr_block,
                prefix_length = 20,
                index         = zone.index,
            ),
            availability_zone       = region + zone.name,
            map_public_ip_on_launch = zone.is_public,
        )
