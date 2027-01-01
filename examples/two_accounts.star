# A VPC in an account for staging and one in an account for production. castor starts with the credentials of one identity,
# such as that of a CI job, and assumes the role of each account. No file has a credential.

project(name = "network")

def network(stage: str, id: str, role_name: str, cidr_block: str) -> None:
    account = aws.account(name = stage, id = id, role_name = role_name)
    region = aws.region(account = account, name = "us-east-1")
    aws.vpc(name = stage, region = region, cidr_block = cidr_block)

network("staging", "222222222222", "castor", "10.0.0.0/16")
# This role has the path /deploy/.
network("production", "333333333333", "deploy/castor", "10.1.0.0/16")
