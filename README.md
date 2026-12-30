# castor

[![CI](https://github.com/c4milo/castor/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/castor/actions/workflows/ci.yml?query=branch%3Amain)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

castor is a command-line tool for infrastructure as code, designed for runs that nobody watches. You declare AWS
resources, such as networks, instances and IAM roles, in files. The goal is that castor makes the account match them.
These are the main differences from Terraform:

- **No state file.** castor will find the resources at AWS by their names, or by what else identifies them, such as the
  route table of a route. So there is no record of the last run to store or repair.
- **A more expressive language.** The files are in [Starlark](https://github.com/bazelbuild/starlark), a small language
  with the syntax of Python. You write your own functions, and castor checks the types of their parameters.
- **Checks across resources.** castor refuses a subnet outside its VPC, for example, before any call to AWS.

> [!WARNING]
> castor is in development, and there is no release yet. Today it checks the files, shows what they declare, and builds
> [container images](docs/images.md) in the OCI format, without Docker. It does not call AWS yet, so it cannot create or
> change a resource.

This file, `web.star`, has a mistake. The subnet is outside its VPC:

```python
production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")

vpc = aws_vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws_subnet(name = "web-a", vpc = vpc, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1a")
```

`castor show web.star` refuses the file, and shows the place:

```text
  ✗ aws_subnet: for parameter cidr_block: 10.1.0.0/24 is outside 10.0.0.0/16, the block of the VPC web
    web.star:5:20

    5 │ subnet = aws_subnet(name = "web-a", vpc = vpc, cidr_block = "10.1.0.0/24", availability_zone = "us-e…
      │                    ^
```

## Try it

You need Linux or macOS, git and Zig 0.16.0. CI tests castor on Linux only.

```sh
git clone https://github.com/c4milo/castor
cd castor
zig build --release
zig-out/bin/castor show examples/instance.star
```

The program is `zig-out/bin/castor`. The other examples call it `castor`, as if its folder were on your `PATH`.

## Commands

| Command | What it does |
| --- | --- |
| `castor show <file>` | Checks the file, and prints each image and then each resource that it declares |
| `castor build <file> <folder>` | Checks the file, and writes each image that it declares into the folder |
| `castor help` | Prints the commands |

`castor show` prints a resource with the line that declares it, and with castor's defaults for the arguments that the file
leaves out:

```text
aws_subnet "web-a"  # instance.star:7
    vpc = aws_vpc "web"
    cidr_block = "10.0.0.0/24"
    availability_zone = "us-east-1a"
    map_public_ip_on_launch = False
```

The exit status is 1 when a file has a mistake or castor cannot finish, and 2 when the command line is wrong.

## What a file can declare

| Area | Functions |
| --- | --- |
| Location | `aws_account`, `aws_region` |
| Networks | `aws_vpc`, `aws_subnet`, `aws_internet_gateway`, `aws_vpc_gateway_attachment`, `aws_nat_gateway`, `aws_route_table`, `aws_route`, `aws_subnet_route_table_association`, `aws_vpc_endpoint`, `aws_security_group` |
| Instances and volumes | `aws_instance`, `aws_eip`, `aws_volume`, `aws_volume_attachment`, `aws_launch_template`, `aws_auto_scaling_group` |
| Load balancers and DNS | `aws_load_balancer`, `aws_target_group`, `aws_listener`, `aws_route53_hosted_zone`, `aws_route53_record_set` |
| Storage and access | `aws_s3_bucket`, `aws_iam_role`, `aws_iam_managed_policy`, `aws_iam_instance_profile` |
| Container images | `oci_image` |

[AWS resources](docs/aws.md) has the arguments, the defaults and the rules of each `aws_` function.
[OCI images](docs/images.md) explains `oci_image`, and how to run an image with Podman or Docker.

## Write your own functions

castor has functions only for the plain resources of AWS, and none for a service or an environment. You write those in
Starlark, and `load` them from other files. [examples/cells.star](examples/cells.star) declares 114 resources in two
regions, with one call for each region:

```python
load("cells/cell.star", "cell")

production = aws_account(name = "production", id = "222222222222")

cell("us-east", production, "us-east-1", prefix = "10.16", image_id = "ami-0123456789abcdef0", domain = "us-east.example.com")
cell("eu-west", production, "eu-west-1", prefix = "10.17", image_id = "ami-0fedcba9876543210", domain = "eu-west.example.com")
```

- Every path in `load` starts at the folder of the file that you give to castor, also in a loaded file. No part of the
  path can be `.`, `..` or a symbolic link.
- The parameters and the result of each `def` need a type, such as `vpc: Vpc` and `-> Subnet`. The type of a resource
  has the name of its function without `aws_`: `aws_vpc_endpoint` returns a `VpcEndpoint`. `oci_image` returns an
  `OciImage`.
- A `for` or an `if` statement must be inside a `def`. A list comprehension also works outside one.
- `struct(...)` groups several values in one result, as in [examples/cells/network.star](examples/cells/network.star).

[Alondra](https://github.com/c4milo/alondra) runs the files. Its README describes the language.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to check a change and how to add a resource. Report a vulnerability in
private, as [SECURITY.md](SECURITY.md) describes. This project has a [code of conduct](CODE_OF_CONDUCT.md).
