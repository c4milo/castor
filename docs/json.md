# JSON output

With `--json`, `castor show`, `castor apply --dry-run` and `castor identity` print [JSON Lines](https://jsonlines.org):
one JSON object on each line, for a script or an AI agent to read. Each object has the member `type`:

| `type` | Command | What the line is |
| --- | --- | --- |
| `image` | `show` | An OCI image, an ISO image or a disk image that the file declares |
| `resource` | `show`, `apply` | For `show`, a resource that the file declares. For `apply`, one that is not the same in the emulator |
| `undeclared` | `apply` | A resource that has the tag `castor:name` in the emulator, but is not in the files |
| `provider` | `identity` | A cloud provider, and [the identity of the first credentials](#identities) |
| `identity` | `identity` | The AWS identity (ARN) that castor uses in one region of an account |
| `summary` | all | The totals. It is always the last line, and castor prints it only when the command could finish |
| `error` | all | One mistake in a file, or the reason that the command could not finish. For `identity` and `apply`, also a region or an account that is not ready |
| `omitted` | all | `errors`: how many more errors of the kind `type` or `arguments` there are, when castor does not print all of them |

So check that the last line is a `summary`. Without one, a file has a mistake, castor could not finish, or something cut
the output. `identity` prints a `summary` also when a region is not ready, so check that its `failed` is 0 too. The exit
status is the same as without `--json`. For `apply`, a difference does not change it.

## Resources and images

```console
$ castor show --json examples/instance.star | jq 'select(.function == "aws_subnet")'
{
  "type": "resource",
  "function": "aws_subnet",
  "name": "web-a",
  "file": "examples/instance.star",
  "line": 7,
  "column": 20,
  "account": "222222222222",
  "region": "us-east-1",
  "arguments": {
    "vpc": {
      "ref": "aws_vpc",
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
| `provider` | `aws` or `coreweave`. An image has none |
| `account` | The ID of its AWS account. An image has none, and neither has a resource of CoreWeave |
| `region` | Its region. An image has none, and neither has a resource that belongs to no region, such as an IAM role |
| `zone` | Only for a resource of CoreWeave that is in an Availability Zone |
| `arguments` | The arguments, with castor's defaults. An argument that has no value is left out |
| `digest` | Only for an OCI image: its digest. `castor build` prints that of an ISO image or a disk image |
| `ami_name` | Only from `castor show`, and only for an `aws_image`: [the name of the AMI](disk_images.md#the-name-of-the-ami) at AWS |

A reference to another resource is an object with `ref`, the function of that resource, and its `name`, `account` and
`region`. For a resource of CoreWeave, it has `zone` instead of the last two, or neither when the resource belongs to the
whole organization. One to an OCI image or a disk image has only `ref` and `name`. A reference to an account has `ref`, `name` and `id`. One to a region has `ref`, `name` and `account`.
A reference to a resource without a name has `name: null`, and also the arguments that identify it. For a listener, these
are its `load_balancer` and its `port`. One that the file does not give is `null`.
A public hosted zone and a private one can have the same name, so a reference to a private zone also has its `vpcs`.

A function or a loop can declare several resources without a name on one line of the file. Their `arguments` tell them
apart.

> [!CAUTION]
> `castor show` prints the full `user_data`, with `--json` and without it. `castor show` and
> `castor apply --dry-run --json` print each value of `engine_env`. Put no secret in them.
> [`mask`](functions.md#keep-a-value-out-of-the-output) hides a value from this output, but the value is still in the
> file and in git.

The `summary` of `show` counts the resources and the images:

```json
{"type":"summary","resources":10,"images":0}
```

### Masked values

A value that the file gives to `mask` is the object `{"masked": true}`, and not a string:

```console
$ castor show --json examples/masked_values.star | jq -c 'select(.function == "aws_instance") | .arguments.user_data'
{"masked":true}
```

## Differences

For `castor apply --dry-run`, a `resource` line also has these members:

| Member | Value |
| --- | --- |
| `status` | `different`, `missing`, or `not_compared` for a type that castor cannot compare yet |
| `action` | What castor would do: `create`, `change` or `replace`. It is not there when `status` is `not_compared` |
| `after` | A list of references to the resources that castor must finish first, in the order of the files. It also has those that castor cannot compare yet, and leaves out those that are the same in the emulator. It is there when `action` is |
| `id` | Its ID in the emulator, when it is `different`. It is `null` for a resource that has no ID there, such as a route |
| `differences` | A list with an object for each field that differs, when it is `different` |

When `action` is `replace`, castor does not show yet which resources inside this one need a replacement too.

```json
{"field":"instance_type","declared":"m7a.xlarge","actual":"m7a.large","change":"while_stopped"}
```

`field` is the name of an argument, or `ami_name` for an `aws_image`. `declared` is the value in the file, or `null` when the file gives none. `actual` is
the value in the emulator, or `null` when it has none. There, a reference is an ID or an ARN. It is an ARN for:

- an `iam_instance_profile`
- the `network_load_balancers` of an endpoint service
- the `log_destination` and the `deliver_logs_permission` of a flow log
- the target of a route, when that is a core network or an ODB network

The `service` of an endpoint is the name of the service.

For the target of an `aws_route`, `field` is the argument in the file, such as `internet_gateway`. `actual` is the target
in the emulator, which can be of another type, such as the ID of a NAT gateway.

`castor apply --dry-run` never prints `user_data`, because it can hold a password. The difference has only `field` and
`change`, and `arguments` does not have it.

For `ingress` and `egress`, `declared` and `actual` have all rules of the group. A rule in `actual` has `id`,
`ip_protocol`, `from_port` and `to_port`, and one of `cidr_ip`, `cidr_ipv6`, `prefix_list_id` and `security_group_id`. The
ports are `-1` or `null` for all ports. For ICMP, they are the type and the code of the message. A rule has a
`description` only when AWS has one.

`change` says whether AWS can change the field:

| `change` | Meaning |
| --- | --- |
| `in_place` | AWS can change it |
| `while_stopped` | AWS can change it while the instance is stopped |
| `replacement` | AWS cannot change it, so the resource needs a replacement |

An `undeclared` line has `provider`, `function`, `name`, `account`, `region` and `id`. The `summary` of `apply` counts
the resources by `action` and by `status`, with the number that are the same and the number that are not declared:

```json
{"type":"summary","create":1,"change":3,"replace":0,"same":8,"different":3,"missing":1,"not_compared":0,"undeclared":1}
```

## Identities

`castor identity` prints a `provider` line, a line for each region of each account, and the `summary`:

```json
{"type":"provider","provider":"aws","status":"connected","source":"AWS_SHARED_CREDENTIALS_FILE","identity":"arn:aws:sts::111111111111:assumed-role/ci/run-42"}
{"type":"identity","provider":"aws","account":"222222222222","account_name":"staging","region":"us-east-1","identity":"arn:aws:sts::222222222222:assumed-role/castor/castor"}
{"type":"error","kind":"connection","reason":"role_refused","provider":"aws","message":"AWS does not let these credentials assume the role","detail":"AccessDenied: not authorized","account":"333333333333","account_name":"production","role":"arn:aws:iam::333333333333:role/deploy/castor","source":"AWS_SHARED_CREDENTIALS_FILE","identity":"arn:aws:sts::111111111111:assumed-role/ci/run-42","help":"Check that the role exists, that its trust policy names the identity, and that the identity can call sts:AssumeRole"}
{"type":"summary","ready":1,"failed":1}
```

- `provider` is `aws` or `coreweave`.
- `status` is `connected`, or `not_supported` for a provider that castor does not connect to yet. That is CoreWeave now.
- `source` is the variable that names the first credentials, and `identity` is their ARN.
- `account` is the ID of the account, and `account_name` is its name in the files.
- When the first credentials fail, an `error` takes the place of the `provider` line of AWS and of all its regions.
- The `summary` counts the regions. An `error` without a `region` is for all the regions of its account, and one without
  an `account` is for all the accounts.

## Errors

With `--json`, castor prints the errors to the standard output, and not to the standard error, so a program reads only
one stream. A mistake in the command line is the exception: castor prints it as text to the standard error, and the exit
status is 2. Each error of the kinds `type`, `arguments` and `connection` has its own line. castor stops at the first
mistake of any other kind:

```json
{"type":"error","kind":"type","message":"aws_vpc: for parameter cidr_block: got int, want str","file":"web.star","line":3,"column":61,"headline":"cidr_block has the wrong type","function":"aws_vpc","parameter":"cidr_block","note":"got int, want str"}
{"type":"error","kind":"type","message":"aws_subnet: for parameter vpc: got InternetGateway, want Vpc","file":"web.star","line":7,"column":25,"headline":"vpc has the wrong type","function":"aws_subnet","parameter":"vpc","note":"got InternetGateway, want Vpc"}
```

| `kind` | Meaning |
| --- | --- |
| `syntax` | The file is not correct Starlark, or it uses a name that it does not define |
| `type` | An argument has the wrong type, is missing, or is one that the function does not have |
| `arguments` | A value of `--arguments` is missing, unknown, or of the wrong type for `main` |
| `evaluation` | The run of the file failed, for example because castor refuses a value, cannot load a file, or finds no `main` for `--arguments` |
| `heap_full`, `step_limit` | The run needs more memory or more steps than castor allows |
| `read` | castor cannot read the file that you gave to it, or the JSON of `--arguments` |
| `apply` | castor cannot compare, for example because an answer of the emulator is not complete |
| `connection` | castor cannot connect to a provider, or the credentials there are wrong |

`message` says what is wrong, for a person to read. Its text can change between versions, so a script must decide by
`kind`. An error also has these members. castor leaves out a member that has no value:

| Member | Value |
| --- | --- |
| `file`, `line`, `column` | The place of the wrong value, or of the call when castor cannot find the value. An error of the kind `read` has only `file`, which is `-` for the standard input. The error for a file without `main` also has only `file`. An error of the kind `apply` or `connection` has none of them |
| `headline` | What is wrong, as one short sentence. It can name the parameter, and its words can differ from those of `message`. An error of the kind `read`, `apply` or `connection` has none |
| `function` | The function that refused the call, such as `aws_vpc` |
| `parameter` | The path to the wrong value, such as `ingress[0].cidr_ip` |
| `note` | More about the wrong value, such as `got int, want str` or `AWS ignores case` |
| `help` | How to repair the mistake |
| `reason` | When `load` cannot read a file: the reason. For the kind `connection`: [one of these names](#connection-errors) |
| `calls` | Only for a mistake in the run of a file: the calls that led to it, the innermost one first. The first one has the place of the call, also when `line` and `column` have that of a value. Each has `function`, `file`, `line` and `column`. The function `<toplevel>` is the code outside all functions |

### Connection errors

An error of the kind `connection` has a `reason`, whose names do not change between versions:

| `reason` | Meaning |
| --- | --- |
| `no_endpoint` | `AWS_ENDPOINT_URL` is not set, or is not the URL of an emulator on this computer |
| `no_credentials` | No variable names credentials, the profile is not in the file, or the source does not have all the keys |
| `long_term_credentials` | The credentials have no session token |
| `source_failed` | castor cannot read a file, a variable has a wrong value, or the program of `credential_process` failed |
| `expired_credentials` | The credentials, or the token of the identity provider, have expired |
| `credentials_refused` | AWS does not accept the credentials, or the token of the identity provider |
| `wrong_account` | The credentials belong to another account than the file says |
| `wrong_partition` | The credentials belong to another partition of AWS than the account, such as `aws` and not `aws-cn` |
| `role_refused` | AWS does not let castor assume the role |
| `region_refused` | The region refuses credentials that work in the home region of the partition. The account has probably not enabled it |
| `clock_skew` | The clock of this computer is wrong |
| `no_network` | castor cannot reach the address |
| `throttled` | The account sent too many requests to AWS. Run castor again later, or stop another program that sends requests for this account |
| `service_unavailable` | AWS cannot answer now. Look at the status of AWS, and run castor again later |
| `other_answer` | Any other answer |

It also has `provider` and `help`. When castor knows them, it has these members:

| Member | Value |
| --- | --- |
| `account`, `account_name`, `region` | Where the check failed, as in an `identity` line |
| `role` | The ARN of the role that castor assumes |
| `source` | The variable that names the first credentials |
| `source_file`, `profile` | The file and the profile, when the first credentials are wrong |
| `url` | The value of `AWS_ENDPOINT_URL`, when castor cannot reach it |
| `identity` | The ARN of the credentials |
| `detail` | The code and the text of AWS, or only the HTTP status |

Three texts still go to the standard error: what `print` in a file writes, what is wrong with the command line, and a
warning when the file declares nothing and has a `main`, but castor has no `--arguments` for it.

## Text

The output is ASCII. A character outside it is an escape, such as `\u00e9`, so a value cannot change your terminal. JSON
can hold only valid UTF-8. An argument with other bytes is an object, `{"base64": "..."}`. In all other texts, such as a
message or a path, each such byte becomes `\ufffd`.
