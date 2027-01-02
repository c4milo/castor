# Adopt resources that exist

`castor adopt` takes a filter, and prints the code for the resources that the filter finds. Another tool made them, or a
person made them in the console. With the code, castor can manage them. The command only reads from the account: it
creates, changes and tags nothing. Like `castor apply --dry-run`, it works only with
[an emulator of AWS](../README.md#see-what-castor-would-change-in-an-emulator) today.

```console
$ castor adopt --id subnet-0a1b2c3d4e5f60718 --project shop
project(name = "shop")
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

# These calls give the IDs of the resources. castor needs them until the first castor apply gives each
# resource its tags castor:project and castor:name. After that, you can delete them.
adopt(resource = web_a_subnet, id = "subnet-0a1b2c3d4e5f60718")
```

The code goes to the standard output. The report, which says what castor left out and why, goes to the standard error.
A line also goes there when castor waits for a [request limit](aws.md#request-limits). So `>` saves only the code.
With `--json`, the standard output gets both, as [JSON output](json.md#adopted-resources) says.

## Steps

1. Run `castor adopt --vpc vpc-0fedcba9876543210 --project shop > network.star`, and read the report and the file. You
   can change the names of the variables, and move the calls to other files.
2. Run `castor apply --dry-run network.star`. For each adopted resource, only the tags `castor:project` and
   `castor:name` differ.

castor finds a resource by these two tags. The adopted ones do not have them yet, so the code ends with calls of
[`adopt`](aws.md#adopt-a-resource-that-exists), which give their IDs. castor cannot change the tags of a
resource that exists yet, so `castor apply` without `--dry-run` refuses a file with an adopted resource that does not
have these tags. When castor can change tags, the first `castor apply` will write them, and then you can delete these
calls.

If another tool still manages the resources, remove them from it before that first run, without deleting them at AWS.
Otherwise, both tools change them.

castor first checks the code and compares it with the account. It prints the code only when nothing but the tags
of castor differs. When there is no code to print, the exit status is 1. With `>`, the shell has then already
emptied the file.

## Filters

The command needs at least one filter:

| Option | What castor finds |
| --- | --- |
| `--region <region>` | The resources in this region |
| `--vpc <ID>` | This VPC, and what is in it |
| `--id <ID>` | This resource |
| `--tag <key>=<value>` | The resources with this tag. With several, a resource must have all of them |

You can give each option several times, and `--region` together with one of the others. Only one of `--vpc`, `--id` and
`--tag` can be in a command.

Without `--region`, castor asks AWS for the list of regions, in the region of `AWS_REGION` or in `us-east-1`. It then
searches each region that the account has enabled. castor skips a region that AWS does not let you read, or that does
not accept the credentials, and one that it does not know, and the report names it. With `--region`, castor stops with
an error when AWS refuses access.

## What the found resources refer to

The code declares only what the filter finds. When a resource refers to another VPC, subnet or security group, castor
looks that one up by its ID, with a [data source](aws.md#data-sources). castor does not change it.

castor has no data source for the other types, such as a NAT gateway or an elastic IP. It also cannot attach something to
a VPC or a subnet that it only reads. So it leaves out these resources, unless the filter also finds what they need:

- A route to a gateway.
- A NAT gateway, which needs its elastic IP.
- The association of a subnet with a route table, and the attachment of an internet gateway to a VPC.

The report has the IDs of what is missing. When the command uses `--id`, add them with `--id`. Otherwise, use `--vpc`,
which finds all of these together.

## Project

`--project shop` writes the line `project(name = "shop")`, which [a file with resources needs](projects.md). castor then
also leaves out a resource whose name another resource of this project has. Without the option, the code has no such line,
and the report says so. Omit it when you add the code to a file that has a project already.

## Account and name

castor asks AWS which account its credentials belong to, and writes the code for that account. It gets the credentials as
[the README](../README.md#connect-to-each-account) says. `castor adopt` takes no role, so the credentials must be of the
account itself. With `--account 123456789012`, castor stops when they belong to another account.

castor leaves out what another account owns, such as a subnet of a VPC that the account shares with you.

The name of the account in the code is its ID. `--account-name production` gives it another one.

To join the code of several runs, keep only one call of `aws.account` for each account. Two calls with the same ID and
different names are an error. When castor must assume a role in the account later, add the
[`role_name`](aws.md#accounts-and-regions) to this call.

## What castor finds

castor adopts these types: `aws.vpc`, `aws.vpc_cidr_block`, `aws.subnet`, `aws.internet_gateway`,
`aws.egress_only_internet_gateway`, `aws.vpc_gateway_attachment`, `aws.eip`, `aws.nat_gateway`, `aws.route_table`,
`aws.route`, `aws.subnet_route_table_association` and `aws.security_group`. The report names the other types that a
network often has, and that castor did not search.

The name of a resource is its tag `Name`, or its ID when it has none. When several resources of a type have the same name in
a region, castor adds the ID to each. A security group keeps the name that it has at AWS.

castor leaves out these resources, and says why:

- A resource with the tag `castor:project`, `castor:name` or `castor:source`, because castor manages it already. The report
  has its project and its name there. For several resources of one type, only `--json` has them.
- A resource that belongs to another account.
- A resource that CloudFormation, EKS, Auto Scaling or the AWS Load Balancer Controller made, because that service also
  changes it. This is also so for the route that a VPC endpoint or a route server adds to a route table.
- A default VPC, and the subnets that AWS made in it. To adopt them, give the ID of the VPC with `--vpc`.
- The main route table and the default security group of a VPC. castor cannot declare them.
- A resource with a setting that castor cannot declare, such as a subnet for IPv6 alone, or one whose IPv6 block is not in
  the block that AWS chose for the VPC.
- An elastic IP that an instance has, because castor does not adopt instances yet.
- Security groups that refer to each other, when the filter finds all of them, and each group that refers to one of them.
  A file can refer only to a resource from an earlier line.
- A resource with a name that a resource of the project has already, when the filter does not find that one.
- A security group with the same name as another one in the region. castor finds a group by its name, so it adopts only
  one of them.
- A resource that a check of castor refuses. The report has the message.
- A resource that needs one that is not in the code, and that castor cannot look up.

With `--vpc`, castor finds an elastic IP only when a NAT gateway of the VPC has it. With `--region` alone, it finds each one.

## Settings that castor cannot declare

Some settings have no argument in castor. For these, castor writes a comment above the resource, and prints them. It does
not change them.

castor does not ask AWS for these settings, so nothing in the output tells you about them:

- The other VPCs that a security group is associated with.
- The CIDR reservations of a subnet.
- The reverse DNS name of an elastic IP.
- The private IP address of a NAT gateway. AWS gives the address, but not whether a person chose it.
