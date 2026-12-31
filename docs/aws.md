# AWS resources

This page has the arguments and the rules of each `aws_` function. The [README](../README.md) shows how to run a file.

## Accounts and regions

Two functions say where the resources belong. They declare no resource, and castor never creates an account:

```python
production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")
```

- The `id` of an account has 12 digits. Its `name` appears only in the files and in castor's messages.
- A second call with the same values gives the same account or region.
- One account cannot have regions of two partitions, such as `us-east-1` and `cn-north-1`.

castor knows the regions and the last availability zone of each one from the table in
[src/aws/region.zig](../src/aws/region.zig), and refuses any other. When AWS opens a region or a zone, add it to the table.
castor checks less in two cases:

- Some regions, such as those of China and GovCloud, have no last zone in the table. castor then accepts every letter
  from `a` to `z`.
- For a local zone or a Wavelength zone, castor checks only the form of the name. An elastic IP cannot go to such a zone
  yet. AWS needs a separate kind of address there.

## Functions

In these tables, a `?` marks an optional argument. A `*` marks a resource that also takes `tags`, a dict of strings.
A resource can have 48 tags. A file cannot set the tag `Name`, or a key that starts with `aws:` or `castor:`.

An argument that names another resource takes the result of its function, and not an ID.

Most names are those of the resource types of AWS CloudFormation, with underscores: `MapPublicIpOnLaunch` is
`map_public_ip_on_launch`. [src/resources/aws.zig](../src/resources/aws.zig) lists the names that differ.

### Networks

| Function | Arguments |
| --- | --- |
| `aws_vpc` * | `name`, `region`, `cidr_block`, `enable_dns_support?`, `enable_dns_hostnames?` |
| `aws_subnet` * | `name`, `vpc`, `cidr_block`, `availability_zone`, `map_public_ip_on_launch?` |
| `aws_internet_gateway` * | `name`, `region` |
| `aws_vpc_gateway_attachment` | `vpc`, `internet_gateway` |
| `aws_nat_gateway` * | `name`, `subnet`, `eip` |
| `aws_route_table` * | `name`, `vpc` |
| `aws_route` | `route_table`, `destination_cidr_block`, and one of `internet_gateway` and `nat_gateway` |
| `aws_subnet_route_table_association` | `subnet`, `route_table` |
| `aws_vpc_endpoint` * | `name`, `vpc`, `service_name`, `route_tables` |
| `aws_security_group` * | `name`, `vpc`, `description`, `ingress`, `egress` |

`aws_vpc_endpoint` is a gateway endpoint. Its `service_name` is `com.amazonaws.<region>.s3` or
`com.amazonaws.<region>.dynamodb`.

### Instances and volumes

| Function | Arguments |
| --- | --- |
| `aws_instance` * | `name`, `subnet`, `image_id`, `instance_type`, `security_groups`, `iam_instance_profile?`, `user_data?`, `disable_api_termination?` |
| `aws_eip` * | `name`, `region`, `instance?` |
| `aws_eip_association` | `eip`, `network_interface` |
| `aws_network_interface` * | `name`, `subnet`, `security_groups`, `description?`, `private_ip_address?`, `source_dest_check?` |
| `aws_network_interface_attachment` | `network_interface`, `instance`, `device_index`, `delete_on_termination?` |
| `aws_volume` * | `name`, `region`, `availability_zone`, `size` in GiB, `volume_type?`, `iops?`, `throughput?`, `encrypted?` |
| `aws_volume_attachment` | `volume`, `instance`, `device` |
| `aws_launch_template` * | `name`, `region`, `image_id`, `instance_type`, `security_groups`, `iam_instance_profile?`, `user_data?` |
| `aws_auto_scaling_group` * | `name`, `launch_template`, `subnets`, `min_size`, `max_size`, `desired_capacity?`, `target_groups?`, `health_check_type?`, `health_check_grace_period?` |

