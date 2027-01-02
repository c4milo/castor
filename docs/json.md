# JSON output

With `--json`, `castor show`, `apply`, `run`, `adopt` and `identity` print [JSON Lines](https://jsonlines.org): one JSON
object on each line, for a script or an AI agent to read. Each object has the member `type`. On this page, "dry run" is
`castor apply --dry-run`, and `apply` is the command without that option:

| `type` | Command | What the line is |
| --- | --- | --- |
| `image` | `show` | An OCI image, an ISO image or a disk image that the file declares |
| `resource` | `show`, dry run | For `show`, a resource that the file declares. For a dry run, one that is not the same in the emulator or at the BMC, or that has a check that castor did not do |
| `data_source` | `show`, dry run | A [data source](aws.md#data-sources): a resource that castor only reads |
| `undeclared` | dry run | A resource that has the tag `castor:project` of the project in the emulator, but is not in the files |
| `result` | `apply` | A resource of AWS that was missing or not ready before the run, and [what castor did with it](#created-resources) |
| `change` | `apply` | An ISO image that castor put into the drive of a host |
| `action` | `run` | What castor did with a host |
| `adopted`, `left_out`, `looked_up`, `not_declared`, `not_searched`, `code` | `adopt` | What castor found, as [below](#adopted-resources) |
| `provider` | `identity` | A cloud provider, and [the identity of the first credentials](#identities) |
| `identity` | `identity` | The AWS identity (ARN) that castor uses in one region of an account |
| `summary` | all but `run` | The totals. It is always the last line, and castor prints it only when the command could finish |
| `warning` | `apply`, dry run, `run` | A BMC that may use [a key exchange that is not post-quantum](#changes-and-actions) |
| `error` | all | One mistake in a file, or the reason that the command could not finish. For `identity`, a dry run and `adopt`, also a region or an account that is not ready |
| `omitted` | all but `adopt` | `errors`: how many more errors of the kind `type` or `arguments` there are, when castor does not print all of them |

So check that the last line is a `summary`, or an `action` for `run`. Without one, a file has a mistake, castor could not
finish, or something cut the output. `identity` prints a `summary` also when a region is not ready, so check that its `failed`
is 0 too. `apply` for AWS prints a `summary` also when castor did not create everything, so check that its `failed`,
`skipped`, `stopped` and `not_created` are 0 too. The exit status is the same as without `--json`. For a dry run, a difference does not change it.

## Resources and images

```console
$ castor show --json examples/instance.star | jq 'select(.function == "aws.subnet")'
{
  "type": "resource",
  "function": "aws.subnet",
  "name": "web-a",
  "file": "examples/instance.star",
  "line": 9,
  "column": 20,
  "account": "222222222222",
  "region": "us-east-1",
  "arguments": {
    "vpc": {
      "ref": "aws.vpc",
      "name": "web",
      "account": "222222222222",
      "region": "us-east-1"
    },
    "cidr_block": "10.0.0.0/24",
    "availability_zone": "us-east-1a",
    "map_public_ip_on_launch": false,
    "assign_ipv6_address_on_creation": false
  }
}
```

| Member | Value |
| --- | --- |
| `function` | The function that declares it |
| `name` | Its name, or `null` for a resource without one, such as a route. For some resources of CoreWeave, it is an ID or a slug |
| `file`, `line`, `column` | The call in the files. The path starts at the current folder, or at the root when the path that you gave to castor does |
| `provider` | `aws`, `coreweave` or `redfish`. An image has none |
| `account` | The ID of its AWS account. An image has none, and neither has a resource of CoreWeave or Redfish |
| `region` | Its region. An image has none, and neither has a resource of Redfish, or one that belongs to no region, such as an IAM role |
| `zone` | Only for a resource of CoreWeave that is in an Availability Zone |
| `arguments` | The arguments, with castor's defaults. An argument that has no value is left out |
| `adopt` | Only when the file gives the ID of a resource that exists with `adopt`: this ID. The `resource` lines of `castor apply --dry-run` do not have this member |
| `digest` | Only for an OCI image: its digest. `castor build` prints that of an ISO image or a disk image |
| `url` | Only from `castor show`, and only for an `aws.s3_object`: [the URL of the object](aws.md#iso-images-in-a-bucket). The argument `url` of other resources is in `arguments` |
| `ami_name` | Only from `castor show`, and only for an `aws.image`: [the name of the AMI](disk_images.md#the-name-of-the-ami-and-the-description-of-the-snapshot) at AWS |
| `description` | Only from `castor show`, and only for an `aws.ebs_snapshot`: [the description of the snapshot](disk_images.md#the-name-of-the-ami-and-the-description-of-the-snapshot) at AWS. The argument `description` of other resources is in `arguments` |

A reference to another resource is an object with `ref`, the function of that resource, and its `name`, `account` and
`region`. For a resource of CoreWeave, it has `zone` instead of the last two, or neither when the resource belongs to the
whole organization. One to an OCI image, an ISO image, a disk image or a resource of Redfish has only `ref` and `name`. A reference to an account has `ref`, `name` and `id`. One to a region has `ref`, `name` and `account`.
A reference to a resource without a name has `name: null`, and also the arguments that identify it. For a listener, these
are its `load_balancer` and its `port`. One that the file does not give is `null`.
A public hosted zone and a private one can have the same name, so a reference to a private zone also has its `vpcs`.

A kernel of an ISO image or a disk image is a string when it is a path. A kernel that castor compiles is an object with `version`, `sha256` and
`config`.

A secret from an [encrypted file](secrets.md) is an object with three members: `secret`, which is always
`"encrypted_secret"`, `file`, and `names`, which lead to the value. The output never has the value.

A function or a loop can declare several resources without a name on one line of the file. Their `arguments` tell them
apart.

> [!CAUTION]
> `castor show` prints the full `user_data`, with `--json` and without it. `castor show` and
> `castor apply --dry-run --json` print each value of `engine_env`. Put no secret in them.
> [`mask`](functions.md#keep-a-value-out-of-the-output) hides a value from this output, but the value is still in the
> file and in git.

The `summary` of `show` counts the resources, the images, the data sources, and the checks that castor did not do:

```json
{"type":"summary","resources":10,"images":0,"data_sources":0,"unchecked":0}
```

### Data sources

A `data_source` line has `function`, `file`, `line`, `column`, `provider`, `account` and `region`, as a resource
has. It also has:

| Member | Value |
| --- | --- |
| `selector` | An object with the `id` or the `tags` from the file |
| `read` | `false` for `show`, and `true` for a dry run |
| `values` | The values that castor knows. For `show`, they are those that the file gives |
| `unknown` | The names of the values that castor has not read, without `enable_dns_support` and `enable_dns_hostnames`. For a dry run, it is empty |
| `id` | Only for a dry run: the ID |
| `owner` | Only for a dry run: the ID of the account that owns the resource, or `null` when AWS does not say it |

A reference to a data source has `ref`, `account`, `region` and `selector`, and for a dry run also `id`. It has no `name`.

A subnet or a security group can have a VPC that no call names. For `show`, the reference to this VPC is
`{"vpc_of": ...}`, with a reference to the subnet or the security group. For a dry run, it is a normal reference, with the
empty `selector` `{}`.

A `resource` line has the member `unchecked` when castor did not do one or more checks. It is a list of objects:

| Member | Value |
| --- | --- |
| `parameter` | The argument that castor did not check |
| `needs` | What the check needs. For `after_read`, a value of the data source: `id`, `tags`, `owner`, `vpc`, `cidr_block`, `ipv6_cidr_block`, `availability_zone`, `enable_dns_support` or `enable_dns_hostnames`. For `not_read`, a resource type that castor does not read, such as `subnet` |
| `data_source` | A reference to the data source |
| `reason` | `after_read` when `castor apply --dry-run` does the check, or `not_read` when castor never does it |

### Masked values

A value that the file gives to `mask` is the object `{"masked": true}`, and not a string:

```console
$ castor show --json examples/masked_values.star | jq -c 'select(.function == "aws.instance") | .arguments.user_data'
{"masked":true}
```

## Differences

For `castor apply --dry-run`, a `resource` line also has these members:

| Member | Value |
| --- | --- |
| `status` | `different`, `missing`, `not_compared` for a type that castor cannot compare yet, or `same` for a resource that has `unchecked` |
| `action` | What castor would do: `create`, `change` or `replace`. It is not there when `status` is `not_compared` or `same` |
| `after` | A list of references to the resources that castor must finish first, in the order of the files. It also has those that castor cannot compare yet, and leaves out those that are the same in the emulator. It is there when `action` is |
| `id` | Its ID in the emulator, when `status` is `different` or `same`. It is `null` for a resource that has no ID there, such as a route |
| `differences` | A list with an object for each field that differs, when `status` is `different` or `same`. For `same`, it is empty |

When `action` is `replace`, castor does not show yet which resources inside this one need a replacement too.

```json
{"field":"instance_type","declared":"m7a.xlarge","actual":"m7a.large","change":"while_stopped"}
```

`field` is the name of an argument, `ami_name` for an `aws.image`, `description` for an `aws.ebs_snapshot`, or `castor:project`
or `castor:name` for a tag that an adopted resource does not have yet. `declared` is the value in the file, or `null` when the
file gives none. `actual` is
the value in the emulator, or `null` when it has none. There, a reference is an ID or an ARN. It is an ARN for:

- an `iam_instance_profile`
- the `network_load_balancers` of an endpoint service
- the `log_destination` and the `deliver_logs_permission` of a flow log
- the target of a route, when that is a core network or an ODB network
- the gateway of a VPN connection, when that is a core network

The `service` of an endpoint is the name of the service.

For the target of an `aws.route`, `field` is the argument in the file, such as `internet_gateway`. `actual` is the target
in the emulator, which can be of another type, such as the ID of a NAT gateway.

For the `vpn_gateway` or the `transit_gateway` of an `aws.vpn_connection`, `actual` is the gateway that the connection has
in the emulator. It can be of another type, such as a VPN concentrator.

`castor apply --dry-run` never prints `user_data`, because it can hold a password. The difference has only `field` and
`change`, and `arguments` does not have it.

For `ingress` and `egress`, `declared` and `actual` have all rules of the group. A rule in `actual` has `id`,
`ip_protocol`, `from_port` and `to_port`, and one of `cidr_ip`, `cidr_ipv6`, `prefix_list_id` and `security_group_id`. The
ports are `-1` or `null` for all ports. For ICMP, they are the type and the code of the message. A rule has a
`description` only when AWS has one.

`change` says whether the field can change:

| `change` | Meaning |
| --- | --- |
| `in_place` | AWS, or `castor apply` for Redfish, can change it |
| `while_stopped` | AWS can change it while the instance is stopped |
| `replacement` | AWS cannot change it, so the resource needs a replacement |

An `undeclared` line has `provider`, `function`, `name`, `account`, `region` and `id`. The `summary` of a dry run counts
the resources by `action` and by `status`, with the number that are the same and the number that are not declared. It
also has `unfinished` when it is not 0: the number of resources that an earlier run created and that are not ready yet. castor
counts them as `same`. `castor apply` waits for them, and sends the whole disk of a snapshot again. The `summary`
also has the number of data sources, and of the checks that castor did not do. `requests` is the number of requests to
AWS, without other attempts of the same request. `seconds_min` is the least time of a run, because castor uses half of the
[request limits](aws.md#request-limits). When it is not 0, `slowest_operation` is the operation that needs this time:

```json
{"type":"summary","create":1,"change":3,"replace":0,"same":8,"different":3,"missing":1,"not_compared":0,"undeclared":1,"data_sources":0,"unchecked":0,"requests":213,"seconds_min":15,"slowest_operation":"DescribeInstanceAttribute"}
```

## Created resources

`castor apply` without `--dry-run` writes a `result` line for each resource of AWS that the emulator did not have, or had
not finished, in the order of the files. It writes them at the end of the run:

```json
{"type":"result","function":"aws.subnet","name":"web-a","file":"web.star","line":9,"column":17,"provider":"aws","account":"222222222222","region":"us-east-1","status":"failed","id":null,"message":"The CIDR '10.0.2.0/24' conflicts with another subnet","code":"InvalidSubnet.Conflict"}
{"type":"result","function":"aws.nat_gateway","name":"web-a","file":"web.star","line":12,"column":16,"provider":"aws","account":"222222222222","region":"us-east-1","status":"skipped","id":null,"needs":{"ref":"aws.subnet","name":"web-a","account":"222222222222","region":"us-east-1"}}
{"type":"summary","created":0,"ready":0,"failed":1,"skipped":1,"stopped":0,"not_created":0,"same":8,"undeclared":0}
```

| Member | Value |
| --- | --- |
| `status` | One of the values below |
| `id` | The ID at AWS, or `null` when AWS has none, or castor does not know it |
| `message`, `code` | Only for `failed`: the reason, and the name of the error at AWS when it gave one |
| `help` | Only for `failed`, when castor knows it: what you can do |
| `note` | Only when castor did not finish a resource that AWS has or can have: what you must know about it |
| `needs` | Only for `skipped`: the resource that failed |

| `status` | The resource |
| --- | --- |
| `created` | Is new, and ready |
| `ready` | Is ready. An earlier run created it, and this run waited for it, or sent the whole disk of a snapshot again |
| `failed` | Is not there or not ready, for the reason in `message` |
| `skipped` | Needs a resource that failed |
| `stopped` | The run ended before the resource was ready. AWS has it, or castor does not know whether AWS has it |
| `not_created` | The run ended before castor created it |

In this `summary`, `same` counts the resources that the emulator had already, and `undeclared` those of the project that no
file declares. The text output calls the first ones `unchanged`. The exit status is 0 only when `failed`, `skipped`,
`stopped` and `not_created` are 0.

During the run, castor writes a `progress` line to the standard error for each resource that has ended. It has the members of
a `result`. When castor started the resource, it also has `milliseconds`, the time that castor worked on it. The order of
these lines can differ between two runs.

## Changes and actions

For Redfish, `castor apply` without `--dry-run` writes a `change` line for each drive that has another image than the file, or
none. castor writes the line after the change, so the output of a run that failed has the changes before the failure:

```json
{"type":"change","function":"redfish.virtual_media","name":null,"file":"rack.star","line":4,"column":22,"host":"web-1","operation":"replace","previous_image":"https://images.example.com/old.iso","is_previous_image_hidden":false,"image":"https://images.example.com/web-1.iso"}
{"type":"summary","changed":1,"same":4}
```

| Member | Value |
| --- | --- |
| `host` | The name of the `redfish.computer_system` |
| `operation` | `insert` for an empty drive, or `replace` |
| `previous_image` | The URL in the drive before, or `null` for an empty drive or a hidden URL |
| `is_previous_image_hidden` | Whether castor hides the URL, because it can have a password. A dry run then writes `(hidden URL, because it can have a password)` as `actual` |
| `image` | The URL in the file |

In this `summary`, `changed` counts the drives that castor changed, and `same` those that had the image already.

`castor run` writes one `action` line. `reset_type` is the value that the BMC accepted: `On`, `GracefulRestart` or
`ForceRestart`:

```json
{"type":"action","action":"boot_iso","host":"web-1","image":"https://images.example.com/web-1.iso","reset_type":"GracefulRestart"}
```

`castor apply`, also with `--dry-run`, and `castor run` write a `warning` line for each BMC with
[`allow_classical_key_exchange`](redfish.md#the-connection-to-the-bmc). They write it before they connect to the BMC:

```json
{"type":"warning","kind":"classical_key_exchange","message":"allow_classical_key_exchange lets this BMC use a key exchange that a quantum computer could break","function":"redfish.service","name":"bmc-1","file":"rack.star","line":2,"column":22}
```

## Adopted resources

`castor adopt --json` prints a line for each resource that it found. `adopted` is one that is in the code, and `left_out`
is one that is not:

```json
{"type":"adopted","function":"aws.vpc","name":"web","region":"us-east-1","id":"vpc-0a1b2c3d4e5f60718","variable":"web_vpc"}
{"type":"left_out","function":"aws.subnet","name":"db","region":"us-east-1","id":"subnet-0a1b2c3d4e5f60718","reason":"needs","detail":"vpc-0fedcba9876543210","needs":["vpc-0fedcba9876543210"]}
```

| Member | Value |
| --- | --- |
| `function` | The function that declares it |
| `name` | Its name in the code, or `null` for a resource without one, such as a route |
| `region` | Its region |
| `id` | Its ID. A resource that has none at AWS gets the ID of the one that it belongs to, and what tells it apart, such as `rtb-0a1b2c3d4e5f60718 0.0.0.0/0` |
| `variable` | Only for an `adopted` resource that others can refer to: its variable in the code |
| `reason` | Only for `left_out`: one of the reasons below |
| `detail` | More about the reason, such as the name of the stack that made the resource |
| `project` | Only for `left_out` with the reason `managed`: the value of its tag `castor:project` |
| `needs` | Only for `left_out`: the IDs of the resources that it refers to and that the code does not declare |

| `reason` | Meaning |
| --- | --- |
| `managed` | It has a tag of castor. `detail` is the value of `castor:name`. Without this tag, it is the name at AWS, or the ID |
| `other_owner` | CloudFormation, EKS, Auto Scaling, the AWS Load Balancer Controller or another service made it. `detail` names it |
| `other_account` | It belongs to the account in `detail` |
| `default_vpc` | It is a default VPC, or a subnet that AWS made in one, and the filter does not name the VPC |
| `main_route_table`, `default_security_group` | AWS made it with its VPC, and castor cannot declare it |
| `not_supported` | castor cannot declare one of its settings |
| `needs` | It needs the resource in `detail`, which is not in the code, and a data source for it is not enough |
| `same_name` | castor would find it by a name that another resource of the type has in the project and the region. `detail` is the ID of that one |
| `cycle` | It is one of several security groups that refer to each other, or it refers to one of them |
| `refused` | A check of castor refuses it. `detail` is the message |

A `looked_up` line is a VPC, a subnet or a security group that the code finds with a data source, because an adopted
resource refers to it. It has `function`, `region`, `id` and `variable`:

```json
{"type":"looked_up","function":"aws.data.vpc","region":"us-east-1","id":"vpc-0a1b2c3d4e5f60718","variable":"vpc_0a1b2c3d4e5f60718"}
```

A `not_declared` line is a setting of a resource in the code that castor has no argument for. It has the `function`,
`name`, `region` and `id` of the resource, and also `setting` and `value`. `setting` is the name in the AWS API, or `tag`
and the key for a tag that a file cannot set. A `not_searched` line has a `message`, and either `region` or `function`: a region that castor could not search, or a
type that it does not adopt yet. With `--vpc`, `aws.eip` has such a line too, because castor then finds only the addresses
of NAT gateways.

The `code` line has the code in `text`. When castor can adopt nothing, this line is missing, and the exit status is 1.

The `summary` counts the `adopted`, `left_out` and `not_declared` lines. `account` is the ID of the account in the code, or `null` without any code:

```json
{"type":"summary","adopted":4,"left_out":2,"not_declared":0,"account":"123456789012"}
```

## Identities

`castor identity` prints a `provider` line, a line for each region of each account, and the `summary`:

```json
{"type":"provider","provider":"aws","status":"connected","source":"AWS_SHARED_CREDENTIALS_FILE","identity":"arn:aws:sts::111111111111:assumed-role/ci/run-42"}
{"type":"identity","provider":"aws","account":"222222222222","account_name":"staging","region":"us-east-1","identity":"arn:aws:sts::222222222222:assumed-role/castor/castor"}
{"type":"error","kind":"connection","reason":"role_refused","provider":"aws","message":"AWS does not let these credentials assume the role","detail":"AccessDenied: not authorized","account":"333333333333","account_name":"production","role":"arn:aws:iam::333333333333:role/deploy/castor","source":"AWS_SHARED_CREDENTIALS_FILE","identity":"arn:aws:sts::111111111111:assumed-role/ci/run-42","help":"Check that the role exists, that its trust policy names the identity, and that the identity can call sts:AssumeRole"}
{"type":"summary","ready":1,"failed":1}
```

- `provider` is `aws`, `coreweave` or `redfish`.
- `status` is `connected`, or `not_supported` for a provider whose identity castor does not check. Those are CoreWeave and
  Redfish now.
- `source` is the variable that names the first credentials, and `identity` is their ARN.
- `account` is the ID of the account, and `account_name` is its name in the files.
- When the first credentials fail, an `error` takes the place of the `provider` line of AWS and of all its regions.
- The `summary` counts the regions. An `error` without a `region` is for all the regions of its account, and one without
  an `account` is for all the accounts.

## Errors

With `--json`, castor prints the errors to the standard output, and not to the standard error, so a program reads only
one stream. A mistake in the command line is the exception: castor prints it as text to the standard error, and the exit
status is 2. Each error of the kinds `type`, `arguments`, `lookup` and `connection` has its own line. For the kinds `apply`
and `run`, castor writes one line for each BMC or host that it cannot read. It stops at the first mistake of any other kind:

```json
{"type":"error","kind":"type","message":"aws.vpc: for parameter cidr_block: got int, want str","file":"web.star","line":3,"column":61,"headline":"cidr_block has the wrong type","function":"aws.vpc","parameter":"cidr_block","note":"got int, want str"}
{"type":"error","kind":"type","message":"aws.subnet: for parameter vpc: got InternetGateway, want Vpc","file":"web.star","line":7,"column":25,"headline":"vpc has the wrong type","function":"aws.subnet","parameter":"vpc","note":"got InternetGateway, want Vpc"}
```

| `kind` | Meaning |
| --- | --- |
| `syntax` | The file is not correct Starlark, or it uses a name that it does not define |
| `type` | An argument has the wrong type, is missing, or is one that the function does not have |
| `arguments` | A value of `--arguments` is missing, unknown, or of the wrong type for `main` |
| `evaluation` | The run of the file failed, for example because castor refuses a value, cannot load a file, or finds no `main` for `--arguments` |
| `heap_full`, `step_limit` | The run needs more memory or more steps than castor allows |
| `read` | castor cannot read the file that you gave to it, or the JSON of `--arguments` |
| `lookup` | castor cannot use a data source. Each problem has its own line |
| `adopt` | castor cannot adopt, for example because no region has the ID |
| `apply`, `run` | castor cannot do it, for example because an answer of the emulator is not complete, or the BMC refuses the login. For `apply` without `--dry-run`, castor made the changes of the `change` lines before. For the host of the error, it can also have ejected the old image. `castor apply --dry-run` shows what is in the drive |
| `connection` | castor cannot connect to a provider, or the credentials there are wrong. An error at a BMC has the kind `apply` or `run` |

`message` says what is wrong, for a person to read. Its text can change between versions, so a script must decide by
`kind`. An error also has these members. castor leaves out a member that has no value:

| Member | Value |
| --- | --- |
| `file`, `line`, `column` | The place of the wrong value, or of the call when castor cannot find the value. An error of the kind `read` has only `file`, which is `-` for the standard input. The error for a file without `main` also has only `file`. An error of the kind `apply`, `adopt`, `run` or `connection` has none of them, except for the `url` or the `certificate` of a `redfish.service`: then they have the place of the call |
| `service`, `host` | Only for an error at a BMC: the names of the `redfish.service` and of the `redfish.computer_system` |
| `headline` | What is wrong, as one short sentence. It can name the parameter, and its words can differ from those of `message`. An error of the kind `read`, `apply`, `adopt`, `run` or `connection` has none |
| `function` | The function that refused the call, such as `aws.vpc` |
| `parameter` | The path to the wrong value, such as `ingress[0].cidr_ip` |
| `note` | More about the wrong value, such as `got int, want str` or `AWS ignores case` |
| `help` | How to repair the mistake |
| `reason` | When `load` cannot read a file: the reason. For the kind `lookup`, one of the values below. For the kind `connection`, [one of these names](#connection-errors) |
| `matches` | Only for the reason `several_matches`: the first 10 IDs. It is empty when the data source is in a call of `mask` |
| `calls` | Only for a mistake in the run of a file, or for the kind `lookup`: the calls that led to it, the innermost one first. The first one has the place of the call, also when `line` and `column` have that of a value. Each has `function`, `file`, `line` and `column`. The function `<toplevel>` is the code outside all functions |

The `reason` of an error of the kind `lookup` is one of these:

| `reason` | Meaning |
| --- | --- |
| `no_match` | AWS has no such resource in this region and account |
| `several_matches` | More than one resource matches the tags |
| `other_value` | An argument has another value than AWS |
| `no_permission` | The credentials do not allow the read. `help` names the action |
| `declared` | The files also declare this resource |
| `no_vpc` | AWS does not show the VPC of the subnet or of the security group |

### Connection errors

An error of the kind `connection` has a `reason`, whose names do not change between versions:

| `reason` | Meaning |
| --- | --- |
| `no_endpoint` | `AWS_ENDPOINT_URL` is not set, or is not the URL of an emulator on this computer. With `https`, it needs the host `localhost` |
| `no_credentials` | No variable names credentials, the profile is not in the file, or the source does not have all the keys |
| `long_term_credentials` | The credentials have no session token |
| `source_failed` | castor cannot read a file, a variable has a wrong value, or the program of `credential_process` failed |
| `expired_credentials` | The credentials, or the token of the identity provider, have expired |
| `credentials_refused` | AWS does not accept the credentials, or the token of the identity provider |
| `wrong_account` | The credentials belong to another account than the one in the file |
| `wrong_partition` | The credentials belong to another partition of AWS than the account, such as `aws` and not `aws-cn` |
| `role_refused` | AWS does not let castor assume the role |
| `region_refused` | The region refuses credentials that work in the home region of the partition. The account has probably not enabled it |
| `clock_skew` | The clock of this computer is wrong |
| `no_network` | castor cannot reach the address |
| `tls_failed` | The TLS connection failed, or castor cannot use the root certificates of `AWS_CA_BUNDLE` or of this computer |
| `throttled` | The account sent too many requests to AWS. Run castor again later, or stop another program that sends requests for this account |
| `service_unavailable` | AWS cannot answer now. Look at the status of AWS, and run castor again later |
| `other_answer` | Any other answer |

It also has `provider` and `help`. When castor knows them, it has these members:

| Member | Value |
| --- | --- |
| `account`, `account_name`, `region` | Where the check failed, as in an `identity` line. For `adopt`, `account_name` is the value of `--account-name`, or the ID |
| `role` | The ARN of the role that castor assumes |
| `source` | The variable that names the first credentials |
| `source_file`, `profile` | The file and the profile, when the first credentials are wrong. `source_file` can also be the value of `AWS_CA_BUNDLE`, when castor cannot use that file |
| `url` | The value of `AWS_ENDPOINT_URL`, when castor cannot reach it or the TLS connection fails |
| `identity` | The ARN of the credentials |
| `operation`, `attempts` | The request that failed each time, and how many times castor sent it, when it sent the request more than once |
| `detail` | The code and the text of AWS, or only the HTTP status |

These texts still go to the standard error, so a program that reads `progress` lines there must skip each line that is not JSON:

- what `print` in a file writes
- what is wrong with the command line
- a warning when the file declares nothing and has a `main`, but castor has no `--arguments` for it
- a line when castor waits for a [request limit](aws.md#request-limits)
- a line when `castor apply` builds disk images or compiles a kernel, and the output of Docker or Podman

## Text

The output is ASCII. A character outside it is an escape, such as `\u00e9`, so a value cannot change your terminal. JSON
can hold only valid UTF-8. An argument with other bytes is an object, `{"base64": "..."}`. In all other texts, such as a
message or a path, each such byte becomes `\ufffd`.
