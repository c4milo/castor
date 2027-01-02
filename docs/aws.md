# AWS resources

This page has the arguments and the rules of each function in the module `aws`. The [README](../README.md) shows how to run a file.

Only the functions are in the module. Write a record or a type without `aws.`, such as `Ingress` or `Vpc`.

## Accounts and regions

Two functions say where the resources belong. They declare no resource, and castor never creates an account:

```python
production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")
```

- The `id` of an account has 12 digits. Its `name` appears only in the files and in castor's messages.
- `role_name` is optional. It is the name of an IAM role in the account, which castor assumes before it sends a request
  for the account. For a role with a path, write the path first: `deploy/castor` is the role `castor` with the path
  `/deploy/`. If the credentials that castor starts with are already of that role, castor uses them.
- Without `role_name`, the credentials that castor starts with must belong to the account.
  [The README](../README.md#connect-to-each-account) says where castor gets them.
- A second call with the same values gives the same account or region.
- One account cannot have regions of two partitions, such as `us-east-1` and `cn-north-1`.

castor knows the regions and the last availability zone of each one from the table in
[src/aws/region.zig](../src/aws/region.zig), and refuses any other. When AWS opens a region or a zone, add it to the table.
castor checks less in two cases:

- Some regions, such as those of China and GovCloud, have no last zone in the table. castor then accepts every letter
  from `a` to `z`.
- For a local zone or a Wavelength zone, castor checks only the form of the name. An elastic IP cannot go to such a zone
  yet. AWS needs a separate kind of address there.

### Sign in with IAM Identity Center

castor does not read the settings of a sign-in, but the AWS CLI can give it the credentials. castor does not call AWS
yet, so this setup is for a later version. It does not work with an emulator: the AWS CLI would send the sign-in to
`AWS_ENDPOINT_URL` too.

```ini
[profile castor]
credential_process = /usr/local/bin/aws configure export-credentials --profile castor-login --format process

[profile castor-login]
sso_session = example
sso_account_id = 222222222222
sso_role_name = example

[sso-session example]
sso_start_url = https://example.awsapps.com/start
sso_region = us-east-1
sso_registration_scopes = sso:account:access
```

Set `AWS_CONFIG_FILE` to the path of this file and `AWS_PROFILE` to `castor`. Then sign in with
`aws sso login --profile castor-login`.

- Put both profiles in one file, because the AWS CLI gets the same `AWS_CONFIG_FILE` from castor. It also gets
  `AWS_PROFILE`, so the command must have `--profile`.
- Write the complete path of `aws`. The command `which aws` prints it.
- Do not set `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` or `AWS_WEB_IDENTITY_TOKEN_FILE`. castor takes those
  credentials first. It also takes the keys of the profile `castor` in `AWS_SHARED_CREDENTIALS_FILE` first.
- Without `role_name`, the account in the file must be that of `sso_account_id`.

## Functions

In these tables, a `?` marks an optional argument. A `*` marks a resource that also takes `tags`, a dict of strings.
A resource can have 46 tags, because AWS allows 50. castor keeps three for
[its own tags](projects.md#the-tags), and one for later. A file cannot set a key that starts with `aws:` or `castor:`. castor does not set the tag
`Name`, which the console of AWS shows as the name of a resource. To set it, give it in `tags` like any other tag.

An argument that names another resource takes the result of its function, and not an ID. For a resource that the files do
not declare, use a [data source](#data-sources).

Most names are those of the resource types and properties of AWS CloudFormation, with underscores: `AWS::EC2::VPCEndpoint`
is `aws.vpc_endpoint`, and `MapPublicIpOnLaunch` is `map_public_ip_on_launch`. [src/resources/aws/aws.zig](../src/resources/aws/aws.zig) lists the names that differ.

### Networks

| Function | Arguments |
| --- | --- |
| `aws.vpc` * | `name`, `region`, `cidr_block`, `enable_dns_support?`, `enable_dns_hostnames?` |
| [`aws.vpc_cidr_block`](#more-blocks-and-ipv6) | `vpc`, and either `cidr_block` or `amazon_provided_ipv6_cidr_block = True` |
| `aws.subnet` * | `name`, `vpc`, `cidr_block`, `availability_zone`, `map_public_ip_on_launch?`, [`ipv6_cidr_block_index?`, `assign_ipv6_address_on_creation?`](#more-blocks-and-ipv6) |
| `aws.internet_gateway` * | `name`, `region` |
| [`aws.egress_only_internet_gateway`](#more-blocks-and-ipv6) * | `name`, `vpc` |
| `aws.vpc_gateway_attachment` | `vpc`, and either `internet_gateway` or `vpn_gateway` |
| `aws.nat_gateway` * | `name`, `subnet`, `eip` |
| `aws.route_table` * | `name`, `vpc` |
| `aws.route` | `route_table`, and one [destination and one target](#routes) |
| `aws.subnet_route_table_association` | `subnet`, `route_table` |
| [`aws.vpc_peering_connection`](#connections-between-vpcs) * | `name`, `vpc`, `peer_vpc` |
| [`aws.transit_gateway`](#connections-between-vpcs) * | `name`, `region`, `description?`, `amazon_side_asn?`, [`default_route_table_association?`, `default_route_table_propagation?`](#route-tables-of-a-transit-gateway) |
| `aws.transit_gateway_attachment` * | `name`, `transit_gateway`, `vpc`, `subnets` |
| [`aws.transit_gateway_route_table`](#route-tables-of-a-transit-gateway) * | `name`, `transit_gateway` |
| `aws.transit_gateway_route_table_association` | `transit_gateway_route_table`, and either `transit_gateway_attachment` or `vpn_connection` |
| `aws.transit_gateway_route_table_propagation` | `transit_gateway_route_table`, and either `transit_gateway_attachment` or `vpn_connection` |
| `aws.transit_gateway_route` | `transit_gateway_route_table`, `destination_cidr_block`, and one of `transit_gateway_attachment`, `vpn_connection` and `blackhole = True` |
| [`aws.customer_gateway`](#vpn-connections) * | `name`, `region`, `ip_address`, `bgp_asn?`, `device_name?` |
| [`aws.vpn_gateway`](#vpn-connections) * | `name`, `region`, `amazon_side_asn?` |
| [`aws.vpn_connection`](#vpn-connections) * | `name`, `customer_gateway`, either `vpn_gateway` or `transit_gateway`, and the [optional arguments](#options-of-a-vpn-connection) |
| `aws.vpn_connection_route` | `vpn_connection`, `destination_cidr_block` |
| `aws.vpc_endpoint` * | `name`, `vpc`, `vpc_endpoint_type?`, `service_name` or `service`, and the arguments of its [type](#vpc-endpoints) |
| [`aws.vpc_endpoint_service`](#vpc-endpoints) * | `name`, `network_load_balancers`, `acceptance_required?` |
| `aws.vpc_endpoint_service_permissions` | `service`, `allowed_principals` |
| `aws.security_group` * | `name`, `vpc`, `description`, [`ingress`, `egress`](#security-group-rules) |
| [`aws.prefix_list`](#prefix-lists) * | `name`, `region`, `address_family`, `max_entries`, `entries` |
| [`aws.network_acl`](#network-acls) * | `name`, `vpc` |
| [`aws.network_acl_entry`](#network-acls) | `network_acl`, `rule_number`, `protocol`, `rule_action`, `egress?`, either `cidr_block` or `ipv6_cidr_block`, `from_port?`, `to_port?` |
| `aws.subnet_network_acl_association` | `subnet`, `network_acl` |
| [`aws.dhcp_options`](#dhcp-options) * | `name`, `region`, `domain_name_servers`, `domain_name?`, `ntp_servers?`, `netbios_name_servers?`, `netbios_node_type?`, `ipv6_address_preferred_lease_time?` |
| `aws.vpc_dhcp_options_association` | `vpc`, `dhcp_options` |
| [`aws.flow_log`](#flow-logs) * | `name`, one [source](#flow-logs), `traffic_type?`, either `log_destination`, or `log_group_name` and `deliver_logs_permission`, `max_aggregation_interval?` |

### Instances and volumes

| Function | Arguments |
| --- | --- |
| [`aws.ebs_snapshot`](disk_images.md) * | `name`, `region`, `disk_image` |
| [`aws.image`](disk_images.md) * | `name`, `snapshot`, `uefi_data?` |
| `aws.instance` * | `name`, `subnet`, either `image` or `image_id`, `instance_type`, `security_groups`, `iam_instance_profile?`, `user_data?`, `disable_api_termination?` |
| `aws.eip` * | `name`, `region`, `instance?` |
| `aws.eip_association` | `eip`, `network_interface` |
| `aws.network_interface` * | `name`, `subnet`, `security_groups`, `description?`, `private_ip_address?`, `source_dest_check?` |
| `aws.network_interface_attachment` | `network_interface`, `instance`, `device_index`, `delete_on_termination?` |
| `aws.volume` * | `name`, `region`, `availability_zone`, `size` in GiB, `volume_type?`, `iops?`, `throughput?`, `encrypted?` |
| `aws.volume_attachment` | `volume`, `instance`, `device` |
| `aws.launch_template` * | `name`, `region`, either `image` or `image_id`, `instance_type`, `security_groups`, `iam_instance_profile?`, `user_data?` |
| `aws.auto_scaling_group` * | `name`, `launch_template`, `subnets`, `min_size`, `max_size`, `desired_capacity?`, `target_groups?`, `health_check_type?`, `health_check_grace_period?` |

`image` is an AMI that a file declares with `aws.image`. `image_id` is the ID of any other AMI, such as
`ami-0123456789abcdef0`. [Disk images and AMIs](disk_images.md) explains how to make an AMI.

`iops` is for the volume types `gp3`, `io1` and `io2`, and the last two need it. `throughput`, in MiB per second, is
only for `gp3`.

`user_data` is a text of 16 KiB or less that sets up the instance. Put no secret in it, because each person who may
describe the instance, and each program on the instance, can read it. On most Linux images, a program with the name
cloud-init uses the text when the instance starts for the first time. The first line says what the text is: `#!/bin/sh`
starts a script, and `#cloud-config` starts settings in YAML. castor refuses two mistakes at the start of the text:

- `# cloud-config`, with white space after the `#`. cloud-init ignores the whole text.
- White space or a line break before `#!`. Linux runs a script only when `#!` is at the start of the text. Write `#!`
  directly after the opening `"""`, because a new line there puts a line break before it.

[`cloud_config`](cloud_config.md) writes the settings for you and checks their names and values.
[examples/web_servers.star](../examples/web_servers.star) uses it for two web servers, and
[examples/network_interface.star](../examples/network_interface.star) has `#cloud-config` text written by hand.

castor accepts every other first line, because some images take another format, such as TOML on Bottlerocket.

`castor show` prints the text in full. With `user_data = mask("...")`, it prints `(masked)`. The text is still in the
file, in git and at AWS, so this does not make `user_data` a safe place for a secret.
[Keep a value out of the output](functions.md#keep-a-value-out-of-the-output) explains `mask`.

AWS makes the first network interface of an instance, with the `device_index` 0. An `aws.network_interface` is one more:

```python
router = aws.network_interface(
    name              = "router",
    subnet            = subnet,
    security_groups   = [group],
    source_dest_check = False,
)
aws.network_interface_attachment(network_interface = router, instance = server, device_index = 1)
aws.eip_association(eip = address, network_interface = router)
```

[examples/network_interface.star](../examples/network_interface.star) uses them for a server that keeps its addresses when
you replace it. These rules apply:

- The subnets of the network interface and of the instance must be in the same availability zone.
- `private_ip_address` must be in the block of the subnet, and cannot be one of its first four addresses or the last one.
  Without it, AWS chooses an address. Two network interfaces of one subnet cannot have the same address.
- `device_index` is 1 or more, and each network interface of an instance has a different one.
- A network interface can have only one `aws.network_interface_attachment` and one `aws.eip_association`.
- `source_dest_check` is `True` by default. Set it to `False` for an instance that forwards traffic, such as a router or a
  NAT instance. A [route](#routes) can then lead to the network interface.
- The operating system must set up the second network interface and its routes. Amazon Linux does this by itself. Put the
  second interface in another subnet than the first one. If both are in one subnet, the instance can send the answers
  through the wrong interface.
- An `aws.eip` with an `instance` belongs to the first network interface of that instance. To give the address to an
  `aws.network_interface`, leave out `instance` and use `aws.eip_association`.
- The number of network interfaces that an instance can have depends on its type. castor does not check it.

### Container images

| Function | Arguments |
| --- | --- |
| `aws.ecr_repository` * | `name`, `region` |
| `aws.ecr_image` | `repository`, `oci_image` |

`aws.ecr_repository` is a repository of Amazon ECR, the registry of AWS for container images. Its `name` has 2 to 256
characters: lowercase letters and digits, with `.`, `_`, `__`, hyphens or `/` between them, such as `shop/web`.

`aws.ecr_image` is an [OCI image](images.md) of the file in a repository. castor tells the images of a repository apart by
their digests. So the file cannot declare two images with the same digest in one repository, although `oci_image` gives them
different names. [examples/container_registry.star](../examples/container_registry.star) puts one image in two regions.

castor does not push an image yet, and `castor apply --dry-run` does not compare the two functions with AWS. ECR gives an
image no AWS tags, so `aws.ecr_image` has no argument `tags`.

### Load balancers and DNS

| Function | Arguments |
| --- | --- |
| `aws.load_balancer` * | `name`, `type`, `scheme`, `subnet_mappings`, `security_groups`, `load_balancer_attributes?` |
| `aws.target_group` * | `name`, `vpc`, `protocol`, `port`, `protocol_version?`, `targets?`, `target_group_attributes?`, and the [health check](#load-balancers) |
| `aws.listener` | `load_balancer`, `port`, `protocol`, `certificate_arn?`, `ssl_policy?`, and one [action](#listeners-and-rules) |
| `aws.listener_rule` | `listener`, `priority`, `conditions`, and one [action](#listeners-and-rules) |
| [`aws.route53_hosted_zone`](#hosted-zones) * | `name`, `account`, `vpcs?` |
| `aws.route53_record_set` | `hosted_zone`, `name`, `type`, and either `ttl` and `resource_records`, or `alias_target` |

### Databases

| Function | Arguments |
| --- | --- |
| `aws.db_subnet_group` * | `name`, `description`, `subnets` |
| `aws.db_parameter_group` * | `name`, `region`, `family`, `description`, `parameters?` |
| `aws.db_instance` * | `name`, `engine`, `engine_version`, `db_instance_class`, `allocated_storage` in GiB, `db_subnet_group`, `vpc_security_groups`, `master_username`, and the optional arguments [below](#rds-databases) |

### Storage and access

| Function | Arguments |
| --- | --- |
| `aws.s3_bucket` * | `name`, `region`, `versioning?`, and the [settings of the bucket](#buckets) |
| `aws.s3_bucket_policy` | `bucket`, `statements` |
| [`aws.s3_object`](#iso-images-in-a-bucket) | `bucket`, `iso_image`, `prefix?` |
| `aws.secrets_manager_secret` * | `name`, `region`, `description?`, `kms_key_id?`, `secret_string?` |
| `aws.iam_role` * | `name`, `account`, `assume_role_policy`, `policies?`, `managed_policies?`, `managed_policy_arns?`, `path?`, `description?`, `max_session_duration?`, `permissions_boundary?`, `permissions_boundary_arn?` |
| `aws.iam_managed_policy` | `name`, `account`, `statements`, `path?`, `description?` |
| `aws.iam_instance_profile` | `name`, `role`, `path?` |
| `aws.iam_oidc_provider` * | `name`, `account`, `url`, `client_id_list?`, `thumbprint_list?` |
| `aws.iam_saml_provider` * | `name`, `account`, `saml_metadata_document` |

castor has no function for an IAM user, a group or an access key. An access key works until somebody deletes it. Give a
program or a person a role instead, whose credentials end after 12 hours at most.

`aws.secrets_manager_secret` takes no plain text as `secret_string`, because each person who can read the file could read
the secret too. It takes a value from an [encrypted file](secrets.md):

```python
aws.secrets_manager_secret(
    name          = "shop/payment-key",
    region        = virginia,
    secret_string = encrypted_secret(file = "secrets.json", names = ["payment_provider", "api_key"]),
)
```

For a secret with several fields, such as the login of a database, encrypt the whole JSON text as one value:
`castor secrets set secrets.json database < login.json`. Then delete `login.json`.

castor cannot create or change a secret yet. It checks that the file has an encrypted string at these names, and it does
not decrypt or send it. Set the value with the AWS CLI or the console, even if the file has `secret_string`.

`kms_key_id` is the ID, the ARN or the alias of a KMS key in the same region. Without it, AWS uses its own key, and then no
other account can read the secret.

To let a role read the secret, give its ARN to a statement. AWS adds a hyphen and six characters to the name:
`arn:aws:secretsmanager:us-east-1:222222222222:secret:shop/payment-key-??????`.

castor can print any plain text of a file, even the value of an argument with the name `password` or `api_key`.
[A text in a file is public](secrets.md#a-text-in-a-file-is-public) has the rule.

## Data sources

A data source is a resource that the files use and do not declare, such as a VPC that another team owns. castor never
changes it:

```python
network = aws.data.vpc(region = virginia, tags = {"team": "network", "stage": "production"})
subnet = aws.data.subnet(region = virginia, id = "subnet-0a1b2c3d4e5f60718")

web = aws.security_group(
    name        = "web",
    vpc         = network,
    description = "The web servers",
    ingress     = [Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")],
    egress      = [],
)
```

| Function | Arguments |
| --- | --- |
| `aws.data.vpc` | `region`, either `id` or `tags`, `cidr_block?` |
| `aws.data.subnet` | `region`, either `id` or `tags`, `vpc?`, `cidr_block?`, `availability_zone?` |
| `aws.data.security_group` | `region`, either `id` or `tags`, `vpc?` |

The result has the type of the declared resource, so `network` can go where the result of `aws.vpc` can.
[examples/shared_network.star](../examples/shared_network.star) has a complete file.

- `id` or `tags` selects the resource. Exactly one resource must match. With `tags`, it must have each of these tags with
  exactly this value, and it can have others. The tags `Name`, `castor:project` and `castor:name`, and tags
  such as `aws:cloudformation:stack-name`, work too.
- Everyone who can add tags in the account can change what `tags` selects. Use `id` when that is a risk.
- For a VPC or a subnet that another account shares with yours, use `id`. AWS does not show you the tags of the owner.
- The optional arguments say what you expect. castor compares each one with the value that AWS has, and refuses the file
  when they differ.
- `vpc` takes only the result of `aws.data.vpc`. Without it, castor reads the VPC of the subnet or of the security group.
- A file cannot read a value of a data source in its own code yet, such as the block of the VPC.
- A data source must not match a resource that the files declare. castor finds this after the read, by the
  tags `castor:project` and `castor:name`. Use the result of the function that declares the resource.
- These functions change a VPC or a subnet, so they refuse one that castor only reads: `aws.vpc_cidr_block`,
  `aws.vpc_dhcp_options_association`, `aws.vpc_gateway_attachment`, `aws.subnet_route_table_association` and
  `aws.subnet_network_acl_association`.
- In a VPC that another account shares, only the owner can add subnets, route tables, network ACLs, gateways, endpoints,
  peering connections, attachments to transit gateways, private zones, and flow logs of the VPC or of a subnet. castor
  refuses these after it has read the owner.

### When castor reads them

`castor show` reads nothing, so it needs no credentials. It shows the values that the file gives, the checks that wait
for the read, and the checks that castor never does:

```text
aws.subnet "web"  # web.star:5
    vpc                             = aws.data.vpc "vpc-0a1b2c3d4e5f60718"
    cidr_block                      = "10.1.0.0/24"
    ...
    not checked yet: cidr_block, which needs cidr_block of aws.data.vpc "vpc-0a1b2c3d4e5f60718"
    not checked: cidr_block, because castor does not read the other subnets of aws.data.vpc "vpc-0a1b2c3d4e5f60718"
    not checked yet: vpc, which needs owner of aws.data.vpc "vpc-0a1b2c3d4e5f60718"
```

`castor apply --dry-run` runs the files, reads the data sources, and runs the files again with the values. The second
run does the checks that are `not checked yet`. castor does not print the output of `print` again. It saves no value, so
the next command reads again. `castor apply --dry-run` reads only from an emulator today.

The `cidr_block` of an `aws.data.vpc` lets `castor show` check a subnet inside this block. For a subnet outside it, the
check waits, because the VPC can have more blocks.

castor does not read what else is in the VPC, such as its other subnets, its internet gateway or its peering connections.
`not checked: ...` in the output names an argument that needs one of them. AWS checks it when it makes the resource. AWS
can find other conflicts too, such as a security group that has the same name in this VPC.

When castor can read from AWS, it will need these permissions, for the types that the files use:

| Data source | Actions |
| --- | --- |
| `aws.data.vpc` | `ec2:DescribeVpcs` |
| `aws.data.subnet` | `ec2:DescribeSubnets` and `ec2:DescribeVpcs` |
| `aws.data.security_group` | `ec2:DescribeSecurityGroups` and `ec2:DescribeVpcs` |

castor also needs `ec2:DescribeVpcAttribute` when a check needs the attributes for DNS of the VPC. A private zone and an
endpoint with private DNS have such a check.

In the output of `castor apply --dry-run`, each data source has the sign `←`, its ID and its tags from the file. When
another account shares the resource, the line also has the `owner`. With `--json`, castor prints all the values.

A resource does not wait for a data source, so the member `after` of `--json` never has one.

## Defaults and required arguments

castor differs from the defaults of AWS in these cases:

- `aws.volume` has the type `gp3` and is encrypted, unless the file says otherwise.
- `aws.db_instance` is encrypted and has the storage type `gp3`, unless the file says otherwise.
- `aws.db_instance` needs `engine_version`. Without it, AWS chooses a version, and that choice changes with time.
- `aws.vpc_endpoint` with the type `"Interface"` needs a security group. Without one, AWS uses the default group of the VPC.
- `aws.security_group` needs `egress`. Without it, AWS lets all traffic out.
- `aws.dhcp_options` needs `domain_name_servers`. Without them, the instances can have no DNS.
- `aws.load_balancer` needs `type` and `scheme`. Without them, AWS makes a public application load balancer.
- `aws.listener` with the protocol `"HTTPS"` or `"TLS"` has the `ssl_policy` that AWS recommends,
  `ELBSecurityPolicy-TLS13-1-2-Res-PQ-2025-09`. The default of the API is `ELBSecurityPolicy-2016-08`, which allows
  TLS 1.0.
- `aws.instance`, `aws.launch_template`, `aws.network_interface`, `aws.db_instance` and `aws.load_balancer` need a
  security group. Without one, AWS gives a network load balancer none, and the others the default group of the VPC.
- `aws.network_interface_attachment` has `delete_on_termination = True`, as in CloudFormation: AWS deletes the network
  interface when it terminates the instance. The default of the EC2 API is `False`.

castor keeps these defaults of AWS, which are weak for production:

- `aws.db_instance` has `deletion_protection = False` and `backup_retention_period = 1`.
- `aws.vpn_connection` has `pre_shared_key_storage = "Standard"`, and its tunnels also accept old algorithms, such as
  SHA-1. Set the algorithms in [`VpnTunnelOptionsSpecification`](#options-of-a-vpn-connection), and the storage as in
  [Pre-shared keys](#pre-shared-keys).

## Names

`castor apply --dry-run` finds a resource by the tags `castor:project`, which has the name of the
[project](projects.md), and `castor:name`, which has the `name` from the file. It finds a resource without tags, such as a
route, by what identifies it at AWS. In one project, two resources of one function cannot have the same `name` in one
region, with these exceptions:

- The name of an IAM resource or a public hosted zone must be unique in the account, because it has no region. This
  includes the `name` of an OIDC provider, which is only a tag at AWS. AWS identifies that provider by its URL.
- A private hosted zone can have the name of a public one, or of a private one that has none of its VPCs.
- The name of a bucket must be unique in all regions and accounts.
- In one hosted zone, two record sets can have the same name when their types differ and neither is a `CNAME`. Record
  sets in different zones can also have the same name.

For security groups, RDS, and the roles, managed policies and instance profiles of IAM, `Web` and `web` are the same name.

`castor apply --dry-run` first asks each region of the files for the tags `castor:project` of the project, with
`ec2:DescribeTags`. Then it lists only the types that the files declare in that region, and the types that have a
resource of the project. So the credentials need `ec2:DescribeTags`, and the action that lists each of these types, such as `ec2:DescribeVpcs`. Some types
need more actions:

| Resource | More actions |
| --- | --- |
| `aws.vpc` | `ec2:DescribeVpcAttribute` |
| `aws.security_group` | `ec2:DescribeSecurityGroupRules` |
| `aws.instance` | `ec2:DescribeInstanceAttribute` |
| `aws.prefix_list` | `ec2:GetManagedPrefixListEntries` |
| `aws.vpc_endpoint_service_permissions` | `ec2:DescribeVpcEndpointServicePermissions` |
| `aws.transit_gateway_route_table_association` | `ec2:DescribeTransitGatewayAttachments` |
| `aws.transit_gateway_route_table_propagation` | `ec2:GetTransitGatewayRouteTablePropagations` |
| `aws.transit_gateway_route` | `ec2:SearchTransitGatewayRoutes` |

## Adopt a resource that exists

[`castor adopt`](adopt.md) prints the code for resources that exist, with these calls. You can also write them
yourself. `adopt` says which resource of AWS a declared one is:

```python
web = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
adopt(resource = web, id = "vpc-0a1b2c3d4e5f60718")
```

`castor apply --dry-run` then finds the VPC by this ID, and reports that the tags `castor:project` and
`castor:name` are missing. `castor apply` without `--dry-run` refuses the file until the resource has these tags. When it
has them, the call does nothing, and you can delete it.

`resource` is one of these: `aws.vpc`, `aws.subnet`, `aws.internet_gateway`, `aws.egress_only_internet_gateway`, `aws.eip`,
`aws.nat_gateway`, `aws.route_table` and `aws.security_group`. The ID of an `aws.eip` is its allocation ID, such as
`eipalloc-0a1b2c3d4e5f60718`. A resource without tags, such as a route, needs no `adopt`.

castor stops with an error in these cases:

- The region has no resource of this type with the ID.
- The resource belongs to another account, which shares it with yours. For a VPC, a subnet or a security group, use a
  [data source](#data-sources).
- The resource has a tag `castor:project` with another project, so another file manages it.
- The resource has a tag `castor:name` with another name.
- The resource has a tag `castor:source` with the path of another file.
- The resource is a security group without the tag `castor:name`, and its name at AWS is that of another group in the file.
- Another resource of the type has the tags `castor:project` and `castor:name` with this project and name.

A missing tag alone is no error.

## Order of the calls

Six things need an earlier call of `aws.vpc_gateway_attachment` with an `internet_gateway` for their VPC, because AWS
refuses them without it:

- a NAT gateway
- a public load balancer
- an `aws.db_instance` with `publicly_accessible = True`
- an `aws.eip` with an `instance`
- an `aws.eip_association`
- a route to an internet gateway

These also need an earlier call:

- A route to a virtual private gateway needs the `aws.vpc_gateway_attachment` with that `vpn_gateway`.
- A route to a transit gateway needs the `aws.transit_gateway_attachment` of its VPC.
- A route to a part of its own VPC needs the `aws.subnet` with exactly that block.
- A subnet in an additional IPv4 block of its VPC needs the `aws.vpc_cidr_block` with that block.
- A subnet with `ipv6_cidr_block_index` needs the `aws.vpc_cidr_block` with the IPv6 block of its VPC.
- A security group rule that names a group of another VPC needs the `aws.vpc_peering_connection` between the two.
- An interface endpoint for S3 with `private_dns_enabled = True` needs the gateway endpoint for S3 in its VPC.

A resource waits for the resources that its arguments name, and for the calls above. `castor apply --dry-run --json`
prints them in [`after`](json.md#differences), and leaves out those that are the same in the emulator.

castor makes some resources wait for other calls too, when these are earlier in the file. It does not refuse a file
without them:

- `aws.instance` and `aws.auto_scaling_group` wait for the network of their subnets: the routes, the network ACL with its
  entries, and the DHCP options and endpoints of the VPC. When a route leads to a NAT gateway, they also wait for the
  network of its subnet. When a subnet has `map_public_ip_on_launch = True`, they wait for the internet gateway. AWS
  starts an instance without all this, but then its `user_data` can fail.
- `aws.vpc_endpoint` with a `service` waits for the `aws.vpc_endpoint_service_permissions` of the service. AWS refuses an
  endpoint from an account that the service does not allow.
- `aws.vpc_cidr_block` and `aws.vpc_peering_connection` wait for the earlier `aws.vpc_cidr_block` calls of their VPCs,
  because AWS compares the blocks.
- `aws.route` to a `network_interface` waits for the `aws.network_interface_attachment`. AWS drops the traffic of the route
  without it.
- `aws.s3_bucket` with a `logging_configuration`, and `aws.flow_log` with a `log_destination`, wait for the
  `aws.s3_bucket_policy` of the bucket that gets the logs. The policy lets AWS write them. Read the warning in
  [Flow logs](#flow-logs) first.

castor cannot see an order that only a text shows, such as the ARN of a role in a policy. When a resource needs a
replacement, `castor apply --dry-run` does not show yet that the resources inside it, such as the subnets of a VPC, need
one too.

## Create resources

`castor apply` creates these resources in an emulator, when it does not have them yet:

| Function | What castor cannot create yet |
| --- | --- |
| `aws.vpc`, `aws.internet_gateway`, `aws.nat_gateway` | |
| `aws.subnet` | One with `ipv6_cidr_block_index` |
| `aws.vpc_gateway_attachment` | One with `vpn_gateway` |
| `aws.eip` | One with `instance` |
| [`aws.ebs_snapshot`, `aws.image`](disk_images.md#make-the-ami-with-castor-apply) | |

Each new resource, except `aws.vpc_gateway_attachment`, gets its tags from the file and three tags of castor:
`castor:project`, `castor:name` and `castor:source`. The last one has a digest of the path of the file, and a digest of
the arguments. The second digest leaves out each text that the file gives to [`mask`](functions.md#keep-a-value-out-of-the-output).

The credentials need the permission for each create, and `ec2:CreateTags` for the tags. A snapshot needs
[three permissions of EBS](disk_images.md#make-the-ami-with-castor-apply).

castor creates a resource only after those that it [waits for](#order-of-the-calls), and only when AWS shows them. A VPC, a
subnet, a NAT gateway or an AMI must also have the state `available`, and a snapshot the state `completed`. castor waits up to
15 minutes for a NAT gateway or a snapshot, and up to 3 minutes for each other resource.

These rules apply when a create does not work:

- **AWS refuses it.** castor prints the reason of AWS, and skips each resource that needs this one. It creates all the others,
  and then ends with the exit status 1. It deletes nothing.
- **Each other request would fail too**, for example because the credentials expired. castor creates nothing more in that
  region, and goes on in the other ones.
- **The answer does not arrive.** AWS can have made the resource, and could make a second one if castor sent the request
  again. So castor does not send it again. It looks for the resource by its tags for up to 3 minutes, because AWS can take
  some minutes to show a new resource. If castor does not find it, it says that it does not know.
- **You press Ctrl-C.** castor creates nothing more. It finishes each resource that AWS has already, which takes some seconds,
  but it does not wait for a NAT gateway or a snapshot, and sends no other block of a disk. A second Ctrl-C ends castor at
  once. AWS can then have a resource that castor did not print or did not finish.
- **The terminal closes**, for example because the SSH connection ends. castor stops as it does after Ctrl-C. To let it go on,
  start it with `nohup`.

Correct the cause, and then run `castor apply` again. It finds by its tags what AWS has, waits for a NAT gateway that is not
available yet, sends the whole disk of a snapshot that is not complete, and creates the rest.

Sometimes castor does not know whether AWS made a resource: after a lost answer, a second Ctrl-C or a crash. AWS may not show
the resource yet, and the next run would create a second one. To prevent this, give the project a
[state](projects.md#the-state). castor then looks for the resource first. Without a state, wait some minutes before the next run.

One case needs your help: castor sets some arguments of a new VPC or subnet with another request, such as
`enable_dns_hostnames` and `map_public_ip_on_launch`. If that request fails, the next `castor apply` refuses the file, because
castor cannot change a resource yet. Set the argument with the AWS CLI, or delete the resource.

Do not run castor twice at the same time for one project, because both runs would create the resources. With a
[state](projects.md#the-state), the second run from the same root folder stops at once. castor has no lock for two
copies of the files yet.

## Request limits

AWS refuses requests when an account sends too many. EC2 counts them for each account, region and operation. Most
operations that read allow 100 requests at once, and then 20 in each second. Other tools of the account use the same
limits, so castor takes only half of them: 50 requests at once, and then 10 in each second. For a request that creates or
changes something, half of the limit is 25 requests at once, and then 5 in each 2 seconds. For `CreateNatGateway`, it is 5
requests at once, and then 1 in each 2 seconds.

The EBS direct APIs take 1000 blocks of a disk in each second from an account in a region, and more in some regions. castor
sends 500 at most. It sends them one after the other, so the real rate is lower. To start or to end a
snapshot, AWS takes 10 requests in each second, and castor sends 5 at most.

castor sends requests only to an emulator today. It uses the same limits there.

castor asks for many resources with one request where AWS allows that. Some settings need a request of their own for each
resource. For example, each instance needs two `DescribeInstanceAttribute` requests, so 100 instances in one region take
at least 15 seconds.

`castor apply --dry-run` ends with the number of requests. Another attempt of the same request does not count. When a
limit makes the run longer, the next line has the least time of a run, and the operation that needs this time:

```text
213 requests to AWS
At least 15 seconds: castor uses half of the limit of DescribeInstanceAttribute
```

castor computes this time from the limits, so it is the same for each run with the same resources. The real time is
longer. When all the waits of a comparison for limits are longer than 2 seconds together, castor says so on the standard error.
It says so again after about 5 more seconds of waiting:

```text
castor: waiting for the limit of DescribeInstanceAttribute in us-east-1. 130 requests sent
```

castor sends a request up to 5 times when AWS refuses it because of a limit, when AWS cannot answer, when the connection
breaks, or when no byte of the answer comes for 30 seconds. Between two attempts, it waits for a random time. The
longest possible wait doubles after each attempt. After AWS refuses a request because of a limit, castor also sends that
operation more slowly for a while:

```text
castor: AWS refused DescribeInstanceAttribute in us-east-1. Attempt 3 of 5 in 2 seconds
```

After a create whose answer does not arrive, castor sends the request again only if AWS can recognize it, as with
`CreateNatGateway`. [Create resources](#create-resources) says what castor does for the other ones.

After the last attempt, castor stops with an error that names the operation. Only `castor apply` without `--dry-run` goes
on: it tries again for up to 3 minutes, and then creates what does not need the resource. If the error says that the account sent too
many requests, another tool probably uses the limit. Run castor again when that tool is done.

Two runs of castor in one account and region do not know of each other. Together they can use the whole limit. Then a
third run, or another tool, can make AWS refuse requests.

The numbers come from [Request throttling for the Amazon EC2
API](https://docs.aws.amazon.com/AWSEC2/latest/APIReference/throttling.html). AWS can give your account other limits, but
castor always uses half of the published ones.

## More blocks and IPv6

`aws.vpc_cidr_block` gives a VPC one more IPv4 block, or an IPv6 block:

```python
aws.vpc_cidr_block(vpc = vpc, cidr_block = "10.8.0.0/16")
aws.vpc_cidr_block(vpc = vpc, amazon_provided_ipv6_cidr_block = True)
aws.subnet(
    name                  = "web-a",
    vpc                   = vpc,
    cidr_block            = "10.0.0.0/24",
    availability_zone     = "us-east-1a",
    ipv6_cidr_block_index = 0,
)
```

[examples/ipv6_network.star](../examples/ipv6_network.star) uses them for a network with private subnets.

These rules apply to an IPv4 block:

- It cannot overlap another block of the VPC, or a block of a VPC with a peering connection to it.
- No route of the VPC can lead to the block or to a part of it.
- A block in `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16` or `198.19.0.0/16` needs a first block in the same range. The
  first block is that of `aws.vpc`.
- It cannot be inside `172.31.0.0/16`. When the VPC has a block inside `10.0.0.0/15`, it cannot be inside `10.0.0.0/16`.
- A subnet in the block needs the call of `aws.vpc_cidr_block` before its own.
- A VPC can have 50 IPv4 blocks. AWS allows five, until you ask it for more.
- A VPC that asked for a peering connection can get no more blocks until the other side accepts the connection.

These rules apply to an IPv6 block:

- AWS chooses the block, which is a /56, so a file cannot name it. castor offers one IPv6 block for each VPC.
- `ipv6_cidr_block_index` is the number of a /64 block in it, from 0 to 255, and each subnet has a different one.
- `assign_ipv6_address_on_creation = True` gives each new network interface in the subnet an IPv6 address.
- A subnet in a local zone or a Wavelength zone cannot have an IPv6 block yet.
- An IPv6 address is public. To let servers open connections to the internet and accept none, lead their IPv6 traffic to
  an `aws.egress_only_internet_gateway`. A VPC can have only one of these gateways.

`castor apply --dry-run` does not show a block that no file declares, because the blocks have no tags.

## Routes

Each `aws.route` has exactly one of these destinations:

| Argument | Which traffic the route is for |
| --- | --- |
| `destination_cidr_block` | Traffic to an IPv4 block |
| `destination_ipv6_cidr_block` | Traffic to an IPv6 block |
| `destination_prefix_list` | Traffic to each block of an [`aws.prefix_list`](#prefix-lists) |
| `destination_prefix_list_id` | Traffic to each block of a prefix list that no file declares |

It also has exactly one of these targets:

| Argument | Where the traffic goes |
| --- | --- |
| `internet_gateway` | To the internet, through a gateway that is attached to the VPC |
| `egress_only_internet_gateway` | To the internet, through a gateway that lets no connection in. Only for IPv6 |
| `nat_gateway` | To the internet, through a NAT gateway in the VPC. For IPv6, only traffic to `64:ff9b::/96`, the block that NAT64 uses to reach IPv4 addresses. castor does not allow it with an `aws.prefix_list` of IPv6 blocks |
| `network_interface` | To an instance in the VPC that forwards traffic. The network interface needs `source_dest_check = False` |
| `vpc_peering_connection` | To the other VPC of the connection |
| `transit_gateway` | To the VPCs and the VPN connections that are attached to the gateway |
| `vpc_endpoint` | To the firewall behind an endpoint of the type `"GatewayLoadBalancer"`. AWS allows no prefix list as the destination |
| `vpn_gateway` | To the network behind a [VPN connection](#vpn-connections), through a virtual private gateway that is attached to the VPC. Such a connection carries only IPv4 traffic |

These rules apply to `destination_cidr_block`:

- It cannot be a block of the VPC, because each route table has a route for it already.
- It cannot be inside `169.254.168.0/22`, which AWS keeps for its services.
- It can be inside a block of the VPC only when it is exactly the block of a subnet, and the target is a `nat_gateway`,
  a `network_interface` or a `vpc_endpoint`. With one of the last two, such a route can send the traffic between two
  subnets through a firewall.

`destination_ipv6_cidr_block` cannot be inside `fd00:ec2::/32`, which AWS keeps for its services. castor does not know the
IPv6 block of the VPC, so it does not check a route to a part of it.

## Connections between VPCs

Two VPCs cannot reach each other until you connect them. A peering connection joins exactly two VPCs. A transit gateway
joins many, and each VPC needs one attachment to it. Use a transit gateway when each new VPC would need a peering
connection to many others.

```python
peering = aws.vpc_peering_connection(name = "app-database", vpc = app, peer_vpc = database)
aws.route(
    route_table            = app_routes,
    destination_cidr_block = "10.1.0.0/16",
    vpc_peering_connection = peering,
)

hub = aws.transit_gateway(name = "hub", region = virginia)
aws.transit_gateway_attachment(name = "app", transit_gateway = hub, vpc = app, subnets = [app_subnet])
aws.route(route_table = app_routes, destination_cidr_block = "10.2.0.0/16", transit_gateway = hub)
```

[examples/connected_vpcs.star](../examples/connected_vpcs.star) uses both. These rules apply:

- The blocks of two VPCs with a peering connection cannot overlap. Two VPCs can have only one connection.
- `peer_vpc` can be in another region or in another account. The connection belongs to the account and the region of `vpc`.
- A person must accept a peering connection at AWS within 7 days. Before that, it carries no traffic, and a security group
  rule cannot name a group of the other VPC. `castor apply --dry-run` does not show that a
  person must still accept a connection.
- Traffic needs a route in both directions. A peering connection does not lead to a third VPC.
- castor attaches only a VPC in the account and the region of the transit gateway. `subnets` has one subnet for each
  availability zone that uses the gateway, and none in a local zone or a Wavelength zone.
- `amazon_side_asn` is the number that identifies the gateway in BGP, the protocol that a VPN uses to exchange routes. It
  is from 64512 to 65534, or from 4200000000 to 4294967294. The default is 64512, as at AWS.
- All attachments share the default route table of the transit gateway, unless the file declares
  [other route tables](#route-tables-of-a-transit-gateway).

### Route tables of a transit gateway

With the default route table, each network behind a transit gateway can reach every other one. To choose which networks
can reach each other, disable the default route table, and declare others:

```python
hub = aws.transit_gateway(
    name                            = "hub",
    region                          = virginia,
    default_route_table_association = "disable",
    default_route_table_propagation = "disable",
)
table = aws.transit_gateway_route_table(name = "vpcs", transit_gateway = hub)
aws.transit_gateway_route_table_association(
    transit_gateway_route_table = table,
    transit_gateway_attachment  = app_attachment,
)
aws.transit_gateway_route_table_propagation(
    transit_gateway_route_table = table,
    vpn_connection              = office_vpn,
)
aws.transit_gateway_route(
    transit_gateway_route_table = table,
    destination_cidr_block      = "10.100.0.0/15",
    blackhole                   = True,
)
```

- An association says which table the traffic from an attachment follows. An attachment has one table at most. Without a
  table, the transit gateway drops its traffic.
- A propagation adds a route to each network behind the attachment. An attachment can have propagations to many tables.
  A VPN connection with `static_routes_only = True` propagates nothing, so it needs an `aws.transit_gateway_route`.
- `aws.transit_gateway_route` is a static route to an IPv4 or an IPv6 block. With `blackhole = True`, the transit gateway
  drops the traffic to that block. When a static route and a propagated one have the same block, AWS uses the static one.
- An association needs `default_route_table_association = "disable"` in the transit gateway. Without it, AWS puts each
  attachment in the default route table first.
- `vpn_connection` names the attachment of a VPN connection, which AWS makes together with the connection.
- castor has no function for the peering, Connect and multicast features of a transit gateway, and none for its prefix
  lists.

`castor apply --dry-run` does not print an association, a propagation or a route that no file declares, because these
have no tags.

## VPN connections

A site-to-site VPN connects an office or another data center to AWS through two encrypted tunnels. It has a gateway at
each end:

- `aws.customer_gateway` is the device at your end. `ip_address` is its public address.
- At the end of AWS, use an `aws.transit_gateway` to reach many VPCs, or an `aws.vpn_gateway` to reach one VPC. An
  `aws.vpn_gateway` is a virtual private gateway, and it needs an `aws.vpc_gateway_attachment`.

```python
office = aws.customer_gateway(name = "lisbon", region = virginia, ip_address = "192.0.2.1", bgp_asn = 65010)
app_gateway = aws.vpn_gateway(name = "app", region = virginia)
aws.vpc_gateway_attachment(vpc = app, vpn_gateway = app_gateway)
office_vpn = aws.vpn_connection(
    name                   = "lisbon",
    customer_gateway       = office,
    vpn_gateway            = app_gateway,
    static_routes_only     = True,
    pre_shared_key_storage = "SecretsManager",
)
aws.vpn_connection_route(vpn_connection = office_vpn, destination_cidr_block = "192.168.0.0/16")
aws.route(route_table = app_routes, destination_cidr_block = "192.168.0.0/16", vpn_gateway = app_gateway)
```

[examples/office_vpn.star](../examples/office_vpn.star) uses a transit gateway with its own route tables. These rules
apply:

- BGP is a protocol in which two networks tell each other their routes. A device that uses it tells AWS which networks
  are behind it. For a device without BGP, set `static_routes_only = True`. Then give a virtual private gateway one
  `aws.vpn_connection_route` for each network, and a transit gateway one `aws.transit_gateway_route`.
- A connection to a virtual private gateway can have 100 static routes. AWS does not raise this quota.
- `castor apply --dry-run` does not print an `aws.vpn_connection_route` that no file declares, because these routes have
  no tags.
- `bgp_asn` identifies the device in BGP. The default is 65000, as at AWS. castor refuses the numbers that AWS keeps
  for itself: 7224 in every region, 9059 in `eu-west-1`, 10124 in `ap-northeast-1` and 17943 in `ap-southeast-1`.
  With BGP, it must differ from the `amazon_side_asn` of the virtual private gateway.
- AWS makes no second customer gateway with the same `ip_address`, `bgp_asn` and `device_name` in one region.
- A VPC can have one internet gateway and one virtual private gateway.
- castor has no function for a route propagation from a virtual private gateway to the route table of a VPC. Declare an
  `aws.route` instead.
- castor has no arguments for the certificate of a device, for a VPN over AWS Direct Connect, and for the logs of the
  tunnels.

### Pre-shared keys

The two ends of a tunnel prove who they are with a secret, the pre-shared key. AWS makes the keys, and castor has no
argument for one, because a file must not hold a secret. castor also does not read the keys from the answers of AWS.

`pre_shared_key_storage` says where AWS keeps the keys. Use `"SecretsManager"`, which puts them in AWS Secrets Manager.
With `"Standard"`, the default, each person who can read the VPN connections of the account can read the keys.

### Options of a VPN connection

| Argument | Value | Default |
| --- | --- | --- |
| `static_routes_only` | Whether the device does not use BGP | `False` |
| `enable_acceleration` | Whether the traffic enters the network of AWS at the nearest edge location | `False` |
| `outside_ip_address_type` | `"PublicIpv4"`, or `"Ipv6"` when the customer gateway has an IPv6 address | `"PublicIpv4"` |
| `tunnel_inside_ip_version` | `"ipv4"` or `"ipv6"`, for the traffic in the tunnels | `"ipv4"` |
| `tunnel_bandwidth` | `"standard"` or `"large"` | `"standard"` |
| `local_ipv4_network_cidr`, `local_ipv6_network_cidr` | The block at the end of the device, which the two ends agree on. For IPv4, it does not restrict the traffic | All addresses |
| `remote_ipv4_network_cidr`, `remote_ipv6_network_cidr` | The block at the end of AWS. For IPv4, it does not restrict the traffic | All addresses |
| `pre_shared_key_storage` | `"Standard"` or `"SecretsManager"` | `"Standard"` |
| `vpn_tunnel_options_specifications` | A list with one or two `VpnTunnelOptionsSpecification` | None |

A connection to a virtual private gateway cannot have `enable_acceleration = True`, `outside_ip_address_type = "Ipv6"`,
`tunnel_inside_ip_version = "ipv6"` or `tunnel_bandwidth = "large"`.

Some regions, such as `ca-west-1`, do not have `tunnel_bandwidth = "large"`, and in some others AWS cannot change the
bandwidth of a connection that exists. castor does not check this. The user guide of AWS lists
[the regions without it](https://docs.aws.amazon.com/vpn/latest/s2svpn/VPNTunnels.html) and
[the regions that can change it](https://docs.aws.amazon.com/vpn/latest/s2svpn/modify-vpn-connection-options.html).

`VpnTunnelOptionsSpecification` has these arguments. AWS chooses a value for each one that the file does not give, and
`castor apply --dry-run` does not compare that one. AWS does not say which tunnel is the first one, so castor accepts
them in either order. Give two elements to set the options of both tunnels: with one, the other tunnel keeps the
defaults of AWS.

The two ends set up a tunnel with IKE (Internet Key Exchange), in two phases. Phase 1 protects the negotiation, and phase
2 protects the traffic. In each phase, the ends agree on a key through a Diffie-Hellman group, and replace the key (a
rekey) before its lifetime ends. DPD (dead peer detection) finds a device that does not answer. The replay window is the
number of packets in which an end looks for a repeated one.

| Argument | Value |
| --- | --- |
| `tunnel_inside_cidr` | A `/30` block inside `169.254.0.0/16` |
| `tunnel_inside_ipv6_cidr` | A `/126` block inside `fd00::/8` |
| `ike_versions` | A list of `"ikev1"` and `"ikev2"` |
| `phase1_dh_group_numbers`, `phase2_dh_group_numbers` | A list of Diffie-Hellman groups, such as `[20, 21]` |
| `phase1_encryption_algorithms`, `phase2_encryption_algorithms` | A list of `"AES128"`, `"AES256"`, `"AES128-GCM-16"` and `"AES256-GCM-16"` |
| `phase1_integrity_algorithms`, `phase2_integrity_algorithms` | A list of `"SHA1"`, `"SHA2-256"`, `"SHA2-384"` and `"SHA2-512"` |
| `phase1_lifetime_seconds` | From 900 to 28800 |
| `phase2_lifetime_seconds` | From 900 to 3600, and less than `phase1_lifetime_seconds`. The default of AWS is 3600, so give both when phase 1 is 3600 or less |
| `rekey_margin_time_seconds` | From 60 to half of `phase2_lifetime_seconds` |
| `rekey_fuzz_percentage` | From 0 to 100 |
| `replay_window_size` | From 64 to 2048 |
| `dpd_timeout_action` | `"clear"`, `"none"` or `"restart"`, for a device that does not answer |
| `dpd_timeout_seconds` | 30 or more |
| `startup_action` | `"add"` when the device starts the tunnel, or `"start"` when AWS does. `"start"` needs `"ikev2"`, and a connection without `enable_acceleration` |
| `enable_tunnel_lifecycle_control` | Whether you choose when AWS replaces the end of the tunnel |

## VPC endpoints

An endpoint lets a VPC reach a service without the internet. `vpc_endpoint_type` says how:

| `vpc_endpoint_type` | Service | Its other arguments |
| --- | --- | --- |
| `"Gateway"`, the default | `com.amazonaws.<region>.` and `s3`, `s3express` or `dynamodb` | `route_tables` |
| `"Interface"` | A service of AWS, or one of another VPC | `subnets`, `security_groups`, `private_dns_enabled?` |
| `"GatewayLoadBalancer"` | The firewalls behind a Gateway Load Balancer | `subnets`, with exactly one subnet |

A Gateway Load Balancer sends traffic through firewalls or other network appliances. castor cannot declare one, so the
endpoint takes its `service_name`.

An interface endpoint uses AWS PrivateLink: it has a private address in each of its subnets, with one subnet for each
availability zone.

```python
aws.vpc_endpoint(
    name                = "secrets",
    vpc                 = vpc,
    vpc_endpoint_type   = "Interface",
    service_name        = "com.amazonaws.us-east-1.secretsmanager",
    subnets             = [subnet],
    security_groups     = [endpoints],
    private_dns_enabled = True,
)
```

With `private_dns_enabled`, the default DNS name of the service leads to the endpoint inside the VPC. It is `False` by
default, and `True` has these rules:

- The VPC needs `enable_dns_support` and `enable_dns_hostnames`.
- The endpoint cannot have `service`, because a service that a file declares has no private DNS name.
- For S3, the VPC needs an earlier gateway endpoint for S3. The traffic inside the VPC then uses the gateway endpoint,
  and the interface endpoint is for the traffic from your own network.

castor checks the form of `service_name`, and not whether AWS has the service.

To offer a service of your own to other VPCs, put it behind an internal network load balancer. You are then the provider,
and each VPC with an endpoint for the service is a consumer:

```python
service = aws.vpc_endpoint_service(name = "payments", network_load_balancers = [balancer])
aws.vpc_endpoint_service_permissions(
    service            = service,
    allowed_principals = ["arn:aws:iam::444455556666:root"],
)
```

[examples/private_link.star](../examples/private_link.star) has both sides. These rules apply:

- An endpoint of the type `"Interface"` takes `service` for a service that a file declares. AWS chooses the name of that
  service. For each other service, use `service_name`. The provider gives you a name such as
  `com.amazonaws.vpce.us-east-1.vpce-svc-0123456789abcdef0`.
- The service must be in the region of the VPC. It can be in another account.
- A subnet of the endpoint must be in an availability zone where the service has a load balancer. castor checks this only
  inside one account, because `us-east-1a` can be another place in another account.
- A load balancer can belong to only one endpoint service.
- `allowed_principals` has ARNs of accounts, roles and users. AWS does not take a role or a user with a path, such as
  `role/teams/web`. Without `aws.vpc_endpoint_service_permissions`, no consumer can make an endpoint for the service.
- With `acceptance_required`, which is `True` by default, a person must accept each endpoint before it works.

> [!WARNING]
> `allowed_principals = ["*"]` with `acceptance_required = False` makes the service public: each AWS account can connect
> to it.

## Security group rules

`ingress` is a list of `Ingress`, and `egress` a list of `Egress`:

```python
Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")
Ingress(from_port = 5433, to_port = 5434, self = True)
Egress(cidr_ip = "0.0.0.0/0")
```

- Each rule names exactly one peer, which is the source in an `Ingress` and the destination in an `Egress`:

  | Peer | In an `Ingress` | In an `Egress` |
  | --- | --- | --- |
  | An IPv4 block | `cidr_ip` | `cidr_ip` |
  | An IPv6 block | `cidr_ipv6` | `cidr_ipv6` |
  | Another group | `source_security_group` | `destination_security_group` |
  | An `aws.prefix_list` | `source_prefix_list` | `destination_prefix_list` |
  | A prefix list that no file declares | `source_prefix_list_id` | `destination_prefix_list_id` |
  | The instances of the group itself | `self = True` | `self = True` |

- `ip_protocol` is `"tcp"`, `"udp"`, `"icmp"`, `"icmpv6"`, or `"-1"` for all traffic. A rule with ports and no protocol is
  for TCP.
- For `"icmp"` and `"icmpv6"`, `from_port` is the type of the message and `to_port` its code. `-1` is for all types or all
  codes. `from_port = 8, to_port = -1` lets a ping through with `"icmp"`.
- An `Egress` with no ports and no `ip_protocol` allows all traffic to its destination. An `Ingress` without ports is
  an error, unless it says `ip_protocol = "-1"`.
- The other group is in the same VPC, or in one with a peering connection to it in the same region.
- `description` is optional.

### Prefix lists

A prefix list gives a name to a list of blocks, so that many rules and routes can use it:

```python
offices = aws.prefix_list(
    name           = "offices",
    region         = virginia,
    address_family = "IPv4",
    max_entries    = 10,
    entries        = [PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon")],
)
Ingress(from_port = 443, to_port = 443, source_prefix_list = offices)
```

- `address_family` is `"IPv4"` or `"IPv6"`, for all entries.
- `max_entries` is from 1 to 1000. A rule or a route that names the list counts as `max_entries` rules or routes in the
  quota of its security group or route table, also when the list has fewer entries.
- `entries` has at most `max_entries` entries, and no block twice. The `description` of an entry is optional.
- The list must be in the account and the region of each security group and each route table that uses it.
- The `name` cannot start with `com.amazonaws`.

## Network ACLs

A network ACL filters the traffic of whole subnets. A security group filters that of single network interfaces.

```python
acl = aws.network_acl(name = "servers", vpc = vpc)
aws.subnet_network_acl_association(subnet = subnet, network_acl = acl)
aws.network_acl_entry(
    network_acl = acl,
    rule_number = 100,
    protocol    = "tcp",
    rule_action = "allow",
    cidr_block  = "10.0.0.0/16",
    from_port   = 443,
    to_port     = 443,
)
```

[examples/network_controls.star](../examples/network_controls.star) uses an ACL with DHCP options and flow logs.

- An ACL denies all traffic that no entry allows. A subnet without an association has the default ACL of the VPC, which
  allows all traffic unless somebody changed it.
- An ACL is stateless: it does not remember connections. The answers need an entry in the other direction, often for the ports from 1024
  to 65535.
- An ACL does not filter the traffic to the DNS server of AWS. It filters that to other DNS servers.
- `egress = True` is for the traffic that leaves the subnet. Without it, the entry is for the traffic that arrives.
- `rule_number` is from 1 to 32766. AWS starts with the lowest number, and the first entry that fits the traffic decides.
  The two directions have their own numbers.
- `protocol` is `"tcp"`, `"udp"`, `"icmp"`, `"icmpv6"`, or `"-1"` for all traffic. An entry with `"-1"` takes no ports, and
  the others need both. For ICMP, they are the type and the code, as in a [security group rule](#security-group-rules).
- `"icmpv6"` needs `ipv6_cidr_block`.
- An ACL can have 40 entries for each direction. AWS allows 20, until you ask it for more.
- `castor apply --dry-run` does not show an entry that no file declares.

## DHCP options

A set of DHCP options tells the instances of a VPC which servers to use for names and for the time:

```python
options = aws.dhcp_options(
    name                = "company",
    region              = virginia,
    domain_name         = "corp.example.com",
    domain_name_servers = ["10.0.8.10", "10.0.8.11"],
)
aws.vpc_dhcp_options_association(vpc = vpc, dhcp_options = options)
```

- `domain_name_servers`, `ntp_servers` and `netbios_name_servers` have at most four IPv4 addresses each. The order counts.
- castor needs `domain_name_servers`, because without them the instances can have no DNS. `["AmazonProvidedDNS"]` is the
  DNS server of AWS. castor does not take it together with another server, because AWS warns about that.
- castor does not take IPv6 addresses of servers, or several names in `domain_name`.
- `netbios_name_servers` needs `netbios_node_type`, which is 1, 2, 4 or 8. AWS recommends 2.
- `ipv6_address_preferred_lease_time` is from 140 to 2147483647 seconds.
- A VPC has one set. AWS cannot change a set, so another value means a new set.

## Flow logs

A flow log records which addresses sent traffic to which, and whether AWS let it through:

```python
aws.flow_log(name = "web", vpc = vpc, traffic_type = "ALL", log_destination = bucket)
```

- The source is one of `vpc`, `subnet`, `network_interface`, `transit_gateway` and `transit_gateway_attachment`.
- `traffic_type` is `"ACCEPT"`, `"REJECT"` or `"ALL"`. A VPC, a subnet and a network interface need it. A transit
  gateway and its attachment do not take it.
- The destination is either a bucket, in `log_destination`, or a group of CloudWatch Logs, in `log_group_name`. The group
  needs `deliver_logs_permission`, a role that `vpc-flow-logs.amazonaws.com` can assume. AWS makes the group if it does
  not exist.
- `max_aggregation_interval` is 60 or 600 seconds. The default is 600, and for a transit gateway only 60 is possible.
- AWS cannot change a flow log, so another value means a new one.

> [!WARNING]
> When a flow log writes to a bucket of the same account, AWS can replace the policy of the bucket with its own. It does so
> when the person or role that creates the flow log can change that policy. Do not use a bucket that has an
> `aws.s3_bucket_policy`.

A bucket in another account needs a policy that lets `delivery.logs.amazonaws.com` write to it, or AWS does not make the
flow log. castor does not check this.

## IAM policies

A policy is a list of `Statement`. A role can have inline policies, in `policies`, and share managed policies:

```python
read_files = aws.iam_managed_policy(
    name       = "read-files",
    account    = production,
    statements = [Statement(
        actions   = ["s3:GetObject"],
        resources = ["arn:aws:s3:::example-files/*"],
    )],
)
role = aws.iam_role(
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

These arguments of `aws.iam_role` are optional:

- `managed_policy_arns` is for policies that no file declares: those that AWS offers, and others in the account of the
  role.
- `max_session_duration` is from 3600 to 43200 seconds. Without it, a session can last one hour.
- `permissions_boundary` is a managed policy that limits what the other policies can allow. For a policy that no file
  declares, use `permissions_boundary_arn`.
- `path` starts and ends with `/`, such as `/teams/storage/`. AWS cannot change the path of a role, a policy or an
  instance profile later, and also not the `description` of a managed policy.

### Statements

| Argument | Value |
| --- | --- |
| `effect?` | `"Allow"`, the default, or `"Deny"` |
| `actions` or `not_actions` | The actions, such as `s3:GetObject`, or every action except these |
| `resources` or `not_resources` | The resources, or every resource except these. Each one is `"*"` or an ARN with all six fields. The region and the account in it can be empty |
| `principals` or `principal_service` | Who the statement is for |
| `conditions?` | When the statement applies |
| `sid?` | An ID of letters and digits, which no other statement of the policy has |

The kind of policy decides which arguments a statement takes:

| Policy | Principals | Actions | Resources |
| --- | --- | --- | --- |
| `assume_role_policy` of a role | Needs them | Start with `sts:`. It takes no `not_actions` | Takes none |
| `policies` of a role, and `aws.iam_managed_policy` | Takes none | Any | Needs them |
| `aws.s3_bucket_policy` | Needs them, but takes no identity provider | Start with `s3:`, or are `*` | The bucket, or its objects |

A statement with `effect = "Allow"` and `not_actions` or `not_resources` also allows what AWS adds later. In most cases,
these two are for `"Deny"`.

### Principals

`principals` is a list of `Principal`, and each one names exactly one of these:

| Argument | Who |
| --- | --- |
| `service` | A service of AWS, such as `"ec2.amazonaws.com"` |
| `account` | An `aws.account`. The policies of that account then decide which of its users and roles get the access |
| `role` | An `aws.iam_role` |
| `oidc_provider` | An `aws.iam_oidc_provider` |
| `saml_provider` | An `aws.iam_saml_provider` |
| `aws` | A principal that no file declares: the ID of an account, the ARN of an account, a role, a user or a session, or `"*"` for everybody |
| `federated` | A provider that no file declares: its ARN, or `"accounts.google.com"`, `"cognito-identity.amazonaws.com"`, `"graph.facebook.com"` or `"www.amazon.com"` |

- `principal_service = "ec2.amazonaws.com"` is short for `principals = [Principal(service = "ec2.amazonaws.com")]`.
- A statement that allows `"*"` something needs `conditions`. castor does not check whether they keep anybody out. Only
  [the policy of a public bucket](#downloads-without-credentials) can leave them out.

### Conditions

`conditions` has the form of `Condition` in the JSON of IAM: a dict from an operator to a dict from a key to a list of
values. All operators and all keys must match. For one key, one of the values is enough. An operator with `Not` in its
name, such as `StringNotEquals`, matches only when the request has none of the values:

```python
Statement(
    actions    = ["s3:GetObject"],
    resources  = ["arn:aws:s3:::example-files/*"],
    conditions = {
        "StringLike": {"aws:PrincipalTag/team": ["storage", "web-*"]},
        "IpAddress": {"aws:SourceIp": ["203.0.113.0/24"]},
    },
)
```

- castor takes [each operator of IAM](https://docs.aws.amazon.com/IAM/latest/UserGuide/reference_policies_elements_condition_operators.html).
  An operator can have `ForAnyValue:` or `ForAllValues:` before it, and `IfExists` after it. `Null` takes neither.
- Every value is a string: `"true"`, `"10"`, `"2026-12-30T00:00:00Z"`. castor checks that it fits the operator.
- castor does not know the keys of AWS, so it cannot find a spelling mistake in one.

## Identity providers

A program or a person outside AWS can assume a role with a token from an identity provider that the account trusts.
[examples/github_deploy.star](../examples/github_deploy.star) uses GitHub as the provider, to deploy a website from GitHub
Actions:

```python
github = aws.iam_oidc_provider(
    name           = "github",
    account        = production,
    url            = "https://token.actions.githubusercontent.com",
    client_id_list = ["sts.amazonaws.com"],
)
deploy = aws.iam_role(
    name               = "website",
    account            = production,
    assume_role_policy = [Statement(
        actions    = ["sts:AssumeRoleWithWebIdentity"],
        principals = [Principal(oidc_provider = github)],
        conditions = {"StringEquals": {
            "token.actions.githubusercontent.com:aud": ["sts.amazonaws.com"],
            "token.actions.githubusercontent.com:sub": ["repo:octo-org@123456/octo-repo@456789:ref:refs/heads/main"],
        }},
    )],
)
```

- The provider must be in the account of the role. An account can have one OIDC provider for each `url`.
- `client_id_list` has the audiences that AWS accepts, 100 at most. `thumbprint_list` has five SHA-1 hashes at most.
  Without `thumbprint_list`, AWS gets a hash from the provider.
- The action for an OIDC provider is `sts:AssumeRoleWithWebIdentity`, and for a SAML provider
  `sts:AssumeRoleWithSAML`.
- `saml_metadata_document` is the XML that the SAML provider gives, of 1000 characters or more.
  [examples/saml_login.star](../examples/saml_login.star) has one. castor has no argument for the private key of a SAML
  provider, because it is a secret.

### Shared OIDC providers

A shared OIDC provider has one URL for all its customers. GitHub signs tokens for every repository, and the claim `sub` says which one. Without a condition on it, any repository on
GitHub could assume the role. castor refuses these trust policies:

- The statement has no condition on `token.actions.githubusercontent.com:sub` with `StringEquals`,
  `StringEqualsIgnoreCase` or `StringLike`. A condition with `IfExists` or `ForAllValues:` does not count, because it also
  matches a token without the claim.
- A value has a wildcard or a variable before the end of the owner's name, such as `*`, `repo:*` or `repo:octo*`. The last
  one also matches the owner `octopus`.
- A value starts with a claim that names no owner and no repository, such as `environment:production`. castor accepts
  `repo:`, `repository:`, `repository_id:`, `repository_owner:` and `repository_owner_id:`. A repository can choose the
  claims in its `sub`, so the repository of a stranger can have the same value.

The form of `sub` depends on the repository. A repository that somebody created, renamed or transferred after July 15, 2026
has the IDs of its owner and of itself in `sub`, as in the example. An older one has
`repo:octo-org/octo-repo:ref:refs/heads/main`, unless its owner opts in to the IDs. GitHub
[describes both](https://docs.github.com/en/actions/reference/security/oidc). AWS also accepts a condition on
`job_workflow_ref` alone. castor does not, because any repository can call a public workflow.

castor also refuses a value with a wildcard that no token can match, such as this one:

```python
conditions = {"StringEquals": {"token.actions.githubusercontent.com:sub": ["repo:octo-org@123456/octo-repo@456789:*"]}}
```

`StringEquals` and `StringEqualsIgnoreCase` compare `*` and `?` as plain characters. In `sub`, the name of a claim, an
owner, a repository, a branch or a tag never has these characters. Use `StringLike` for a value with a wildcard. With
`StringLike`, this value matches every token that starts with `repo:octo-org@123456/octo-repo@456789:`. castor checks this
also in a condition with `IfExists` or `ForAllValues:`.

GitHub does not say which characters the name of an environment can have. Thus castor accepts `StringEquals` with
`repo:octo-org@123456/octo-repo@456789:environment:*`, but that value matches only an environment with the name `*`. To
match every environment, use `StringLike`.

castor also needs a condition for these providers, with the same operators:

| Provider | Key | Value |
| --- | --- | --- |
| GitLab | `gitlab.com:sub` | Starts with `project_path:` and the complete name of your group, or with `project_id:` and the ID |
| HCP Terraform | `app.terraform.io:sub` | Starts with `organization:` and the complete name of your organization |
| Buildkite | `agent.buildkite.com:sub` | Starts with `organization:` and the complete name of your organization, or is an ID alone |
| Codefresh | `oidc.codefresh.io:sub` | Starts with `account:` and the complete ID of your account |
| Scalr | `scalr.io:sub` | Starts with `account:` and the complete name of your account |
| Google | `accounts.google.com:aud` or `accounts.google.com:sub` | Is complete |
| Facebook | `graph.facebook.com:app_id` or `graph.facebook.com:id` | Is complete |
| Amazon | `www.amazon.com:app_id` or `www.amazon.com:user_id` | Is complete |
| The others in [the list of AWS](https://docs.aws.amazon.com/IAM/latest/UserGuide/id_roles_providers_oidc_secure-by-default.html) | The key in the list | Is complete |

A complete value has no wildcard and no variable such as `${aws:username}`.

For GitLab, HCP Terraform, Buildkite, Codefresh and Scalr, castor also refuses `StringEquals` and `StringEqualsIgnoreCase`
with a wildcard in the name of a claim, or in a value that never has one. An example is `organization:example:*`.

## Buckets

All the settings of a bucket are optional. Without them, a bucket is private, S3 encrypts its objects with a key of its
own, and its objects stay until somebody deletes them.

| Argument | Value |
| --- | --- |
| `versioning` | `"Enabled"` or `"Suspended"` |
| `bucket_encryption` | `BucketEncryption(sse_algorithm, kms_master_key_id?, bucket_key_enabled?)` |
| `object_ownership` | `"BucketOwnerEnforced"`, `"BucketOwnerPreferred"` or `"ObjectWriter"` |
| `public_access_block_configuration` | `PublicAccessBlockConfiguration(block_public_acls?, ignore_public_acls?, block_public_policy?, restrict_public_buckets?)` |
| `object_lock_configuration` | `ObjectLockConfiguration(default_retention?)`, with `DefaultRetention(mode, days?, years?)` |
| `logging_configuration` | `LoggingConfiguration(destination_bucket, log_file_prefix?)` |
| `lifecycle_rules` | A list of [`LifecycleRule`](#lifecycle-rules) |
| `cors_rules` | A list of [`CorsRule`](#cross-origin-requests) |
| `website_configuration` | [`WebsiteConfiguration(index_document, error_document?)`](#websites) |
| `replication_role`, `replication_rules` | A role, and a list of [`ReplicationRule`](#replication) |

[examples/bucket.star](../examples/bucket.star) uses most of them, for the photos that people upload to a site.

### Encryption

```python
aws.s3_bucket(
    name              = "example-files",
    region            = virginia,
    bucket_encryption = BucketEncryption(
        sse_algorithm      = "aws:kms",
        kms_master_key_id  = "arn:aws:kms:us-east-1:222222222222:key/1234abcd-12ab-34cd-56ef-1234567890ab",
        bucket_key_enabled = True,
    ),
)
```

- `sse_algorithm` is `"AES256"` for a key of S3, `"aws:kms"` for a key of KMS, or `"aws:kms:dsse"` to encrypt twice with
  a key of KMS.
- `kms_master_key_id` is the ID, the ARN or the alias of a key. Without it, S3 uses the key `aws/s3` of the account.
  castor cannot declare a key yet.
- The key must be in the region of the bucket. castor checks this for an ARN. Use the ARN and not an alias: AWS looks
  for an alias in the account of the person who sends the request, which can be another account.
- `bucket_key_enabled` makes S3 call KMS less often, which costs less. It is only for `"aws:kms"`.

### Private and public buckets

castor blocks all public access to a bucket. A file can turn off each of the four parts of the block by its name:

```python
public_access_block_configuration = PublicAccessBlockConfiguration(
    block_public_policy     = False,
    restrict_public_buckets = False,
)
```

- `block_public_acls` refuses a new access control list that is public.
- `ignore_public_acls` ignores each access control list that is public, also an old one.
- `block_public_policy` refuses a new bucket policy that is public.
- `restrict_public_buckets` lets only AWS services and users of the account use a bucket whose policy is public.

The block only refuses access that something else gives. Turning a part off does not make an object public: that also
needs [a bucket policy for everybody](#downloads-without-credentials) or an access control list.

`object_ownership` says who owns an object, and whether access control lists have an effect:

- With `"BucketOwnerEnforced"`, the default, the account of the bucket owns every object, and the lists have no effect.
- With `"BucketOwnerPreferred"`, the account of the bucket owns an object only when the upload has the access control list
  `bucket-owner-full-control`.
- With `"ObjectWriter"`, the account that uploads an object owns it.

### Bucket policies

`aws.s3_bucket_policy` says who can use a bucket, also from another account. A bucket has one policy at most, of 20 KB:

```python
aws.s3_bucket_policy(
    bucket     = files,
    statements = [Statement(
        principals = [Principal(account = partner)],
        actions    = ["s3:GetObject"],
        resources  = ["arn:aws:s3:::example-files/*"],
    )],
)
```

Each resource is the ARN of the bucket, `arn:aws:s3:::example-files`, or that ARN with `/` and the key of an object, which
can have wildcards. castor refuses `"*"` and the ARN of another bucket. `s3:ListBucket` needs the first form, and
`s3:GetObject` the second.

### Downloads without credentials

A BMC or a browser has no credentials of AWS. Its bucket needs a policy for `"*"`, which is everybody. Choose who can
download:

**Some networks.** Use this when you know where the downloads come from:

```python
aws.s3_bucket_policy(
    bucket     = files,
    statements = [Statement(
        principals = [Principal(aws = "*")],
        actions    = ["s3:GetObject"],
        resources  = ["arn:aws:s3:::example-files/*"],
        conditions = {"IpAddress": {"aws:SourceIp": ["203.0.113.10/32"]}},
    )],
)
```

`aws:SourceIp` is the address that S3 sees. That is the public address of the network, and not the private address of a
BMC. To find it, run `curl https://checkip.amazonaws.com` on a computer in that network.

S3 does not call this policy public, so the bucket can keep its block of public access. S3 does call it public when the
range of addresses is too large: a prefix length below 8 for IPv4, or below 32 for IPv6.

**Everybody on the internet.**

> [!CAUTION]
> Each person who knows or guesses the URL can then download the objects, and AWS charges you for each download.

Leave out `conditions`, and turn off `block_public_policy` and `restrict_public_buckets`, as in
[Private and public buckets](#private-and-public-buckets). castor accepts such a statement only when its `actions` have
nothing but `s3:GetObject`, and its `resources` have only objects. AWS still refuses the policy when the account or the
organization blocks public access. castor does not read that setting.

### Websites

```python
files = aws.s3_bucket(
    name                  = "example-files",
    region                = virginia,
    website_configuration = WebsiteConfiguration(index_document = "index.html"),
)
```

With `website_configuration`, S3 also serves the objects at a website endpoint, such as
`http://example-files.s3-website-us-east-1.amazonaws.com`. The endpoint has only `http`. The website gives nobody access:
[the bucket policy](#downloads-without-credentials) does that, for the `https` URL of an object too.

- `index_document` is the end of the key that S3 gives for a path that ends with `/`. S3 needs the name also when the
  bucket has no such object.
- `error_document` is the key of the page that S3 gives for an error.

### ISO images in a bucket

`aws.s3_object` declares an [ISO image](iso_images.md) of the files as an object in a bucket, so that the BMC of a server
can download it. Choose the URL that your BMC accepts:

- **`https`**: leave out `website_configuration`. Use this when you can. OpenBMC, for example, does not take `http`.
- **`http`**: give the bucket a `website_configuration`, for a BMC that cannot use the `https` of S3. Somebody in the
  network between S3 and the BMC can then change the image. With Secure Boot on, the firmware refuses a changed program.

> [!CAUTION]
> Put no secret in an ISO image. Each person who can download it can read its files.

Here, `files` is the bucket, and `iso` is the result of [`iso_image`](iso_images.md#declare-an-iso-image):

```python
aws.s3_object(bucket = files, iso_image = iso, prefix = "iso/")
```

`prefix` is the start of the key, and ends with `/`. Without it, the key starts with the name of the ISO image. The bucket
policy must cover the key, or the BMC gets the error 403. castor does not check that.

`castor show` prints the URL of the object:

```text
url = "http://example-files.s3-website-us-east-1.amazonaws.com/iso/web-3f0c9a1be2d47856.iso"
```

The key has the first 16 digits of a digest of the files, the kernel, the command line, the certificate, `install_on` and
castor's own programs. An ISO image with other contents has another URL, so a server that reads the old one can go on. A new
version of castor can also give another URL, because it can compress the files in another way. For a kernel of
`linux_kernel`, the digest covers its recipe. The digest leaves out the signatures, so castor needs no private key for it. It
differs from the digest that `castor build` prints, which includes them.

A BMC cannot read an object that a key of KMS encrypts, because it has no credentials. Leave out `bucket_encryption`, or
set `sse_algorithm = "AES256"`. castor refuses a key of KMS only when the bucket has a website.

#### Make the bucket and upload the image by hand

castor cannot create a bucket, a website or a bucket policy yet, and it cannot upload an object. Until it can, use the AWS
CLI. These commands are for [examples/iso_bucket.star](../examples/iso_bucket.star), in `us-east-1`. For another region,
also give `create-bucket` the option `--create-bucket-configuration LocationConstraint=<region>`. We ran them with an
emulator, and not with AWS or a BMC.

1. Write the policy of the file as JSON into `policy.json`:

   ```json
   {
     "Version": "2012-10-17",
     "Statement": [{
       "Effect": "Allow",
       "Principal": {"AWS": "*"},
       "Action": "s3:GetObject",
       "Resource": "arn:aws:s3:::example-iso-images/iso/*",
       "Condition": {"IpAddress": {"aws:SourceIp": ["203.0.113.10/32"]}}
     }]
   }
   ```

2. Create the bucket once. S3 blocks public access to a new bucket:

   ```sh
   aws s3api create-bucket --region us-east-1 --bucket example-iso-images
   aws s3api put-bucket-website --bucket example-iso-images \
       --website-configuration '{"IndexDocument": {"Suffix": "index.html"}}'
   aws s3api put-bucket-policy --bucket example-iso-images --policy file://policy.json
   ```

3. Build the image and upload it. Do not change a file between the two commands of castor, or the URL belongs to another
   image:

   ```sh
   castor build --secure-boot-key secure_boot.key iso_bucket.star out
   url=$(castor show --json iso_bucket.star | jq -r 'select(.function == "aws.s3_object").url')
   aws s3 cp out/web.iso "s3://example-iso-images/${url#*://*/}"
   echo "$url"
   ```

4. In the network of the BMCs, run `curl -I <url>`. The answer must have the status 200. A 403 means that the policy does
   not allow the address, or that the key is wrong.
5. Give the URL to the BMC, as `image` of [`redfish.virtual_media`](redfish.md#redfishvirtual_media). Put the resources of
   Redfish into a file of their own, because `castor apply` refuses a file that also has an account of AWS.

### Object lock

`object_lock_configuration` lets S3 lock a version of an object for a time, so that nobody can overwrite or delete that
version. A delete without a version ID still hides the object behind a delete marker. **AWS cannot turn object lock off
again**, and the bucket needs `versioning = "Enabled"`.

Without `default_retention`, S3 locks only the objects for which a request asks it. `DefaultRetention` locks each new
object. It takes a `mode` and exactly one of `days` and `years`, up to 100 years. With the mode `"GOVERNANCE"`, a person
with the permission `s3:BypassGovernanceRetention` can still delete a locked version. With `"COMPLIANCE"`, nobody can, not
even the root user of the account.

### Access logs

`logging_configuration` writes a record of each request to another bucket that the file declares.

- The two buckets must be in the same account and the same region.
- The bucket for the logs cannot have `object_lock_configuration`. Leave out its `bucket_encryption`, or set
  `sse_algorithm = "AES256"` in it.
- `log_file_prefix` is the start of the key of each log file, such as `"photos/"`.
- The bucket for the logs needs a policy that lets `logging.s3.amazonaws.com` write to it. S3 writes no logs
  without it. Declare it with [`aws.s3_bucket_policy`](#bucket-policies).

### Lifecycle rules

A rule chooses objects, and says when S3 moves them to a cheaper storage class or deletes them:

```python
LifecycleRule(
    id                 = "archive-reports",
    prefix             = "reports/",
    transitions        = [
        Transition(storage_class = "STANDARD_IA", transition_in_days = 30),
        Transition(storage_class = "GLACIER", transition_in_days = 90),
    ],
    expiration_in_days = 365,
)
```

A rule without a filter is for every object. An object must match all the filters that a rule has:

| Filter | The objects |
| --- | --- |
| `prefix` | Their keys start with this text |
| `tag_filters` | They have all these tags, a dict of 10 or fewer |
| `object_size_greater_than`, `object_size_less_than` | Their size in bytes is more, or less, than this number |

With `versioning = "Enabled"`, S3 keeps the old version of an object when somebody overwrites or deletes it. AWS calls it a
noncurrent version. When somebody deletes the object, S3 also adds a delete marker, an empty version that hides the object.

A rule needs one action or more:

| Action | What S3 does |
| --- | --- |
| `transitions` | Moves an object to `storage_class` when it is `transition_in_days` old |
| `expiration_in_days` | Deletes an object of this age. With `versioning = "Enabled"`, S3 adds a delete marker and keeps the object as a noncurrent version |
| `noncurrent_version_transitions` | Moves a version `transition_in_days` after a newer one replaced it |
| `noncurrent_version_expiration` | Deletes a version `noncurrent_days` after a newer one replaced it |
| `expired_object_delete_marker` | Removes a delete marker that has no versions behind it |
| `abort_incomplete_multipart_upload` | Deletes the parts of an upload that is not complete after `days_after_initiation` |

Three of these actions take a record of their own:

- `noncurrent_version_transitions` is a list of
  `NoncurrentVersionTransition(storage_class, transition_in_days, newer_noncurrent_versions?)`.
- `noncurrent_version_expiration` is `NoncurrentVersionExpiration(noncurrent_days, newer_noncurrent_versions?)`.
- `abort_incomplete_multipart_upload` is `AbortIncompleteMultipartUpload(days_after_initiation)`.

These rules apply:

- An object moves only down this list: `STANDARD_IA`, `INTELLIGENT_TIERING`, `ONEZONE_IA`, `GLACIER_IR`, `GLACIER`,
  `DEEP_ARCHIVE`. It cannot move from `ONEZONE_IA` to `GLACIER_IR`.
- The first transition can have any number of days, also 0. The next transition of the same rule must wait until the object
  was 30 days in `STANDARD_IA` or `ONEZONE_IA`, 90 days in `GLACIER_IR` or `GLACIER`, or one day in
  `INTELLIGENT_TIERING`.
- The object expires after its last transition.
- S3 does not move an object of less than 128 KB, unless the rule has a filter for the size.
- `newer_noncurrent_versions`, from 1 to 100, is the number of the newest noncurrent versions that the action leaves as
  they are.
- The three actions for noncurrent versions and delete markers need `versioning`, with either value.
- A rule with `abort_incomplete_multipart_upload` or `expired_object_delete_marker` can have only the filter `prefix`. A rule
  with the last one cannot have `expiration_in_days`.
- `status = "Disabled"` keeps a rule in the file, and S3 does not apply it.

castor compares the days inside one rule. It does not compare two rules that match the same object.

### Cross-origin requests

A `CorsRule` lets the pages of another site use the objects of the bucket in a browser:

```python
CorsRule(
    allowed_methods = ["GET", "PUT"],
    allowed_origins = ["https://www.example.com"],
    allowed_headers = ["Content-Type"],
    exposed_headers = ["ETag"],
    max_age         = 3600,
)
```

- The methods are `GET`, `PUT`, `HEAD`, `POST` and `DELETE`.
- An origin has a scheme and a host, and can have a port, such as `http://localhost:8080`. It has no path. It can have one
  `*`, and `"*"` alone is every origin.
- `allowed_headers` are the headers that the request can have. Each one can have one `*`.
- `exposed_headers` are the headers of the answer that the page can read. They take no `*`.
- `max_age` is the number of seconds that the browser can keep the answer to its preflight request, the request that asks
  S3 for permission first.
- A rule gives no permission. The request still needs one, such as a presigned URL.

### Replication

S3 copies the new objects of a bucket to another bucket that the file declares:

```python
aws.s3_bucket(
    name              = "example-files",
    region            = virginia,
    versioning        = "Enabled",
    replication_role  = role,
    replication_rules = [ReplicationRule(
        priority    = 1,
        prefix      = "originals/",
        destination = ReplicationDestination(bucket = copy, storage_class = "GLACIER_IR"),
    )],
)
```

`ReplicationRule` takes `priority`, `destination`, `id?`, `status?`, `prefix?`, `tag_filters?` and
`delete_marker_replication?`. `ReplicationDestination` takes `bucket`, `storage_class?` and `replica_kms_key_id?`.

- S3 does not copy the objects that were in the bucket before the rule.
- Without `storage_class`, a copy has the storage class of its object. The values are those of a lifecycle rule, and also
  `STANDARD` and `REDUCED_REDUNDANCY`.
- Both buckets need `versioning = "Enabled"`, and both must be in one account. The regions can differ. If the first bucket
  has `object_lock_configuration`, the second one needs it too.
- `prefix` and `tag_filters` choose the objects, as in a lifecycle rule.
- When two rules copy an object to one bucket, S3 uses the one with the highest `priority`. Two rules cannot have the
  same number.
- `delete_marker_replication` is `"Disabled"` without the argument. It does not go together with `tag_filters`.
- If `bucket_encryption` of the first bucket uses a key of KMS, `ReplicationDestination` needs `replica_kms_key_id`. castor
  refuses the file without it, because S3 would not copy the objects. The value is the ARN of a key, or of its alias, in
  the region of the second bucket.
- castor does not check the permissions of `replication_role`. `s3.amazonaws.com` must be able to assume it, and it needs
  the statements that the role in [examples/bucket.star](../examples/bucket.star) has. With an object lock, it also needs
  `s3:GetObjectRetention` and `s3:GetObjectLegalHold` for the objects of the first bucket. In a policy, name a key by its
  own ARN, and not by an alias.

### What castor does not offer for buckets

- **Redirects of a website.** `WebsiteConfiguration` has no `redirect_all_requests_to` and no `routing_rules`.
- **Objects other than ISO images.** `aws.s3_object` takes only an `iso_image`. Upload other files, such as the pages of a
  website, with another tool.
- **Event notifications.** S3 sends them to Lambda, SQS, SNS or EventBridge, and castor can declare none of those targets.
- Replication to another account, replication with multi-Region keys of KMS, and lifecycle rules with a
  date.
- **`castor apply`.** It does not create buckets, policies or objects yet, and `--dry-run` does not read them.

## Auto scaling groups

AWS starts, checks and replaces the instances of an `aws.auto_scaling_group`. The files declare the group and its
launch template, and not the instances. Use a group only for instances that keep no data, because AWS can terminate any
of them.

- Without `desired_capacity`, the group starts with `min_size` instances.
- `health_check_type` is `"EC2"`, or `"ELB"` to replace an instance that fails the check of its load balancer.
- Each new instance of the group gets the `tags` of the group.

## Load balancers

castor offers two types. A load balancer with `type = "network"` forwards connections. One with `type = "application"`
reads HTTP requests, and can choose a target group for each request. The `scheme` is `"internet-facing"` or `"internal"`.

```python
balancer = aws.load_balancer(
    name            = "web",
    type            = "network",
    scheme          = "internet-facing",
    subnet_mappings = [SubnetMapping(subnet = subnet, eip = address)],
    security_groups = [front],
)
targets = aws.target_group(name = "web", vpc = vpc, protocol = "TCP", port = 443)
aws.listener(load_balancer = balancer, port = 443, protocol = "TCP", target_group = targets)
```

- An application load balancer needs subnets in two availability zones or more, each with a block of /27 or larger.
  Its zones must have one type: availability zones, local zones or Wavelength zones.
- A network load balancer takes no subnet in a
  [Wavelength zone](https://docs.aws.amazon.com/wavelength/latest/developerguide/architecture.html), and none in a local
  zone except Phoenix, `us-west-2-phx-2a`. AWS's pages do not agree about Phoenix. The
  [guide](https://docs.aws.amazon.com/elasticloadbalancing/latest/network/availability-zones.html) allows no local zone,
  but the [list of services](https://aws.amazon.com/about-aws/global-infrastructure/localzones/features/) shows network
  load balancers there.
- `eip` gives an internet-facing load balancer a fixed address in that subnet. Without it, AWS chooses one. An
  internal load balancer takes no `eip`, and neither does an application load balancer.
- The instances come from the `targets` of the target group, or from an auto scaling group that names it in
  `target_groups`. One target group cannot have both.
- `load_balancer_attributes` and `target_group_attributes` are dicts with the attribute names of AWS, such as
  `{"proxy_protocol_v2.enabled": "true"}` for a target group.
- The arguments of the health check are `health_check_protocol`, `health_check_port`, `health_check_path`,
  `health_check_interval_seconds`, `health_check_timeout_seconds`, `healthy_threshold_count`,
  `unhealthy_threshold_count` and `matcher`. All of them are optional.
- The timeout cannot be more than the interval. With the protocol `"HTTP"` or `"HTTPS"`, it must be less. A short interval
  needs a timeout of its own: one of 5 seconds with these two protocols, and with the others one of less than 10, or of
  less than 6 for an HTTP health check.
- `health_check_protocol` is `"TCP"`, `"HTTP"` or `"HTTPS"`, and `health_check_path` and `matcher` need one of the last
  two. The default is `"HTTP"` when `protocol` is `"HTTP"` or `"HTTPS"`, and then `"TCP"` is a mistake.
- `matcher` has the status codes of a healthy target, such as `"200-299"` or `"200,204"`.
- `protocol_version` is `"HTTP1"`, `"HTTP2"` or `"GRPC"`, for a target group with the protocol `"HTTP"` or `"HTTPS"`. The
  last two need an HTTPS listener.

The protocol of a target group must fit the protocol of its listener:

| Type | Listener | Target group |
| --- | --- | --- |
| `"network"` | `"TCP"` | `"TCP"` or `"TCP_UDP"` |
| `"network"` | `"UDP"` | `"UDP"` or `"TCP_UDP"` |
| `"network"` | `"TCP_UDP"` | `"TCP_UDP"` |
| `"network"` | `"TLS"` | `"TCP"` or `"TLS"` |
| `"application"` | `"HTTP"` or `"HTTPS"` | `"HTTP"` or `"HTTPS"` |

### Listeners and rules

A listener with the protocol `"HTTPS"` or `"TLS"` needs `certificate_arn`, the ARN of a certificate of AWS Certificate
Manager (ACM) in the same region, or of a server certificate of IAM. castor cannot declare a certificate yet.

```python
aws.listener(
    load_balancer   = balancer,
    port            = 80,
    protocol        = "HTTP",
    redirect_config = RedirectConfig(status_code = "HTTP_301", protocol = "HTTPS", port = "443"),
)
secure = aws.listener(
    load_balancer   = balancer,
    port            = 443,
    protocol        = "HTTPS",
    certificate_arn = CERTIFICATE_ARN,
    target_group    = pages,
)
aws.listener_rule(
    listener     = secure,
    priority     = 20,
    conditions   = [RuleCondition(field = "path-pattern", values = ["/api/*"])],
    target_group = api,
)
```

`balancer` is an application load balancer, and `pages` and `api` are target groups.
[examples/web_application.star](../examples/web_application.star) is a complete file.

A listener and a rule have exactly one action. A network load balancer takes only the first:

- `target_group` gets the traffic. One target group belongs to one load balancer.
- `redirect_config` sends the browser to another address. `status_code` is `"HTTP_301"` or `"HTTP_302"`. The optional
  arguments are `protocol`, `host`, `port`, `path` and `query`. A part that you leave out stays the same.
  A redirect from port 80 to HTTPS without `port = "443"` goes to port 80, where HTTPS does not work. castor does not find
  this mistake. `#{host}`, `#{port}`, `#{path}` and `#{query}` stand for the parts of the request.
- `fixed_response_config` answers without a target. `status_code` is a text such as `"404"`, and `content_type` and
  `message_body` are optional.

`aws.listener_rule` is only for an application load balancer. AWS starts with the lowest `priority`, and the first rule
whose conditions are all true takes the request. The action of the listener is for the other requests. The `field` of a
`RuleCondition` is one of these, and one of its `values` is enough:

| `field` | `values` |
| --- | --- |
| `"host-header"` | Hosts such as `"*.example.com"` |
| `"path-pattern"` | Paths such as `"/images/*"` |
| `"http-header"` | Values of the header with the name `http_header_name` |
| `"http-request-method"` | Methods such as `"GET"` |
| `"source-ip"` | CIDR blocks, IPv4 or IPv6 |

In the first three, `*` is for any characters, and `?` for one. A condition has three values at most. A rule has five values
and five wildcards at most, and only `"http-header"` can be there more than once.

## RDS databases

castor offers the engines `"postgres"`, `"mysql"` and `"mariadb"` of RDS. It does not offer Aurora, read replicas or the
other engines yet.

```python
subnets = aws.db_subnet_group(
    name        = "shop",
    description = "The private subnets of the shop",
    subnets     = [private_a, private_b],
)
aws.db_instance(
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

## Hosted zones

A hosted zone holds the DNS records of one domain. A public zone answers the whole internet. A zone with `vpcs` is
private: it answers only the resources in those VPCs.

```python
aws.route53_hosted_zone(name = "example.com", account = production)
aws.route53_hosted_zone(name = "corp.example.com", account = production, vpcs = [app, database])
```

- The VPCs of a private zone can be in any region. Each one needs `enable_dns_support = True` and
  `enable_dns_hostnames = True`.
- castor takes only VPCs of the zone's own account. For another account, AWS needs an authorization, which castor does not
  have.
- A private zone has 300 VPCs at most. Its name can have one label, such as `internal`.
- A VPC cannot have two private zones with the same name.
- In a VPC with a private zone, the zone hides the public zone of the same name. A name that only the public zone has then
  gets no answer.
- AWS cannot change a public zone into a private one, or a private one into a public one.

## DNS records

The `name` of a record is the whole name, such as `www.example.com`, and not only `www`. It must be the
name of the zone, or end with a dot and that name. A record with an `alias_target` answers with the addresses of a load
balancer:

```python
zone = aws.route53_hosted_zone(name = "example.com", account = production)
aws.route53_record_set(
    hosted_zone  = zone,
    name         = "www.example.com",
    type         = "A",
    alias_target = AliasTarget(load_balancer = balancer),
)
aws.route53_record_set(
    hosted_zone      = zone,
    name             = "example.com",
    type             = "TXT",
    ttl              = 300,
    resource_records = ['"v=spf1 -all"'],
)
```

The types are `A`, `AAAA`, `CAA`, `CNAME`, `MX`, `NS`, `SRV` and `TXT`. AWS needs the quotes inside a `TXT` value.

- A name can have lowercase letters, digits, hyphens and underscores. It can start with `*.`, except for the type
  `NS`.
- `alias_target` is only for the type `A`. `AliasTarget` also takes `evaluate_target_health`, which is `False` by
  default.
