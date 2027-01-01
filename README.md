# castor

[![CI](https://github.com/c4milo/castor/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/castor/actions/workflows/ci.yml?query=branch%3Amain)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

castor is a command-line tool for infrastructure as code, designed for runs that nobody watches. You declare the
resources of AWS and CoreWeave, such as networks, instances and buckets, in files. The goal is that castor makes the
account match them. You can also declare the image that a physical server starts from.

These are the main differences from Terraform:

- **No state file.** castor will find the resources at the provider by their names, or by what else identifies them, such as
  the route table of a route. So there is no record of the last run to store or repair.
- **A more expressive language.** The files are in [Starlark](https://github.com/bazelbuild/starlark), a small language
  with the syntax of Python. You write your own functions, and castor checks the types of their parameters.
- **Checks across resources.** castor refuses a subnet outside its VPC, for example, before any call to a provider.

> [!WARNING]
> castor is in development, and there is no release yet. Today it formats and checks the files, shows what they
> declare, and builds [container images](docs/images.md) in the OCI format, without Docker. From them, it makes
> [ISO images](docs/iso_images.md) that install them on a computer, and [disk images](docs/disk_images.md) that a virtual
> machine starts from. With `castor apply --dry-run`, it also prints what it would create, change or replace in an emulator
> of AWS on your computer, and in which order. `castor adopt` prints the code for networks that the emulator has. castor
> does not call AWS or CoreWeave yet, so it cannot create or change a resource there. Through [Redfish](docs/redfish.md),
> it can attach an ISO image to an emulator of a server. It cannot reach a real server until it has HTTPS, and we tested
> the start from the image only with the emulator in castor's own tests.

This 43-second video shows the [JSON](docs/json.md) that castor prints for files with mistakes and for a correct file.
Since the video, an error has more members, such as `headline` and `help`:

https://github.com/user-attachments/assets/ee492700-14b9-48a3-a162-0f8b2c9f4dc1

This file, `web.star`, has a mistake. The subnet is outside its VPC:

```python
production = aws_account(name = "production", id = "222222222222")
virginia = aws_region(account = production, name = "us-east-1")

vpc = aws_vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws_subnet(
    name              = "web-a",
    vpc               = vpc,
    cidr_block        = "10.1.0.0/24",
    availability_zone = "us-east-1a",
)
```

`castor show web.star` refuses the file, and shows the place:

```text
  ✗ 10.1.0.0/24 is outside 10.0.0.0/16, the block of the VPC web

    web.star:8:25  aws_subnet "web-a"

    5 │ subnet = aws_subnet(
    6 │     name              = "web-a",
    7 │     vpc               = vpc,
    8 │     cidr_block        = "10.1.0.0/24",
      │                         ^^^^^^^^^^^^^

    in    cidr_block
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
| `castor show [--json] [--arguments <values.json>] <file>` | Checks the file, and prints each image, each data source and each resource in it. It reads nothing from AWS |
| `castor build [--arguments <values.json>] [--secure-boot-key <key file>] <file> <folder>` | Checks the file, and writes each image that it declares into the folder. An ISO image, and a disk image with a certificate, need the private key of the certificate |
| `castor apply [--dry-run] [--json] [--arguments <values.json>] <file>` | Checks the file, and [attaches the ISO image](docs/redfish.md#attach-the-image) of each host that it declares. It cannot change another resource yet. With `--dry-run`, it changes nothing, and prints what it would create, change or replace in an emulator of AWS and at the BMCs, and in which order |
| `castor run [--force] [--json] [--arguments <values.json>] <file> <host> boot_iso` | Restarts the host, and [starts it once from its ISO image](docs/redfish.md#start-a-host-from-the-image) |
| `castor adopt [--json] <filter>...` | Prints the code that declares the network resources that the filter finds in an emulator of AWS. [Adopt resources that exist](docs/adopt.md) has the filters |
| `castor fmt <path>...` | Formats each file, and each `.star` file in a folder |
| `castor secrets <command>` | Makes a key, and writes the [encrypted files](docs/secrets.md) that `encrypted_secret` reads |
| `castor help` | Prints the commands |

`castor show` prints a resource with the line that declares it, and with castor's defaults for the arguments that the file
leaves out:

```text
aws_subnet "web-a"  # instance.star:7
    vpc                             = aws_vpc "web"
    cidr_block                      = "10.0.0.0/24"
    availability_zone               = "us-east-1a"
    map_public_ip_on_launch         = False
    assign_ipv6_address_on_creation = False
```

A list, a dict or a record takes more lines when its line has more than 100 columns, as `castor fmt` writes it. A string
and a reference stay on one line. In a terminal, the output also has colors, a vertical line that joins the arguments of
each resource, and a check mark before the last line. A pipe and a file get only the text. Set `NO_COLOR=1` to get only
the text in a terminal too, or `CLICOLOR_FORCE=1` to get the colors in a pipe.

![`castor show examples/instance.star` in a terminal: each resource has a bold title, a vertical line beside its arguments, and a color for each kind of value](docs/show.png)

The exit status is 1 when a file has a mistake or castor cannot finish, and 2 when the command line is wrong.

### Format the files

`castor fmt` gives each file the same layout, and prints the name of each file that it changes. It writes into the file
itself, so commit your changes before you run it. When a call has a line
for each argument, the values start in one column:

```python
subnet = aws_subnet(
    name              = "web-a",
    vpc               = vpc,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
)
```

A call that fits on one line goes on one line. To keep a line for each argument, put a comma after the last one. A blank
line between two arguments starts a new column.

`castor fmt --check` changes nothing. It prints the name of each file that is not formatted, and then its exit status
is 1. In a folder, castor skips hidden folders and symbolic links. castor uses the
formatter of [alondra](https://github.com/c4milo/alondra#the-formatter), whose README lists all the rules.

### See what castor would change in an emulator

`castor apply` will make the provider match your files. Today it can change only the
[ISO image of a host](docs/redfish.md#attach-the-image). With `--dry-run`, it prints what it would do and changes nothing.

For resources of AWS, it works only with `--dry-run`. For these, castor sends signed requests to an emulator of AWS, such as
[moto](https://github.com/getmoto/moto). It accepts only an `http` URL on this computer, so it cannot send a request to AWS.

Start moto with [uv](https://docs.astral.sh/uv/):

```sh
uvx --from 'moto[server]' moto_server -p 4566
```

Write a file `credentials`. By default, moto accepts any values, but castor needs all three:

```ini
[default]
aws_access_key_id = test
aws_secret_access_key = test
aws_session_token = test
```

Then, in another terminal, run castor:

```sh
export AWS_ENDPOINT_URL=http://127.0.0.1:4566
export AWS_SHARED_CREDENTIALS_FILE=credentials
castor apply --dry-run examples/instance.star
```

In an empty emulator, castor prints `create` for each resource. castor uses these variables:

| Variable | Value |
| --- | --- |
| `AWS_ENDPOINT_URL` | The URL of the emulator |
| `AWS_SHARED_CREDENTIALS_FILE` | A file with temporary credentials for the emulator. castor does not read `~/.aws/credentials` by default |
| `AWS_PROFILE` | The profile in that file. Without it, castor uses `default` |
| `AWS_REGION` | Only for `castor adopt`: the region that castor asks for the regions of the account. Without it, castor asks `us-east-1` |

castor finds a resource by its tag `castor:name`, which has the `name` from the file. castor cannot create resources of
AWS yet, so make them in the emulator with another tool, such as the AWS CLI, and give them this tag. castor cannot find a resource
without the tag, and prints `create` for it, unless the file gives its ID with
[`adopt`](docs/aws.md#adopt-a-resource-that-exists). It finds a resource that has no tags, such as a route, by what
identifies it at AWS.

For each resource that is missing or different, castor prints what it would do: `create`, `change` or `replace`. After
it, castor names the resources that it must finish first, and those that it cannot compare yet. For one without a name,
it prints the function and the line of the call. When one line declares several, as in a loop, their number is before
the function:

```text
aws_nat_gateway "web-a"  # network.star:12
    create, after aws_subnet "web-a", aws_eip "web-a", aws_vpc_gateway_attachment (network.star:8)
```

castor leaves out a resource that is the same in the emulator, because it is ready. [Order of the
calls](docs/aws.md#order-of-the-calls) says how castor finds the others.

For each field that differs, castor prints the value in the file, the value in the emulator, and whether AWS can change
the field. For a reference to another resource, the second value is an ID, an ARN or the name of a service. For
`user_data`, castor prints no values:

```text
aws_subnet "web-a"  # network.star:5
    change
    ID subnet-0a1b2c3d4e5f60718
    map_public_ip_on_launch: AWS can change it
        file: False
        AWS:  True
```

castor also prints each resource that it cannot compare yet, and each one that has the tag `castor:name` but is not in the
files. The last line has the totals:

```text
1 to create, 3 to change, 0 to replace, 8 the same, 0 not compared, 1 not declared
```

castor compares the functions of the rows "Networks" and "Instances and volumes" [below](#what-a-file-can-declare), except
`aws_launch_template` and `aws_auto_scaling_group`. It does not compare the resources of CoreWeave yet. A file that has only
resources of CoreWeave and Redfish needs no emulator of AWS. castor cannot compare a file that names more than one AWS
account. For a BMC, it compares the [image in the drive of each host](docs/redfish.md#attach-the-image). A difference does
not change the exit status.

When a file has [data sources](docs/aws.md#data-sources), castor reads them first. It then runs the file again with their
values, and does the checks that need them. It prints each data source with its ID before the differences.

### Write code for resources that exist

`castor adopt` takes a filter, and prints the code that declares what it finds. This is the code for one subnet, which
looks up its VPC:

```console
$ castor adopt --id subnet-0a1b2c3d4e5f60718
account = aws_account(name = "123456789012", id = "123456789012")
us_east_1 = aws_region(account = account, name = "us-east-1")

vpc_0fedcba9876543210 = aws.data.vpc(region = us_east_1, id = "vpc-0fedcba9876543210")

web_a_subnet = aws_subnet(
    name              = "web-a",
    vpc               = vpc_0fedcba9876543210,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
    tags              = {"Name": "web-a"},
)
...
```

The other filters are `--vpc`, `--region` and `--tag`. To save the code, add `> web.star`: what castor leaves out goes to
the standard error. The command only reads from the account. Like `castor apply --dry-run`, it works only with an
emulator, and needs the variables of the table above. [Adopt resources that exist](docs/adopt.md) has the details, and
[examples/adopted_network.star](examples/adopted_network.star) is the code for a whole VPC.

### Read the output with a program

With `--json`, `castor show`, `apply`, `run` and `adopt` print one JSON object on each line, for a script or an AI agent to
read. Each resource of `show` and `apply --dry-run` has its place in the files, its account and region or its zone, and its
arguments. For `apply --dry-run`, it also has the action, the resources that it waits for, and the differences. This prints
the ingress rules of the example:

```console
$ castor show --json examples/instance.star |
    jq -c 'select(.function == "aws_security_group") | {name, line, ingress: .arguments.ingress}'
{"name":"web","line":21,"ingress":[{"from_port":443,"to_port":443,"cidr_ip":"0.0.0.0/0","self":false}]}
```

A mistake is a line too, with its place:

```json
{"type":"error","kind":"type","message":"aws_subnet: for parameter vpc: got InternetGateway, want Vpc","file":"web.star","line":7,"column":25,"headline":"vpc has the wrong type","function":"aws_subnet","parameter":"vpc","note":"got InternetGateway, want Vpc"}
```

The last line of a complete output is always a summary. [JSON output](docs/json.md) lists the lines and their members.

## What a file can declare

| Area | Functions |
| --- | --- |
| Location | `aws_account`, `aws_region` |
| [Data sources](docs/aws.md#data-sources): resources that castor only reads | `aws.data.vpc`, `aws.data.subnet`, `aws.data.security_group` |
| Networks | `aws_vpc`, `aws_vpc_cidr_block`, `aws_subnet`, `aws_internet_gateway`, `aws_egress_only_internet_gateway`, `aws_vpc_gateway_attachment`, `aws_nat_gateway`, `aws_route_table`, `aws_route`, `aws_subnet_route_table_association`, `aws_vpc_peering_connection`, `aws_transit_gateway`, `aws_transit_gateway_attachment`, `aws_transit_gateway_route_table`, `aws_transit_gateway_route_table_association`, `aws_transit_gateway_route_table_propagation`, `aws_transit_gateway_route`, `aws_customer_gateway`, `aws_vpn_gateway`, `aws_vpn_connection`, `aws_vpn_connection_route`, `aws_vpc_endpoint`, `aws_vpc_endpoint_service`, `aws_vpc_endpoint_service_permissions`, `aws_security_group`, `aws_prefix_list`, `aws_network_acl`, `aws_network_acl_entry`, `aws_subnet_network_acl_association`, `aws_dhcp_options`, `aws_vpc_dhcp_options_association`, `aws_flow_log` |
| Instances and volumes | `aws_image`, `aws_instance`, `aws_eip`, `aws_eip_association`, `aws_network_interface`, `aws_network_interface_attachment`, `aws_volume`, `aws_volume_attachment`, `aws_launch_template`, `aws_auto_scaling_group` |
| Load balancers and DNS | `aws_load_balancer`, `aws_target_group`, `aws_listener`, `aws_listener_rule`, `aws_route53_hosted_zone`, `aws_route53_record_set` |
| Databases | `aws_db_instance`, `aws_db_subnet_group`, `aws_db_parameter_group` |
| Storage and access | `aws_s3_bucket`, `aws_s3_bucket_policy`, `aws_secrets_manager_secret`, `aws_iam_role`, `aws_iam_managed_policy`, `aws_iam_instance_profile`, `aws_iam_oidc_provider`, `aws_iam_saml_provider` |
| CoreWeave networks and clusters | `coreweave_networking_vpc`, `coreweave_cks_cluster` |
| CoreWeave object storage | `coreweave_object_storage_bucket`, `coreweave_object_storage_bucket_versioning`, `coreweave_object_storage_bucket_lifecycle_configuration`, `coreweave_object_storage_bucket_policy`, `coreweave_object_storage_bucket_settings`, `coreweave_object_storage_bucket_inventory`, `coreweave_object_storage_access_key`, `coreweave_object_storage_organization_access_policy` |
| CoreWeave access and registry | `coreweave_iam_service_account`, `coreweave_iam_access_policy`, `coreweave_workload_federation_oidc_config`, `coreweave_iam_service_account_oidc_trust_config`, `coreweave_container_registry_namespace`, `coreweave_container_registry_access_configuration`, `coreweave_container_registry_lifecycle_policy` |
| CoreWeave inference and sandboxes | `coreweave_inference_capacity_claim`, `coreweave_inference_gateway`, `coreweave_inference_deployment`, `coreweave_inference_hot_load`, `coreweave_sandbox_managed_runner` |
| CoreWeave telemetry relay | `coreweave_observability_telemetry_relay_endpoint_https`, `coreweave_observability_telemetry_relay_endpoint_s3`, `coreweave_observability_telemetry_relay_pipeline` |
| Redfish, for physical servers | `redfish_service`, `redfish_computer_system`, `redfish_virtual_media` |
| Images | `oci_image`, `iso_image`, `disk_image` |

castor has no function for an IAM user, a group or an access key, because an access key works until somebody deletes it.
A program outside AWS can assume a role instead. [examples/github_deploy.star](examples/github_deploy.star) declares one
that GitHub Actions uses to deploy a website.

For the `user_data` of an instance and the values of `engine_env`, a file can write `mask(text)`. `castor show` then prints
`(masked)`, for example in the log of a CI job. This hides the text only from castor's output: it is still in the file and
in git. [Keep a value out of the output](docs/functions.md#keep-a-value-out-of-the-output) has the details.

[AWS resources](docs/aws.md) has the arguments, the defaults and the rules of each `aws_` function,
[CoreWeave resources](docs/coreweave.md) has those of each `coreweave_` function, and [Redfish](docs/redfish.md) has those
of each `redfish_` function.
[examples/shared_network.star](examples/shared_network.star) puts servers into a VPC that another team owns.
[examples/bucket.star](examples/bucket.star) declares a bucket with encryption, lifecycle rules and a copy in another region.
[OCI images](docs/images.md) explains `oci_image`, and how to run an image with Podman or Docker.
[examples/host_system.star](examples/host_system.star) makes one from a root file system with systemd, and an ISO image.
[ISO images](docs/iso_images.md) explains `iso_image`, and how to install an image on a computer with it.
[examples/install_images.star](examples/install_images.star) makes one for each machine of a rack, for amd64 and arm64.
[Disk images and AMIs](docs/disk_images.md) explains `disk_image` and `aws_image`, and [examples/ami.star](examples/ami.star)
declares an instance that starts from an AMI with one program.

## Compute the blocks of subnets

`cidr_subnet` gives one part of a block of IP addresses, so that you do not write the block of each subnet by hand. The
prefix length sets the size of the part: a `/20` has 4096 addresses, and a larger number gives a smaller part. `index`
is its position, from 0:

```python
cidr_subnet(cidr_block = "10.0.0.0/16", prefix_length = 20, index = 4)  # "10.0.64.0/20"
```

A subnet keeps its block when you add, remove or sort the others, because each one states its position.
[examples/subnets.star](examples/subnets.star) uses the function for a VPC in three zones.

`cidr_overlaps` finds the blocks that overlap in a list. [examples/networks.star](examples/networks.star) uses it to
check the VPCs of two accounts and the network of an office. [Built-in functions](docs/functions.md) explains both, and
also `cidr_address` and `cidr_contains`.

## Check and read names

Many companies put the parts of a name in a fixed order, such as the team, the content and the environment in
`payments-invoices-prod`. When a part can have a hyphen too, as in `data-platform-click-logs-staging`,
`name.split("-")` cannot tell the parts apart. A regular expression that lists the teams and the environments can. The
functions of `regex` use one to check a name and to read its parts, and need no `load`.
[examples/bucket_names.star](examples/bucket_names.star) makes the tags of each bucket from its name:

```python
BUCKET_NAME = r"^(?P<team>payments|data-platform)-(?P<content>[a-z0-9-]+)-(?P<environment>prod|staging)$"

def bucket(name: str) -> S3Bucket:
    match = regex.search(BUCKET_NAME, name)
    if match == None:
        fail("%s is not a team, a content and an environment" % name)
    return aws_s3_bucket(
        name       = name,
        region     = virginia,
        versioning = "Enabled" if match.named["environment"] == "prod" else None,
        tags       = {part: text for part, text in match.named.items() if text != None},
    )

bucket("payments-invoices-prod")
```

A name that does not match stops the run. [Built-in functions](docs/functions.md#check-and-read-names) explains the
pattern, and how to find, replace and split with `regex`.

## Set up an instance

`cloud_config` writes the user data that cloud-init reads when an instance starts for the first time. castor checks the
names and the values before the instance starts. For a mistake, cloud-init only writes a warning to a log on the instance:

```python
user_data = cloud_config(
    packages    = ["nginx"],
    write_files = [cloud_init.WriteFile(path = "/etc/motd", content = "Welcome\n", permissions = "0644")],
)
```

[User data for cloud-init](docs/cloud_config.md) explains the function, and what castor cannot check.
[examples/web_servers.star](examples/web_servers.star) sets up two web servers with it.

## Write your own functions

For cloud resources, castor has functions only for the plain resources of a provider, and none for a service or an
environment. You write those in Starlark, and `load` them from other files. [examples/cells.star](examples/cells.star)
declares 114 resources in two regions, with one call for each region:

```python
load("cells/cell.star", "cell")

production = aws_account(name = "production", id = "222222222222")

cell(
    "us-east",
    production,
    "us-east-1",
    prefix   = "10.16",
    image_id = "ami-0123456789abcdef0",
    domain   = "us-east.example.com",
)
cell(
    "eu-west",
    production,
    "eu-west-1",
    prefix   = "10.17",
    image_id = "ami-0fedcba9876543210",
    domain   = "eu-west.example.com",
)
```

- Every path in `load` starts at the folder of the file that you give to castor, also in a loaded file. No part of the
  path can be `.`, `..` or a symbolic link.
- The parameters and the result of each `def` need a type, such as `vpc: Vpc` and `-> Subnet`. The type of a resource
  has the name of its function without `aws_`, `coreweave_` or `redfish_`: `aws_vpc_endpoint` returns a `VpcEndpoint`. But
  `redfish_service` returns a `RedfishService`. `oci_image` returns an `OciImage`, `iso_image` an `IsoImage`,
  and `disk_image` a `DiskImage`.
- A `for` or an `if` statement must be inside a `def`. A list comprehension also works outside one.
- `struct(...)` groups several values in one result, as in [examples/cells/network.star](examples/cells/network.star).

[Alondra](https://github.com/c4milo/alondra) runs the files. Its README describes the language.

## Give each environment its own values

Production and staging often have the same resources with different values, such as the account and the number of zones.
Put the resources in a function, and give each environment a small file that calls it.
[examples/environments/staging.star](examples/environments/staging.star) has only the values of staging:

```python
load("network.star", "main")

main(
    environment = "staging",
    account_id  = "333333333333",
    region      = "us-east-1",
    cidr_block  = "10.1.0.0/16",
    zones       = ["a"],
)
```

`castor show examples/environments/staging.star` shows staging. A value that is missing or has the wrong type is an error
before any code runs, with its position. Do not put a secret in such a file. Use an [encrypted file](docs/secrets.md) for it.

When another program has the values, such as a script or a CI job, it can give them as JSON. This is
[examples/environments/staging.json](examples/environments/staging.json):

```json
{
  "environment": "staging",
  "account_id": "333333333333",
  "region": "us-east-1",
  "cidr_block": "10.1.0.0/16",
  "zones": ["a"]
}
```

With `--arguments`, castor calls the function `main` of the file, and each member of the object is one argument. This
shows the same resources as `staging.star`:

```sh
castor show --arguments examples/environments/staging.json examples/environments/network.star
```

- `castor build`, `apply` and `run` take the option too. The path `-` means the standard input.
- An object gives a dict, an array gives a list, and `null` gives `None`. `1` is an `int`, and `1.0` is a `float`.
- For a value of the wrong type, the message shows the parameter of `main`, and not the line of the JSON.
- Without the option, castor does not call `main`. When the file then declares nothing, castor prints a warning.
- Put no secret in the JSON. `castor show` prints the arguments of each resource, and a message can have a value in it.
  [`mask`](docs/functions.md#keep-a-value-out-of-the-output) hides a value only after `main` gives it to `mask`.

A Zig program can call the same function with its own values. [Use castor from a Zig program](docs/library.md) explains how.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to check a change and how to add a resource. Report a vulnerability in
private, as [SECURITY.md](SECURITY.md) describes. This project has a [code of conduct](CODE_OF_CONDUCT.md).
