# castor

castor reads Starlark files that declare the resources of an AWS account. The goal is a tool that makes the account
match the files, with no state file. Today it checks the files, shows what they declare, and builds the
[OCI images](#oci-images) in them. It does not call AWS yet.

```python
production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")

vpc = aws_vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws_subnet(name = "web-a", vpc = vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
```

## Try it

You need Zig 0.16.0.

```sh
zig build --release
zig-out/bin/castor show examples/instance.star
```

`castor show` prints each image and then each resource, in the order of the calls. This is one of them:

```text
aws_subnet "web-a"  # instance.star:7
    vpc = aws_vpc "web"
    cidr_block = "10.0.0.0/24"
    availability_zone = "us-east-1a"
    map_public_ip_on_launch = False
```

When something is wrong, it shows the place in the file, and the exit status is 1:

```text
  ✗ aws_subnet: for parameter cidr_block: 10.1.0.0/24 is outside 10.0.0.0/16, the block of the VPC web
    instance.star:7:20

    7 │ subnet = aws_subnet(name = "web-a", vpc = vpc, cidr_block = "10.1.0.0/24", availability_zone = "us-e…
      │                    ^
```

## The resources

`aws_account` takes `name` and `id`, the 12 digits of the account. The name is for the files and the messages: AWS
does not know it. `aws_region` takes `account` and `name`. The two say where the resources belong, and castor never
creates an account. A second call with the same values gives the same account or region. One account cannot have regions
of two partitions, such as `us-east-1` and `cn-north-1`.

castor refuses a region that is not in the table of [lib/aws/region.zig](lib/aws/region.zig). It also refuses a zone after
the last one that the table has for the region. For some regions, such as those of China and GovCloud, the table has no
last zone, and castor accepts every letter from `a` to `z`. For a local zone or a Wavelength zone, castor checks only the
form of the name. When AWS opens a region or a zone, add it to the table.

Every other function declares one resource. A `?` marks an argument that you can leave out. Each resource marked with
a `*` also takes `tags`, a dict of strings. A file can give a resource 48 tags, and cannot set `Name` or a key that
starts with `aws:` or `castor:`.

**Networks**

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

**Instances and volumes**

| Function | Arguments |
| --- | --- |
| `aws_instance` * | `name`, `subnet`, `image_id`, `instance_type`, `security_groups`, `iam_instance_profile?`, `user_data?`, `disable_api_termination?` |
| `aws_eip` * | `name`, `region`, `instance?` |
| `aws_volume` * | `name`, `region`, `availability_zone`, `size` in GiB, `volume_type?`, `iops?`, `throughput?`, `encrypted?` |
| `aws_volume_attachment` | `volume`, `instance`, `device` |
| `aws_launch_template` * | `name`, `region`, `image_id`, `instance_type`, `security_groups`, `iam_instance_profile?`, `user_data?` |
| `aws_auto_scaling_group` * | `name`, `launch_template`, `subnets`, `min_size`, `max_size`, `desired_capacity?`, `target_groups?`, `health_check_type?`, `health_check_grace_period?` |

`iops` is for the volume types `gp3`, `io1` and `io2`, and the last two need it. `throughput`, in MiB per second, is
only for `gp3`. `user_data` has 16 KiB or less. Put no secret in it, because each person who may describe the instance
can read it.

**Load balancers and DNS**

| Function | Arguments |
| --- | --- |
| `aws_load_balancer` * | `name`, `type`, `scheme`, `subnet_mappings`, `security_groups`, `load_balancer_attributes?` |
| `aws_target_group` * | `name`, `vpc`, `protocol`, `port`, `targets?`, `target_group_attributes?`, and the [health check](#load-balancers) |
| `aws_listener` | `load_balancer`, `port`, `protocol`, `target_group` |
| `aws_route53_hosted_zone` * | `name`, `account` |
| `aws_route53_record_set` | `hosted_zone`, `name`, `type`, and either `ttl` and `resource_records`, or `alias_target` |

**Storage and access**

| Function | Arguments |
| --- | --- |
| `aws_s3_bucket` * | `name`, `region`, `versioning?` |
| `aws_iam_role` * | `name`, `account`, `assume_role_policy`, `policies?`, `managed_policies?`, `managed_policy_arns?` |
| `aws_iam_managed_policy` | `name`, `account`, `statements` |
| `aws_iam_instance_profile` | `name`, `role` |

`versioning` is `"Enabled"` or `"Suspended"`.

Most names are those of the resource types of AWS CloudFormation, with underscores: `MapPublicIpOnLaunch` is
`map_public_ip_on_launch`. [src/aws/aws.zig](src/aws/aws.zig) lists the names that differ. An argument that names
another resource takes the result of its function, and not an ID.

castor has these defaults and rules of its own:

- `aws_volume` has the type `gp3` and is encrypted, unless the file says otherwise.
- `aws_security_group` needs `egress`. Without it, AWS lets all traffic out.
- `aws_load_balancer` needs `type` and `scheme`. Without them, AWS makes a public application load balancer.
- `aws_instance`, `aws_launch_template` and `aws_load_balancer` need a security group. Without one, AWS gives an
  instance the default group of the VPC, and a network load balancer none.
- Two resources of one function cannot have the same `name` in one region, or in one account for IAM and Route 53. The
  name of a bucket is unique in all regions and accounts. Two record sets can have the same name when their types
  differ and neither is a `CNAME`. The names of security groups and of IAM ignore case. castor will find a resource
  again by its name.
- Four things need an earlier call of `aws_vpc_gateway_attachment` for their VPC, because AWS refuses them without it:
  a NAT gateway, a public load balancer, an `aws_eip` with an `instance`, and a route to an internet gateway.

### Security group rules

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

### IAM policies

A policy is a list of `Statement`. A role can have inline policies, in `policies`, and share managed policies:

```python
read_files = aws_iam_managed_policy(
    name = "read-files",
    account = production,
    statements = [Statement(actions = ["s3:GetObject"], resources = ["arn:aws:s3:::example-files/*"])],
)
role = aws_iam_role(
    name = "storage",
    account = production,
    assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")],
    policies = {"write-logs": [Statement(actions = ["s3:PutObject"], resources = ["arn:aws:s3:::example-logs/*"])]},
    managed_policies = [read_files],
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

### Auto scaling groups

AWS starts, checks and replaces the instances of an `aws_auto_scaling_group`. The files declare the group and its
launch template, and not the instances. Use the group for instances that keep no data, because AWS can terminate any
of them.

- Without `desired_capacity`, the group starts with `min_size` instances.
- `health_check_type` is `"EC2"`, or `"ELB"` to replace an instance that fails the check of its load balancer.
- Each new instance of the group gets the `tags` of the group.

### Load balancers

castor offers network load balancers, `type = "network"`. The `scheme` is `"internet-facing"` or `"internal"`.

```python
balancer = aws_load_balancer(
    name = "web",
    type = "network",
    scheme = "internet-facing",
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

### DNS records

`name` is the whole name, inside its zone. An `alias_target` answers with the addresses of a load balancer:

```python
zone = aws_route53_hosted_zone(name = "example.com", account = production)
aws_route53_record_set(hosted_zone = zone, name = "www.example.com", type = "A", alias_target = AliasTarget(load_balancer = balancer))
aws_route53_record_set(hosted_zone = zone, name = "example.com", type = "TXT", ttl = 300, resource_records = ['"v=spf1 -all"'])
```

The types are `A`, `AAAA`, `CAA`, `CNAME`, `MX`, `NS`, `SRV` and `TXT`. AWS needs the quotes inside a `TXT` value.

- `aws_route53_hosted_zone` is a public hosted zone.
- A name can have lowercase letters, digits, hyphens and underscores. It can start with `*.`, except for the type
  `NS`.
- `alias_target` is only for the type `A`. `AliasTarget` also takes `evaluate_target_health`, which is `False` by
  default.

## OCI images

`oci_image` declares a container image. It needs no Dockerfile and no Docker:

```python
image = oci_image(
    name = "server",
    files = {
        "/usr/bin/server": "build/server",
        "/etc/ssl/certs/ca-certificates.crt": "certificates/ca-certificates.crt",
    },
    architecture = "amd64",
    entrypoint = ["/usr/bin/server", "--port", "8080"],
)
```

| Argument | Value |
| --- | --- |
| `name` | 128 characters at most: lowercase letters and digits, with `.`, `_`, `__` or hyphens between them, such as `web-server` |
| `files` | From the path of each file in the image to its path on this computer, which starts at the folder of the file that you give to castor |
| `architecture` | `"amd64"` or `"arm64"` |
| `entrypoint` | The program, by its path in the image, and its arguments |

`castor build` writes each image into a folder with its name, and prints its digest:

```console
$ castor build server.star out
sha256:7aa18cd1d25e7af3602315bdbd695753d9e6ca0c6c5d403be253d0609d067167  out/server
```

The folder is an [OCI image layout](https://github.com/opencontainers/image-spec/blob/main/image-layout.md). Podman runs
it as it is, and Docker and OrbStack can load it:

```sh
podman run oci:out/server
tar -C out/server -c . | docker load
```

The image has no tag. `docker load` prints its ID, and `docker run <ID>` runs it. The computer needs the architecture of
the image, or an emulator for it.

- **An image has only the files in the list.** There is no base image, so a program that needs a shared library or a
  certificate needs its file in the list too.
- **The same declaration and the same files give the same digest** on each computer, with the same version of castor.
  castor leaves out the time and the owner of each file. An executable file gets the mode `0755`, and any other file
  `0644`. All of them belong to root.
- **The program runs as root**, in the folder `/`. The image sets no user and no environment variables. Set them where
  you run the container.
- **`image.digest` is the digest**, and a file can use it like any other string. `castor show` reads the files of
  each image to compute it.
- **castor does not push an image to a registry yet.** The layer is not compressed, and a tool that compresses it changes
  the digest.
- castor refuses an `entrypoint` that cannot run: a file that is missing or not executable, or that is no Linux program
  for the architecture. To run a script, name its interpreter first, and put it in the list. castor does not look for
  missing shared libraries.
- A file must be smaller than 8 GiB.
- A path on this computer in `files` cannot leave the folder of the file that you give to castor. No part of it can be
  `.`, `..` or a symbolic link. The image has no symbolic links.
- `castor build` replaces the image that `out/server` has. It refuses a folder that has files and no image layout, and a
  layout that another tool such as skopeo wrote.
- A new build does not delete the blobs of earlier builds in `blobs/sha256`. Delete the folder to free the space.
- `castor build` fails when the file declares no image.

## Build your own parts

castor has no function for a service or an environment. You write those as functions in Starlark, and `load` them.
[examples/cells.star](examples/cells.star) declares 114 resources in two regions with one call for each region.

- The path in `load` starts at the folder of the file that you give to castor, also in a loaded file. No
  part of the path can be `.`, `..` or a symbolic link.
- The parameters and the result of each `def` need a type, such as `vpc: Vpc` and `-> Subnet`. The type of a resource
  has the name of its function without `aws_`: `aws_vpc_endpoint` returns a `VpcEndpoint`.
  `oci_image` returns an `OciImage`, with the fields `name` and `digest`.
- `struct(...)` groups several values in one result, as in [examples/cells/network.star](examples/cells/network.star).

[Alondra](https://github.com/c4milo/alondra) runs the files. Its README describes the language.