`iops` is for the volume types `gp3`, `io1` and `io2`, and the last two need it. `throughput`, in MiB per second, is
only for `gp3`. `user_data` has 16 KiB or less. Put no secret in it, because each person who may describe the instance
can read it.

AWS makes the first network interface of an instance, with the `device_index` 0. An `aws_network_interface` is one more:

```python
router = aws_network_interface(
    name              = "router",
    subnet            = subnet,
    security_groups   = [group],
    source_dest_check = False,
)
aws_network_interface_attachment(network_interface = router, instance = server, device_index = 1)
aws_eip_association(eip = address, network_interface = router)
```

[examples/network_interface.star](../examples/network_interface.star) uses them for a server that keeps its addresses when
you replace it. These rules apply:

- The subnets of the network interface and of the instance must be in the same availability zone.
- `private_ip_address` must be in the block of the subnet, and cannot be one of its first four addresses or the last one.
  Without it, AWS chooses an address. Two network interfaces of one subnet cannot have the same address.
- `device_index` is 1 or more, and each network interface of an instance has a different one.
- A network interface can have only one `aws_network_interface_attachment` and one `aws_eip_association`.
- `source_dest_check` is `True` by default. Set it to `False` for an instance that forwards traffic, such as a router or a
  NAT instance. castor cannot declare a route to a network interface yet.
- The operating system must set up the second network interface and its routes. Amazon Linux does this by itself. Put the
  second interface in another subnet than the first one. If both are in one subnet, the instance can send the answers
  through the wrong interface.
- An `aws_eip` with an `instance` belongs to the first network interface of that instance. To give the address to an
  `aws_network_interface`, leave out `instance` and use `aws_eip_association`.
- The number of network interfaces that an instance can have depends on its type. castor does not check it.

### Load balancers and DNS

