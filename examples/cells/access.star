# What the instances of a service have in common: one security group, and one role.

def access(
    name: str,
    account: Account,
    vpc: Vpc,
    ingress: list[Ingress],
    policies: list[IamManagedPolicy],
) -> struct:
    group = aws_security_group(
        name        = name,
        vpc         = vpc,
        description = "The instances of " + name,
        ingress     = ingress,
        egress      = [Egress(cidr_ip = "0.0.0.0/0")],
    )
    role = aws_iam_role(
        name               = name,
        account            = account,
        assume_role_policy = [Statement(
            actions           = ["sts:AssumeRole"],
            principal_service = "ec2.amazonaws.com",
        )],
        managed_policies   = policies,
    )
    return struct(group = group, profile = aws_iam_instance_profile(name = name, role = role))
