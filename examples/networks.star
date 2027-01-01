# VPCs in two accounts and two regions. Their blocks overlap neither each other nor the network of an office, so that a
# VPN or a peering connection can join them later.

project(name = "networks")

COMPANY_BLOCK = "10.0.0.0/11"
OFFICE_BLOCK = "10.8.0.0/16"

production = aws.account(name = "production", id = "222222222222")
test = aws.account(name = "test", id = "333333333333")

# The number of each VPC. The office has the addresses of number 8, so no VPC can have it.
NETWORKS = [
    struct(name = "production-us", account = production, region = "us-east-1", index = 0),
    struct(name = "production-eu", account = production, region = "eu-west-1", index = 1),
    struct(name = "test-us", account = test, region = "us-east-1", index = 2),
]

def vpc_block(index: int) -> str:
    return cidr_subnet(cidr_block = COMPANY_BLOCK, prefix_length = 16, index = index)

def check_blocks(cidr_blocks: list[str]) -> None:
    overlaps = cidr_overlaps(cidr_blocks = cidr_blocks)
    if overlaps:
        fail("these blocks overlap: %s" % overlaps)

check_blocks([OFFICE_BLOCK] + [vpc_block(network.index) for network in NETWORKS])

[
    aws.vpc(
        name       = network.name,
        region     = aws.region(account = network.account, name = network.region),
        cidr_block = vpc_block(network.index),
    )
    for network in NETWORKS
]
