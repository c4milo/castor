# castor

[![CI](https://github.com/c4milo/castor/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/c4milo/castor/actions/workflows/ci.yml?query=branch%3Amain)
[![Zig 0.16.0](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

castor is a command-line tool for infrastructure as code, designed for runs that nobody watches. You declare the
resources of AWS and CoreWeave, such as networks, instances and buckets, in files. The goal is that castor makes the
account match them. You can also declare the image that a physical server starts from.

These are the main differences from Terraform:

- **No state to repair.** castor finds the resources at the provider by their names, or by what else identifies them, such as
  the route table of a route. An optional [state](docs/projects.md#the-state) only has a lock, and the creates that castor
  has just sent. You can delete it.
- **A more expressive language.** The files are in [Starlark](https://github.com/bazelbuild/starlark), a small language
  with the syntax of Python. You write your own functions, and castor checks the types of their parameters.
- **Checks across resources.** castor refuses a subnet outside its VPC, for example, before any call to a provider.

> [!WARNING]
> castor is in development, and there is no release yet. Today it formats and checks the files, shows what they
> declare, and builds [container images](docs/images.md) in the OCI format, without Docker. From them, it makes
> [ISO images](docs/iso_images.md) that install them on a computer, and [disk images](docs/disk_images.md) that a virtual
> machine starts from. With `castor apply --dry-run`, it also prints what it would create, change or replace in an emulator
> of AWS on your computer, and `castor apply` creates [networks](#create-a-network-in-an-emulator) and
> [AMIs](docs/disk_images.md#make-the-ami-with-castor-apply) there. `castor adopt` prints the code for networks that the
> emulator has. castor does not call AWS or CoreWeave yet, so it cannot create or
> change a resource there. Through [Redfish](docs/redfish.md), it can attach an ISO image to a server, and start the
> server from it. We tested that only with emulators, and the start from the image only with the one in castor's own tests.

This 43-second video shows the [JSON](docs/json.md) that castor prints for files with mistakes and for a correct file.
Since the video, an error has more members, such as `headline` and `help`, and the function `aws_vpc` is now `aws.vpc`:

https://github.com/user-attachments/assets/ee492700-14b9-48a3-a162-0f8b2c9f4dc1

This file, `web.star`, has a mistake. The subnet is outside its VPC:

```python
project(name = "shop")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

vpc = aws.vpc(name = "web", region = virginia, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(
    name              = "web-a",
    vpc               = vpc,
    cidr_block        = "10.1.0.0/24",
    availability_zone = "us-east-1a",
)
```

`castor show web.star` refuses the file, and shows the place:

```text
  ✗ 10.1.0.0/24 is outside 10.0.0.0/16, the block of the VPC web

    web.star:10:25  aws.subnet "web-a"

     7 │ subnet = aws.subnet(
     8 │     name              = "web-a",
     9 │     vpc               = vpc,
    10 │     cidr_block        = "10.1.0.0/24",
       │                         ^^^^^^^^^^^^^

    in    cidr_block
```

## Try it

You need Linux or macOS, git and Zig 0.16.0. CI tests castor on Linux only. The requests to an emulator use
[rotor](https://github.com/c4milo/rotor), a library for network connections, which is tested on Linux 6.17 and later. The tests
of these requests also pass on Linux 6.1. When the kernel does not allow io_uring, rotor uses epoll.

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
| `castor build [--arguments <values.json>] [--secure-boot-key <key file>] [--container-program <docker or podman>] <file> <folder>` | Checks the file, and writes each image that it declares into the folder. An ISO image, and a disk image with a certificate, need the private key of the certificate. A kernel of `linux_kernel` needs Docker or Podman |
| `castor apply [--dry-run] [--root <folder>] [--json] [--arguments <values.json>] [--secure-boot-key <key file>] [--container-program <docker or podman>] <file>` | Checks the file, and [creates its VPCs, subnets, internet gateways, elastic IPs and NAT gateways](#create-a-network-in-an-emulator), and its [EBS snapshots and AMIs](docs/disk_images.md#make-the-ami-with-castor-apply), in an emulator of AWS, or [attaches the ISO image](docs/redfish.md#attach-the-image) of each host that it declares. It can change no other resource yet. With `--dry-run`, it changes nothing, and prints what it would create, change or replace in an emulator of AWS and at the BMCs |
| `castor run [--force] [--json] [--arguments <values.json>] <file> <host> boot_iso` | Restarts the host, and [starts it once from its ISO image](docs/redfish.md#start-a-host-from-the-image) |
| `castor adopt [--json] <filter>...` | Prints the code that declares the network resources that the filter finds in an emulator of AWS. [Adopt resources that exist](docs/adopt.md) has the filters |
| `castor identity [--json] [--arguments <values.json>] <file>` | Checks the file, and prints the AWS identity (ARN) that castor uses in each account and region |
| `castor fmt <path>...` | Formats each file, and each `.star` file in a folder |
| `castor secrets <command>` | Makes your keys, and writes the [encrypted files](docs/secrets.md) that `encrypted_secret` reads |
| `castor help` | Prints the commands |

`castor show` prints a resource with the line that declares it, and with castor's defaults for the arguments that the file
leaves out:

```text
aws.subnet "web-a"  # instance.star:9
    vpc                             = aws.vpc "web"
    cidr_block                      = "10.0.0.0/24"
    availability_zone               = "us-east-1a"
    map_public_ip_on_launch         = False
    assign_ipv6_address_on_creation = False
```

A list, a dict or a record takes more lines when its line has more than 100 columns, as `castor fmt` writes it. A string
and a reference stay on one line. In a terminal, the output also has colors, a vertical line that joins the arguments of
each resource, and a check mark before the last line. A pipe and a file get only the text. Set `NO_COLOR=1` to get only
the text in a terminal too, or `CLICOLOR_FORCE=1` to get the colors in a pipe. `castor identity` and
`castor apply --dry-run` follow the same two variables.

![`castor show examples/instance.star` in a terminal: each resource has a bold title, a vertical line beside its arguments, and a color for each kind of value](docs/show.png)

The exit status is 1 when a file has a mistake or castor cannot finish, and 2 when the command line is wrong.

### Format the files

`castor fmt` gives each file the same layout, and prints the name of each file that it changes. It writes into the file
itself, so commit your changes before you run it. When a call has a line
for each argument, the values start in one column:

```python
subnet = aws.subnet(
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

`castor apply` will make the provider match your files. Today it can only
[create some networks](#create-a-network-in-an-emulator), make
[AMIs](docs/disk_images.md#make-the-ami-with-castor-apply) and change the
[ISO image of a host](docs/redfish.md#attach-the-image). With `--dry-run`, it prints what it would do and changes nothing.

For resources of AWS, castor sends signed requests to an emulator of AWS, such as
[moto](https://github.com/getmoto/moto). It accepts only a URL on this computer, so it cannot send a request to AWS. For an
emulator with TLS, see [Root certificates](#root-certificates).

Start moto with [uv](https://docs.astral.sh/uv/):

```sh
MOTO_ACCOUNT_ID=222222222222 uvx --from 'moto[server]' moto_server -p 4566
```

The number is the ID of the account in the example below. castor first asks the emulator for the account of the
credentials, and stops if it is another one.

Write a file `credentials`. By default, moto accepts any values, but castor needs all three:

```ini
[default]
aws_access_key_id = test
aws_secret_access_key = test
aws_session_token = test
```

Then, in another terminal, tell castor where the emulator and the credentials are. `AWS_ENDPOINT_URL` is the URL of the
emulator:

```sh
export AWS_ENDPOINT_URL=http://127.0.0.1:4566
export AWS_SHARED_CREDENTIALS_FILE=credentials
```

[`castor identity`](#connect-to-each-account) shows whether castor can connect:

```console
$ castor identity examples/instance.star
AWS
    first credentials
        source    AWS_SHARED_CREDENTIALS_FILE
        identity  arn:aws:sts::222222222222:user/moto

    production 222222222222
        us-east-1  arn:aws:sts::222222222222:user/moto

1 of 1 region is ready
```

Now compare the file:

```sh
castor apply --dry-run examples/instance.star
```

In an empty emulator, each resource is new.

castor finds a resource by two tags: `castor:project`, which has the name from [`project`](docs/projects.md), and
`castor:name`, which has the `name` from the file. `castor apply` gives these tags to each resource that it
creates. Make the types that it cannot create yet with another tool, such as the AWS CLI, and give them these tags. castor cannot find a resource without the tags, and shows the
one in the file as new, unless the file gives its ID with [`adopt`](docs/aws.md#adopt-a-resource-that-exists). It finds a
resource that has no tags, such as a route, by what identifies it at AWS.

The output has a block for each account and region of AWS, one for CoreWeave, and one for Redfish. Each resource has the
file and the line that declare it. An unchanged resource is only in the count `=` at the end, unless castor could
not do one of its checks:

```text
AWS › production 222222222222 › us-east-1

 ~ aws.subnet web-a  subnet-0a1b2c3d4e5f60718  instance.star:9
     map_public_ip_on_launch  True → False

 ~ aws.security_group web  sg-0a1b2c3d4e5f60718  instance.star:23
     ingress  - tcp 443 10.0.0.0/8 "HTTPS from the offices"
              + tcp 443 0.0.0.0/0

 + aws.vpc_gateway_attachment web, web  instance.star:18
 + aws.route web, 0.0.0.0/0  instance.star:20
 + aws.eip web-1  instance.star:37
 ? aws.vpc old  vpc-0a1b2c3d4e5f60718

= 5 unchanged, ~ 2 to change, + 3 new, ? 1 not declared
16 requests to AWS
```

![The output of `castor apply --dry-run` in a terminal: each sign has a color, and a bar shows the share of each count](docs/apply.png)

| Sign | The resource |
| --- | --- |
| `=` | Is unchanged |
| `~` | Differs, and AWS can change it. `stops the instance` marks a field that AWS can change only while the instance is stopped. For a host, the drive has another image, and `castor apply` can replace it |
| `±` | Differs in a field that AWS cannot change, so castor must replace it. `forces replacement` marks the field |
| `+` | Is in the file, and not in the emulator, so castor would create it. For a host, the drive is empty |
| `?` | Has the tag `castor:project` of this project in the emulator, and is not in the file |
| `·` | Has a type that castor cannot compare yet |
| `←` | Is a [data source](docs/aws.md#data-sources), which castor only reads |

For each field that differs, castor prints the value in the emulator, and then the value in the file. For a reference to
another resource, the first value is an ID, an ARN or the name of a service. For `user_data`, castor prints no values.
For the tags, the rules of a security group and the entries of a prefix list, castor prints only those that differ.

The output ends with the number of requests, which all go to the emulator today. castor uses at most half of the
[request limits](docs/aws.md#request-limits) of AWS, also with an emulator. So a file with many instances takes longer.

With `--json`, castor also prints the [order of the calls](docs/aws.md#order-of-the-calls): the resources that each one
waits for.

castor compares the functions of the rows "Networks" and "Instances and volumes" [below](#what-a-file-can-declare), except
`aws.launch_template` and `aws.auto_scaling_group`. It does not compare the resources of CoreWeave yet. A file that has only
resources of CoreWeave and Redfish needs no emulator of AWS. For a BMC, castor compares the
[image in the drive of each host](docs/redfish.md#attach-the-image). A difference does not change the exit status.

When a file has [data sources](docs/aws.md#data-sources), castor reads them first. It then runs the file again with their
values, and does the checks that need them. A line with `not checked` names a check that only AWS can do.

### Create a network in an emulator

`castor apply` without `--dry-run` creates what the file declares and the emulator does not have. It can create a VPC, a
subnet, an internet gateway and its attachment, an elastic IP, and a NAT gateway.
[examples/network_base.star](examples/network_base.star) has all of them. castor can also create
[an EBS snapshot and an AMI](docs/disk_images.md#make-the-ami-with-castor-apply).

First start moto, write the file `credentials` and set the two variables, as in
[See what castor would change in an emulator](#see-what-castor-would-change-in-an-emulator). Then run castor. This is the
terminal during the run:

```console
$ castor apply examples/network_base.star
castor: comparing 11 resources with the emulator
AWS › production 222222222222 › us-east-1   11 to create

✓ aws.vpc base                           created        0s  vpc-eac02de94470bb9bc
✓ aws.subnet public-a                    created        0s  subnet-b241563d31625a99c
✓ aws.internet_gateway base              created        1s  igw-0a122a5f4688e9cae
✓ aws.vpc_gateway_attachment base, base  created        0s
✓ aws.eip nat-a                          created        2s  eipalloc-2d94619864547d2d9
✓ aws.eip nat-b                          created        4s  eipalloc-bb90dad4fbbe0f941
✓ aws.subnet private-a                   created        4s  subnet-5cf7cdb223e24855e
✓ aws.subnet public-b                    created        4s  subnet-2edb0dc4a9069bee2

⠧ aws.nat_gateway nat-a                  creating       3s
⠧ aws.subnet private-b                   creating       4s
 ━━━━━━━━━━━━━━━━━───────  8 of 11   5s
 2 running, 1 waiting
```

![`castor apply` in a terminal, during a run in two regions: two resources exist already, each running resource has a spinner and its time, and a bar shows how many are done](docs/apply_progress.png)

At the end, the lines with a spinner and the bar disappear, and the last line has the total, such as `11 created   9s`. Run
the command again to check the result. castor lists the resources of the file that the emulator has
already, with the sign `=`:

```console
$ castor apply examples/network_base.star
castor: comparing 11 resources with the emulator
AWS › production 222222222222 › us-east-1

= aws.vpc base                           unchanged      0s  vpc-eac02de94470bb9bc
= aws.internet_gateway base              unchanged      0s  igw-0a122a5f4688e9cae
...

0 created, 11 unchanged
```

The list needs no other request. When something is new, the terminal shows the list first, and the new resources below it.
moto keeps the resources only in memory, so they are gone when you stop it.

castor creates up to 10 resources at the same time, and each one after those that it needs. When AWS refuses one, castor
skips what needs it, and creates all the others. [What castor does when a create fails](docs/aws.md#create-resources) has
the details. The exit status is 0 only when the emulator has everything that the file declares.

To stop, press Ctrl-C. castor then creates nothing more, and prints what it did. Run the same command again to go on.

The example keeps a [state](docs/projects.md#the-state) in the folder `.castor`. After a crash, the next run first
looks for what castor sent, and two runs in this folder cannot work on the project at the same time. You can delete the folder
3 minutes after the last run. Delete it also when you start moto again, so that castor does not look for what moto has lost.

When the file also needs a change, a replacement, or a resource that castor [cannot create yet](docs/aws.md#create-resources),
castor names the first one and creates nothing. It never deletes a resource.

For a screen reader, or a terminal that shows the progress wrongly, set `TERM=dumb`. castor then prints one line for each
resource that exists or has ended, and draws nothing again.

### Connect to each account

`castor identity` checks the credentials for each account and region of a file, and prints the AWS identity (ARN) that
castor uses there. It changes nothing. It does not connect to CoreWeave or to a BMC, and says so for a file with their
resources. `castor apply --dry-run` does the same check for AWS first, and compares nothing if one region fails.
[`castor adopt`](docs/adopt.md#account-and-name) has no file, so it uses the account of the first credentials.

castor starts with one set of temporary credentials, which the output calls the first credentials. For an account with a
[`role_name`](docs/aws.md#accounts-and-regions), castor then assumes that role. Without one, the first credentials must
belong to the account.

This is an example of a file with two accounts, where the second role does not trust the first credentials. Your
emulator gives other identities:

```console
$ castor identity examples/two_accounts.star
AWS
    first credentials
        source    AWS_SHARED_CREDENTIALS_FILE
        identity  arn:aws:sts::111111111111:assumed-role/ci/run-42

    staging 222222222222
        us-east-1  arn:aws:sts::222222222222:assumed-role/castor/castor

    production 333333333333
        ✗ AWS does not let these credentials assume the role
            role      arn:aws:iam::333333333333:role/deploy/castor
            identity  arn:aws:sts::111111111111:assumed-role/ci/run-42
            answer    AccessDenied: User: arn:aws:sts::111111111111:assumed-role/ci/run-42 is not authorized to perform: sts:AssumeRole on resource: arn:aws:iam::333333333333:role/deploy/castor
            help      Check that the role exists, that its trust policy names the identity, and that the identity can call sts:AssumeRole

1 of 2 regions are ready
```

An account without a region counts as one region. When one check fails, the exit status is 1. In a terminal, a region that
is ready has a green check mark, and an error is red:

![The output of `castor identity` in a terminal, for three accounts: two are ready, and AWS refuses the role of the third one](docs/identity.png)

castor takes the first credentials from the first row below that applies. The first row applies when `AWS_ACCESS_KEY_ID`
or `AWS_SECRET_ACCESS_KEY` has a value. The second row applies when `AWS_WEB_IDENTITY_TOKEN_FILE` has a value. If the
row fails, castor stops, and does not try the next one:

| Variables | Source |
| --- | --- |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_SESSION_TOKEN` | The credentials themselves |
| `AWS_WEB_IDENTITY_TOKEN_FILE`, `AWS_ROLE_ARN` | A file with the token of an identity provider, such as that of a CI service, and the role that trusts it |
| `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE` | The profile in one of these files. castor takes the keys in the credentials file. If the profile has none there, castor runs the program in its setting [`credential_process`](https://docs.aws.amazon.com/sdkref/latest/guide/feature-process-credentials.html) in the config file |

`AWS_REGION` is only for `castor adopt`: the region that castor asks for the regions of the account. Without it, castor asks
`us-east-1`.

`AWS_PROFILE` names the profile. Without it, castor uses `default`. castor reads no file in `~/.aws`, unless a variable
names it.

- castor takes only temporary credentials, which have a session token.
- castor reads the credentials file again each time that it uses these credentials, so another program can renew them.
- castor starts the program of `credential_process` without a shell, and does not show its output. If the program runs
  for more than 60 seconds, castor stops it, but not other programs that it started. A later version can use [a sign-in
  with IAM Identity Center](docs/aws.md#sign-in-with-iam-identity-center) through this program. That does not work with
  an emulator.
- castor assumes a role again before its credentials expire. `AWS_ROLE_SESSION_NAME` is the name of the session, which
  CloudTrail shows. Without it, the name is `castor`.
- Credentials work in only one partition of AWS, such as `aws` or `aws-cn`. So put the accounts of two partitions in two
  files.
- castor never prints the secret key or the session token of the credentials that it uses.

### Root certificates

`AWS_ENDPOINT_URL` can also be an `https` URL with the host `localhost`, such as `https://localhost:4566`. castor then checks
the certificate of the emulator with the root certificates of this computer, or with those in the file that `AWS_CA_BUNDLE` names:

```sh
export AWS_ENDPOINT_URL=https://localhost:4566
export AWS_CA_BUNDLE=$PWD/root.pem
```

Start the emulator with a certificate that this root signed. For moto:

```sh
MOTO_ACCOUNT_ID=222222222222 uvx --from 'moto[server]' moto_server -p 4566 -c server.pem -k key.pem
```

- With `AWS_CA_BUNDLE`, castor trusts only the certificates in that file. It is a PEM file with 1 to 256 certificates, and no
  private key. The AWS CLI reads this variable too.
- Without it, castor reads `/etc/ssl/cert.pem` on macOS. On Linux, it reads the file of the package `ca-certificates`. castor
  does not see a root certificate that you added only to the Keychain of macOS.
- The certificate of the emulator needs the subject alternative name `localhost`, the key usage `digitalSignature` and the
  extended key usage `serverAuth`. The one that `moto_server --ssl` makes has neither that name nor a key usage.
- The root certificate needs the X.509 version 3, the critical basic constraint `CA:TRUE` and the key usage `keyCertSign`.
  castor refuses one that has expired. The certificate of the emulator cannot be its own root. This makes a root:

  ```sh
  openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=emulator root" -keyout root.key -out root.pem \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign
  ```

- The server needs TLS 1.3 with the post-quantum key exchange X25519MLKEM768. OpenSSL has it since version 3.5.

### Write code for resources that exist

`castor adopt` takes a filter, and prints the code that declares what it finds. This is the code for one subnet, which
looks up its VPC:

```console
$ castor adopt --id subnet-0a1b2c3d4e5f60718
account = aws.account(name = "123456789012", id = "123456789012")
us_east_1 = aws.region(account = account, name = "us-east-1")

vpc_0fedcba9876543210 = aws.data.vpc(region = us_east_1, id = "vpc-0fedcba9876543210")

web_a_subnet = aws.subnet(
    name              = "web-a",
    vpc               = vpc_0fedcba9876543210,
    cidr_block        = "10.0.0.0/24",
    availability_zone = "us-east-1a",
    tags              = {"Name": "web-a"},
)
...
```

The other filters are `--vpc`, `--region` and `--tag`. To save the code, add `> web.star`: what castor leaves out goes
to the standard error. The command only reads from the account. Like `castor apply --dry-run`, it works only with an
emulator, and takes its credentials as [the table above](#connect-to-each-account) says. [Adopt resources that
exist](docs/adopt.md) has the details, and [examples/adopted_network.star](examples/adopted_network.star) is the code
for a whole VPC.

### Read the output with a program

With `--json`, `castor show`, `apply`, `run`, `adopt` and `identity` print one JSON object on each line, for a script or an AI
agent to read. Each resource of `show` and `apply --dry-run` has its place in the files, its account and region or its zone,
and its arguments. For `apply --dry-run`, it also has the action, the resources that it waits for, and the differences. This
prints the ingress rules of the example:

```console
$ castor show --json examples/instance.star |
    jq -c 'select(.function == "aws.security_group") | {name, line, ingress: .arguments.ingress}'
{"name":"web","line":21,"ingress":[{"from_port":443,"to_port":443,"cidr_ip":"0.0.0.0/0","self":false}]}
```

A mistake is a line too, with its place:

```json
{"type":"error","kind":"type","message":"aws.subnet: for parameter vpc: got InternetGateway, want Vpc","file":"web.star","line":7,"column":25,"headline":"vpc has the wrong type","function":"aws.subnet","parameter":"vpc","note":"got InternetGateway, want Vpc"}
```

The last line of a complete output is a summary, or an `action` for `castor run`. [JSON output](docs/json.md) lists the lines and their members.

## Name the project of a file

A file with resources needs one call of `project`. castor finds a resource by the project and the name together, so two
projects can use the same name:

```python
project(name = "shop")
```

Give each file that you run its own project, such as `shop-network` and `shop-app`. In the
regions of the file, castor lists the resources of the project that the file does not declare. [Projects](docs/projects.md) explains the name, the tags and the root folder.

## What a file can declare

| Area | Functions |
| --- | --- |
| Location | `aws.account`, `aws.region` |
| [Data sources](docs/aws.md#data-sources): resources that castor only reads | `aws.data.vpc`, `aws.data.subnet`, `aws.data.security_group` |
| Networks | `aws.vpc`, `aws.vpc_cidr_block`, `aws.subnet`, `aws.internet_gateway`, `aws.egress_only_internet_gateway`, `aws.vpc_gateway_attachment`, `aws.nat_gateway`, `aws.route_table`, `aws.route`, `aws.subnet_route_table_association`, `aws.vpc_peering_connection`, `aws.transit_gateway`, `aws.transit_gateway_attachment`, `aws.transit_gateway_route_table`, `aws.transit_gateway_route_table_association`, `aws.transit_gateway_route_table_propagation`, `aws.transit_gateway_route`, `aws.customer_gateway`, `aws.vpn_gateway`, `aws.vpn_connection`, `aws.vpn_connection_route`, `aws.vpc_endpoint`, `aws.vpc_endpoint_service`, `aws.vpc_endpoint_service_permissions`, `aws.security_group`, `aws.prefix_list`, `aws.network_acl`, `aws.network_acl_entry`, `aws.subnet_network_acl_association`, `aws.dhcp_options`, `aws.vpc_dhcp_options_association`, `aws.flow_log` |
| Instances and volumes | `aws.ebs_snapshot`, `aws.image`, `aws.instance`, `aws.eip`, `aws.eip_association`, `aws.network_interface`, `aws.network_interface_attachment`, `aws.volume`, `aws.volume_attachment`, `aws.launch_template`, `aws.auto_scaling_group` |
| [Container images](docs/aws.md#container-images) | `aws.ecr_repository`, `aws.ecr_image` |
| Load balancers and DNS | `aws.load_balancer`, `aws.target_group`, `aws.listener`, `aws.listener_rule`, `aws.route53_hosted_zone`, `aws.route53_record_set` |
| Databases | `aws.db_instance`, `aws.db_subnet_group`, `aws.db_parameter_group` |
| Storage and access | `aws.s3_bucket`, `aws.s3_bucket_policy`, `aws.s3_object`, `aws.secrets_manager_secret`, `aws.iam_role`, `aws.iam_managed_policy`, `aws.iam_instance_profile`, `aws.iam_oidc_provider`, `aws.iam_saml_provider` |
| CoreWeave networks and clusters | `coreweave.networking_vpc`, `coreweave.cks_cluster` |
| CoreWeave object storage | `coreweave.object_storage_bucket`, `coreweave.object_storage_bucket_versioning`, `coreweave.object_storage_bucket_lifecycle_configuration`, `coreweave.object_storage_bucket_policy`, `coreweave.object_storage_bucket_settings`, `coreweave.object_storage_bucket_inventory`, `coreweave.object_storage_access_key`, `coreweave.object_storage_organization_access_policy` |
| CoreWeave access and registry | `coreweave.iam_service_account`, `coreweave.iam_access_policy`, `coreweave.workload_federation_oidc_config`, `coreweave.iam_service_account_oidc_trust_config`, `coreweave.container_registry_namespace`, `coreweave.container_registry_access_configuration`, `coreweave.container_registry_lifecycle_policy` |
| CoreWeave inference and sandboxes | `coreweave.inference_capacity_claim`, `coreweave.inference_gateway`, `coreweave.inference_deployment`, `coreweave.inference_hot_load`, `coreweave.sandbox_managed_runner` |
| CoreWeave telemetry relay | `coreweave.observability_telemetry_relay_endpoint_https`, `coreweave.observability_telemetry_relay_endpoint_s3`, `coreweave.observability_telemetry_relay_pipeline` |
| Redfish, for physical servers | `redfish.service`, `redfish.computer_system`, `redfish.virtual_media` |
| Images | `oci_image`, `iso_image`, `linux_kernel`, `disk_image` |

castor has no function for an IAM user, a group or an access key, because an access key works until somebody deletes it.
A program outside AWS can assume a role instead. [examples/github_deploy.star](examples/github_deploy.star) declares one
that GitHub Actions uses to deploy a website.

For the `user_data` of an instance and the values of `engine_env`, a file can write `mask(text)`. `castor show` then prints
`(masked)`, for example in the log of a CI job. This hides the text only from castor's output: it is still in the file and
in git. [Keep a value out of the output](docs/functions.md#keep-a-value-out-of-the-output) has the details.

[AWS resources](docs/aws.md) has the arguments, the defaults and the rules of each function in the module `aws`,
[CoreWeave resources](docs/coreweave.md) has those of each function in the module `coreweave`, and
[Redfish](docs/redfish.md) has those of each function in the module `redfish`.
[examples/shared_network.star](examples/shared_network.star) puts servers into a VPC that another team owns.
[examples/bucket.star](examples/bucket.star) declares a bucket with encryption, lifecycle rules and a copy in another region.
[OCI images](docs/images.md) explains `oci_image`, and how to run an image with Podman or Docker.
[examples/host_system.star](examples/host_system.star) makes one from a root file system with systemd, and an ISO image.
[ISO images](docs/iso_images.md) explains `iso_image`, and how to install an image on a computer with it.
[examples/install_images.star](examples/install_images.star) makes one for each machine of a rack, for amd64 and arm64.
[examples/iso_bucket.star](examples/iso_bucket.star) declares one in a bucket, from which the BMCs of a data center can download it.
[examples/compiled_kernel.star](examples/compiled_kernel.star) lets castor compile the kernel, with WireGuard in it.
[Disk images and AMIs](docs/disk_images.md) explains `disk_image`, `aws.ebs_snapshot` and `aws.image`, and
[examples/ami.star](examples/ami.star) declares an instance that starts from an AMI with one program and a kernel that castor
compiles. [examples/server_ami.star](examples/server_ami.star) has only a signed AMI, which `castor apply` can create.
[examples/container_registry.star](examples/container_registry.star) declares a container image in a repository of
Amazon ECR in each of two regions.
[A host for containers](docs/container_host.md) explains [examples/container_host.star](examples/container_host.star): a small
system with systemd and a container runtime, which joins its data disks with RAID.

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
    return aws.s3_bucket(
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

project(name = "cells")

production = aws.account(name = "production", id = "222222222222")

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
  has the name of its function without `aws.`, `coreweave.` or `redfish.`: `aws.vpc_endpoint` returns a `VpcEndpoint`. But
  `redfish.service` returns a `RedfishService`. `oci_image` returns an `OciImage`, `iso_image` an `IsoImage`, `linux_kernel` a
  `LinuxKernel`, and `disk_image` a `DiskImage`.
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

- `castor build`, `apply`, `run` and `identity` take the option too. The path `-` means the standard input.
- An object gives a dict, an array gives a list, and `null` gives `None`. `1` is an `int`, and `1.0` is a `float`.
- For a value of the wrong type, the message shows the parameter of `main`, and not the line of the JSON.
- Without the option, castor does not call `main`. When the file then declares nothing, castor prints a warning.
- Put no secret in the JSON. `castor show` prints the arguments of each resource, and a message can have a value in it.
  [`mask`](docs/functions.md#keep-a-value-out-of-the-output) hides a value only after `main` gives it to `mask`.

A Zig program can call the same function with its own values. [Use castor from a Zig program](docs/library.md) explains how.

## Contributing

[CONTRIBUTING.md](CONTRIBUTING.md) explains how to check a change and how to add a resource. Report a vulnerability in
private, as [SECURITY.md](SECURITY.md) describes. This project has a [code of conduct](CODE_OF_CONDUCT.md).