| Function | Arguments |
| --- | --- |
| `aws_load_balancer` * | `name`, `type`, `scheme`, `subnet_mappings`, `security_groups`, `load_balancer_attributes?` |
| `aws_target_group` * | `name`, `vpc`, `protocol`, `port`, `targets?`, `target_group_attributes?`, and the [health check](#load-balancers) |
| `aws_listener` | `load_balancer`, `port`, `protocol`, `target_group` |
| `aws_route53_hosted_zone` * | `name`, `account` |
| `aws_route53_record_set` | `hosted_zone`, `name`, `type`, and either `ttl` and `resource_records`, or `alias_target` |

### Databases

| Function | Arguments |
| --- | --- |
| `aws_db_subnet_group` * | `name`, `description`, `subnets` |
| `aws_db_parameter_group` * | `name`, `region`, `family`, `description`, `parameters?` |
| `aws_db_instance` * | `name`, `engine`, `engine_version`, `db_instance_class`, `allocated_storage` in GiB, `db_subnet_group`, `vpc_security_groups`, `master_username`, and the optional arguments [below](#rds-databases) |

### Storage and access

| Function | Arguments |
| --- | --- |
| `aws_s3_bucket` * | `name`, `region`, `versioning?` |
| `aws_secrets_manager_secret` * | `name`, `region`, `description?`, `kms_key_id?` |
| `aws_iam_role` * | `name`, `account`, `assume_role_policy`, `policies?`, `managed_policies?`, `managed_policy_arns?` |
| `aws_iam_managed_policy` | `name`, `account`, `statements` |
| `aws_iam_instance_profile` | `name`, `role` |

`versioning` is `"Enabled"` or `"Suspended"`.

`aws_secrets_manager_secret` declares a secret without its value. A file cannot hold the value, because each person who
can read the file could read the secret too. Set the value with the AWS CLI or the console. `kms_key_id` is the ID, the
ARN or the alias of a KMS key in the same region. Without it, AWS uses its own key, and then no other account can read
the secret.

To let a role read the secret, give its ARN to a statement. AWS adds a hyphen and six characters to the name:
`arn:aws:secretsmanager:us-east-1:222222222222:secret:shop/payment-key-??????`.

When a statement with a mistake has `password` or `secret_string` in it, castor prints asterisks for the strings of the
line that it shows. The message itself can still have the value of a variable, so keep secrets out of the files.

## Defaults and required arguments

castor differs from the defaults of AWS in these cases:

- `aws_volume` has the type `gp3` and is encrypted, unless the file says otherwise.
- `aws_db_instance` is encrypted and has the storage type `gp3`, unless the file says otherwise.
- `aws_db_instance` needs `engine_version`. Without it, AWS chooses a version, and that choice changes with time.
- `aws_security_group` needs `egress`. Without it, AWS lets all traffic out.
- `aws_load_balancer` needs `type` and `scheme`. Without them, AWS makes a public application load balancer.
- `aws_instance`, `aws_launch_template`, `aws_network_interface`, `aws_db_instance` and `aws_load_balancer` need a
  security group. Without one, AWS gives a network load balancer none, and the others the default group of the VPC.
- `aws_network_interface_attachment` has `delete_on_termination = True`, as in CloudFormation: AWS deletes the network
  interface when it terminates the instance. The default of the EC2 API is `False`.

castor keeps two defaults of AWS that are weak for production: `aws_db_instance` has `deletion_protection = False`, and
`backup_retention_period = 1`.

## Names

`castor compare` finds a resource by the tag `castor:name`, which has the `name` from the file. It finds a resource without
tags, such as a route, by what identifies it at AWS. Two resources of one function cannot have the same `name` in one
region, with these exceptions:

- The name of an IAM resource or a hosted zone must be unique in the account, because it has no region.
- The name of a bucket must be unique in all regions and accounts.
- In one hosted zone, two record sets can have the same name when their types differ and neither is a `CNAME`. Record
  sets in different zones can also have the same name.

For security groups, RDS and IAM, `Web` and `web` are the same name.

## Order of the calls

Six things need an earlier call of `aws_vpc_gateway_attachment` for their VPC, because AWS refuses them without it:

- a NAT gateway
- a public load balancer
- an `aws_db_instance` with `publicly_accessible = True`
- an `aws_eip` with an `instance`
- an `aws_eip_association`
- a route to an internet gateway

## Security group rules

`ingress` is a list of `Ingress`, and `egress` a list of `Egress`:

```python
Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")
Ingress(from_port = 5433, to_port = 5434, self = True)
Egress(cidr_ip = "0.0.0.0/0")
```

- Each rule names one peer: `cidr_ip`, another group, or `self = True` for the instances of the group itself. The
  other group is `source_security_group` in an `Ingress`, and `destination_security_group` in an `Egress`.
- `ip_protocol` is `"tcp"`, `"udp"`, or `"-1"` for all traffic. A rule with ports and no protocol is for TCP.
- An `Egress` with no ports and no `ip_protocol` allows all traffic to its destination. An `Ingress` without ports is
  an error, unless it says `ip_protocol = "-1"`.
- Each block in `cidr_ip` is IPv4.
- `description` is optional.

## IAM policies

A policy is a list of `Statement`. A role can have inline policies, in `policies`, and share managed policies:

```python
read_files = aws_iam_managed_policy(
    name       = "read-files",
    account    = production,
    statements = [Statement(
        actions   = ["s3:GetObject"],
        resources = ["arn:aws:s3:::example-files/*"],
    )],
)
role = aws_iam_role(
    name                = "storage",
    account             = production,
    assume_role_policy  = [Statement(
        actions           = ["sts:AssumeRole"],
        principal_service = "ec2.amazonaws.com",
    )],
    policies            = {
        "write-logs": [Statement(
            actions   = ["s3:PutObject"],
            resources = ["arn:aws:s3:::example-logs/*"],
        )],
    },
    managed_policies    = [read_files],
    managed_policy_arns = ["arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"],
)
```

- A statement of `assume_role_policy` needs `principal_service`, the AWS service that can assume the role, and takes
  no `resources`. Its `actions` start with `sts:`. Every other statement needs `resources`, and takes no
  `principal_service`. Each resource is `"*"` or an ARN with all six fields. The region and the account in it can be
  empty.
- `effect` is `"Allow"` unless the statement says `"Deny"`.
- `managed_policy_arns` is for policies that no file declares: those that AWS offers, and others in the account of the
  role.

## Auto scaling groups

AWS starts, checks and replaces the instances of an `aws_auto_scaling_group`. The files declare the group and its
launch template, and not the instances. Use a group only for instances that keep no data, because AWS can terminate any
of them.

- Without `desired_capacity`, the group starts with `min_size` instances.
- `health_check_type` is `"EC2"`, or `"ELB"` to replace an instance that fails the check of its load balancer.
- Each new instance of the group gets the `tags` of the group.

## Load balancers

castor offers network load balancers, `type = "network"`. The `scheme` is `"internet-facing"` or `"internal"`.

```python
balancer = aws_load_balancer(
    name            = "web",
    type            = "network",
    scheme          = "internet-facing",
    subnet_mappings = [SubnetMapping(subnet = subnet, eip = address)],
    security_groups = [front],
)
targets = aws_target_group(name = "web", vpc = vpc, protocol = "TCP", port = 443)
aws_listener(load_balancer = balancer, port = 443, protocol = "TCP", target_group = targets)
```

- `protocol` is `"TCP"`, `"UDP"` or `"TCP_UDP"`.
- `eip` gives an internet-facing load balancer a fixed address in that subnet. Without it, AWS chooses one. An
  internal load balancer takes no `eip`.
- The instances come from the `targets` of the target group, or from an auto scaling group that names it in
  `target_groups`. One target group cannot have both.
- `load_balancer_attributes` and `target_group_attributes` are dicts with the attribute names of AWS, such as
  `{"proxy_protocol_v2.enabled": "true"}` for a target group.
- The arguments of the health check are `health_check_protocol`, `health_check_port`, `health_check_path`,
  `health_check_interval_seconds`, `health_check_timeout_seconds`, `healthy_threshold_count` and
  `unhealthy_threshold_count`. All of them are optional, but an interval of less than 10 seconds, or of less
  than 6 for HTTP, also needs a timeout.
- `health_check_protocol` is `"TCP"`, `"HTTP"` or `"HTTPS"`, and `health_check_path` needs one of the last two.

## RDS databases

castor offers the engines `"postgres"`, `"mysql"` and `"mariadb"` of RDS. It does not offer Aurora, read replicas or the
other engines yet.

```python
subnets = aws_db_subnet_group(
    name        = "shop",
    description = "The private subnets of the shop",
    subnets     = [private_a, private_b],
)
aws_db_instance(
    name                = "shop",
    engine              = "postgres",
    engine_version      = "16.9",
    db_instance_class   = "db.m7g.large",
    allocated_storage   = 100,
    db_subnet_group     = subnets,
    vpc_security_groups = [database],
    master_username     = "shop_owner",
    multi_az            = True,
)
```

`private_a` and `private_b` are subnets, and `database` is a security group. The subnet group sets the VPC and the
region of the database, and the security groups must be in that VPC.

[examples/database.star](../examples/database.star) is a complete file, with a parameter group and a secret.

No argument takes the password of the master user. RDS makes the password, keeps it in Secrets Manager, and replaces it
every seven days. RDS chooses the name of that secret, which starts with `rds!db-`. After RDS makes the database, the field
`MasterUserSecret` in `aws rds describe-db-instances` has its ARN.

| Optional argument | Meaning |
| --- | --- |
| `db_name` | The database that RDS makes in the new instance |
| `port` | From 1150 to 65535. Without it, AWS uses the port of the engine |
| `storage_type` | `"gp3"`, `"gp2"`, `"io1"` or `"io2"` |
| `max_allocated_storage` | The size in GiB to which RDS can enlarge the storage. It is at least 10% more than `allocated_storage`. Without it, RDS does not enlarge the storage |
| `iops`, `storage_throughput` | See the rules below. The throughput is in MiB per second |
| `storage_encrypted`, `kms_key_id` | `storage_encrypted` is `True` by default, and `kms_key_id` needs that. Without a key, AWS uses its own |
| `db_parameter_group` | A group whose `family` agrees with the engine and its version |
| `multi_az` | `True` for a copy in a second availability zone. The default is `False` |
| `availability_zone` | A zone of the subnet group. It cannot go with `multi_az = True` |
| `publicly_accessible` | `False` by default. `True` needs a VPC with an internet gateway, `enable_dns_support` and `enable_dns_hostnames` |
| `backup_retention_period` | The days that RDS keeps its daily backups, from 0 to 35. The default is 1, and 0 means no backups |
| `preferred_backup_window` | When RDS makes the daily backup, in UTC, such as `"03:00-04:00"` |
| `preferred_maintenance_window` | When RDS does maintenance each week, in UTC, such as `"sun:05:00-sun:06:00"` |
| `auto_minor_version_upgrade` | `True` by default |
| `copy_tags_to_snapshot`, `deletion_protection`, `enable_iam_database_authentication` | `False` by default |
| `enable_cloudwatch_logs_exports` | For PostgreSQL, `"postgresql"`, `"upgrade"` and `"iam-db-auth-error"`. For MySQL and MariaDB, `"audit"`, `"error"`, `"general"`, `"slowquery"` and `"iam-db-auth-error"` |

- A subnet group needs subnets in two availability zones, also for a database in one zone. castor does not offer a group
  for a local zone, which can have only one subnet.
- `family` is the engine and its major version, such as `"postgres16"`, `"mysql8.4"` or `"mariadb11.4"`. castor does not
  know the names of the `parameters`, because they differ between versions. Their values are strings.
- `allocated_storage` is from 20 to 65536, and at least 100 for `io1` and `io2`.
- `io1` and `io2` need `iops`, from 1000 to 256000. The least is 1 for each 2 GiB, also of
  `max_allocated_storage`. The most for each GiB is 50 for `io1` and 1000 for `io2`.
- `gp3` takes `iops` and `storage_throughput` only from 400 GiB. `iops` is from 12000 to 64000, and at most 500 for each
  GiB. `storage_throughput` is from 500 to 4000, and needs 4 `iops` for each MiB per second.
- `gp2` takes neither `iops` nor `storage_throughput`.
- Each window has 30 minutes or more, and the two cannot overlap.
- MySQL and MariaDB need more `storage_throughput` for many `iops`, such as 625 for 40000. castor does not check this.
- castor does not check that the engine has the version, that the region has the class, or that the engine allows the
  name in `master_username`. AWS refuses some names, which the engine keeps for itself.

## DNS records

The `name` of a record is the whole name, such as `www.example.com`, and not only `www`. It must be the
name of the zone, or end with a dot and that name. A record with an `alias_target` answers with the addresses of a load
balancer:

```python
zone = aws_route53_hosted_zone(name = "example.com", account = production)
aws_route53_record_set(
    hosted_zone  = zone,
    name         = "www.example.com",
    type         = "A",
    alias_target = AliasTarget(load_balancer = balancer),
)
aws_route53_record_set(
    hosted_zone      = zone,
    name             = "example.com",
    type             = "TXT",
    ttl              = 300,
    resource_records = ['"v=spf1 -all"'],
)
```

The types are `A`, `AAAA`, `CAA`, `CNAME`, `MX`, `NS`, `SRV` and `TXT`. AWS needs the quotes inside a `TXT` value.

- `aws_route53_hosted_zone` is a public hosted zone.
- A name can have lowercase letters, digits, hyphens and underscores. It can start with `*.`, except for the type
  `NS`.
- `alias_target` is only for the type `A`. `AliasTarget` also takes `evaluate_target_health`, which is `False` by
  default.
