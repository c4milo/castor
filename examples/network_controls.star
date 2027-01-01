# The controls around the servers of a payment service: who can reach their subnet, which DNS servers they use, and a
# record of the traffic.

project(name = "network-controls")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

network = aws.vpc(name = "payments", region = virginia, cidr_block = "10.0.0.0/16")
servers = aws.subnet(
    name              = "servers-a",
    vpc               = network,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)

# The instances find the names of the company at its own DNS servers, which are in this VPC.
company = aws.dhcp_options(
    name                = "company",
    region              = virginia,
    domain_name         = "corp.example.com",
    domain_name_servers = ["10.0.8.10", "10.0.8.11"],
)
aws.vpc_dhcp_options_association(vpc = network, dhcp_options = company)

# An ACL denies what no entry allows.
acl = aws.network_acl(name = "servers", vpc = network)
aws.subnet_network_acl_association(subnet = servers, network_acl = acl)

# AWS starts with the lowest number. The machines for tests never reach the servers.
aws.network_acl_entry(
    network_acl = acl,
    rule_number = 10,
    protocol    = "-1",
    rule_action = "deny",
    cidr_block  = "10.0.9.0/24",
)

def allow(number: int, protocol: str, from_port: int, to_port: int, egress: bool) -> None:
    aws.network_acl_entry(
        network_acl = acl,
        egress      = egress,
        rule_number = number,
        protocol    = protocol,
        rule_action = "allow",
        cidr_block  = "10.0.0.0/16",
        from_port   = from_port,
        to_port     = to_port,
    )

# An ACL does not remember connections, so each answer needs an entry too. It goes to a port that the client chose.
allow(100, "tcp", 443, 443, egress = False)
allow(100, "tcp", 1024, 65535, egress = True)

# The questions to the DNS servers, and the answers. DNS uses TCP for a long answer.
allow(110, "udp", 53, 53, egress = True)
allow(110, "udp", 1024, 65535, egress = False)
allow(120, "tcp", 53, 53, egress = True)
allow(120, "tcp", 1024, 65535, egress = False)

# The bucket gets a record of all traffic, and CloudWatch Logs one of what the ACL or a security group refused.
records = aws.s3_bucket(
    name            = "example-payments-traffic",
    region          = virginia,
    lifecycle_rules = [LifecycleRule(id = "delete-old-records", expiration_in_days = 90)],
)
aws.flow_log(name = "payments", vpc = network, traffic_type = "ALL", log_destination = records)

writer = aws.iam_role(
    name               = "payments-flow-logs",
    account            = production,
    assume_role_policy = [Statement(
        actions           = ["sts:AssumeRole"],
        principal_service = "vpc-flow-logs.amazonaws.com",
        # Only for the flow logs of this account.
        conditions        = {"StringEquals": {"aws:SourceAccount": ["222222222222"]}},
    )],
    policies           = {
        "write-logs": [Statement(
            actions   = [
                "logs:CreateLogGroup",
                "logs:CreateLogStream",
                "logs:DescribeLogGroups",
                "logs:DescribeLogStreams",
                "logs:PutLogEvents",
            ],
            resources = ["*"],
        )],
    },
)
aws.flow_log(
    name                     = "payments-refused",
    subnet                   = servers,
    traffic_type             = "REJECT",
    log_group_name           = "/payments/refused-traffic",
    deliver_logs_permission  = writer,
    max_aggregation_interval = 60,
)
