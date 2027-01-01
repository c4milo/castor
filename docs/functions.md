# Built-in functions

castor has functions for blocks of IP addresses, functions that [check and read names](#check-and-read-names), and a
function that [keeps a value out of the output](#keep-a-value-out-of-the-output).
[`cloud_config`](cloud_config.md) writes the user data of an instance, and has its own page.
[`encrypted_secret`](secrets.md) names a value in an encrypted file, and also has its own page.

## Blocks of addresses

A network has a block of addresses, such as `10.0.0.0/16`, and each of its subnets needs a part that no other subnet
has. These functions compute the parts and compare blocks, so that a file does not list each block by hand.

A block is a string in CIDR notation: its first address, a slash, and its prefix length. The prefix length is the number
of bits, from the left, that all addresses of the block have in common. An IPv4 address has 32 bits, so a `/24` leaves 8
bits free and has 2^8 = 256 addresses. A prefix length that is larger by 1 gives a block of half the size. A `/16` has
space for two `/17` blocks, four `/18` blocks or 256 `/24` blocks.

| Function | Result |
| --- | --- |
| `cidr_subnet(cidr_block, prefix_length, index)` | The part of a block that has this size and this position |
| `cidr_address(cidr_block, index)` | One address of a block, without a prefix length |
| `cidr_contains(outer, inner)` | Whether each address of the block `inner` is also in the block `outer` |
| `cidr_overlaps(cidr_blocks)` | A list of the pairs of blocks that have an address in common |

Write the names of the arguments, as for each function in the modules `aws` and `coreweave`. Blocks and addresses are
strings, so a result can go directly into an argument such as `cidr_block`.

## Compute the block of a subnet

```python
cidr_subnet(cidr_block = "10.0.0.0/16", prefix_length = 20, index = 0)  # "10.0.0.0/20"
cidr_subnet(cidr_block = "10.0.0.0/16", prefix_length = 20, index = 4)  # "10.0.64.0/20"
```

`index` counts parts of the size that you ask for, from 0. A `/16` has 16 parts of the size `/20`, so the last one has
the index 15.

### Use subnets of different sizes

The parts of two sizes cover the same addresses, so skip those that a subnet has already. A `/18` is as large as four
`/20`. After the first `/18`, the first free `/20` has the index 4, and not 1:

| Block of `10.0.0.0/16` | `/18` | `/20` |
| --- | --- | --- |
| `10.0.0.0/18` | 0 | 0 to 3 |
| `10.0.64.0/18` | 1 | 4 to 7 |
| `10.0.128.0/18` | 2 | 8 to 11 |
| `10.0.192.0/18` | 3 | 12 to 15 |

For other sizes, multiply: the `/18` with the index `n` starts at the `/20` with the index `n * 2^(20 - 18)`. Place the
largest blocks first, so that no space is lost between them.

`aws.subnet` refuses a block that overlaps another subnet of the VPC. An index that is higher than necessary only leaves
addresses free, if no other subnet has that part. `castor show` prints the block that each subnet gets.

`aws.vpc` and `aws.subnet` accept only blocks from `/16` to `/28`, as AWS does. `cidr_subnet` can return a smaller one,
and `aws.subnet` then refuses it.

### Divide a VPC in two steps

Give each kind of subnet a block of its own, and then divide that block among the zones:

```python
private_block = cidr_subnet(cidr_block = "10.0.0.0/16", prefix_length = 18, index = 0)  # "10.0.0.0/18"
public_block = cidr_subnet(cidr_block = "10.0.0.0/16", prefix_length = 20, index = 4)   # "10.0.64.0/20"
private_a = cidr_subnet(cidr_block = private_block, prefix_length = 20, index = 0)      # "10.0.0.0/20"
public_a = cidr_subnet(cidr_block = public_block, prefix_length = 24, index = 0)        # "10.0.64.0/24"
```

One rule of a security group can then name all the private subnets. Make each block larger than its subnets need today:
this `/18` has space for private subnets of the size `/20` in four zones, and not in a fifth.
[examples/subnets.star](../examples/subnets.star) has a private, a public and a database subnet in each of three zones.

### Keep the subnets where they are

AWS cannot change the block of a subnet. When the block in the file changes, somebody must replace the subnet and
everything in it. So give each zone a number, and never change it:

```python
ZONES = {"us-east-1a": 0, "us-east-1b": 1, "us-east-1c": 2}

blocks = [
    cidr_subnet(cidr_block = "10.0.64.0/20", prefix_length = 24, index = index)
    for zone, index in ZONES.items()
]
```

You can then add, remove or sort the zones, and no other subnet moves. These edits do move subnets:

- A different `prefix_length`, because `index` then counts parts of another size.
- A different `cidr_block` or `index`, also in the call that computes the block of a kind of subnet.
- Numbers from `enumerate` or from `range`. They change when somebody adds or removes a zone before the last one.

## Take one address

```python
cidr_address(cidr_block = "10.0.1.0/24", index = 10)  # "10.0.1.10"
```

The first address has the index 0. AWS keeps the first four addresses of a subnet and the last one. `cidr_address`
returns these too, and `aws.network_interface` refuses them.

## Compare blocks

A VPN or a peering connection cannot join two networks that have the same addresses. castor compares the subnets of one
VPC, but not two VPCs, and it does not know the network of your office. To stop the run
when two blocks overlap, write a function:

```python
def check_blocks(cidr_blocks: list[str]) -> None:
    overlaps = cidr_overlaps(cidr_blocks = cidr_blocks)
    if overlaps:
        fail("these blocks overlap: %s" % overlaps)
```

Each pair is a list of two blocks, in the order of `cidr_blocks`. When no blocks overlap, the result is an empty list,
which counts as false. [examples/networks.star](../examples/networks.star) checks the VPCs of two accounts and an
office.

`cidr_contains(outer = "10.0.0.0/16", inner = "10.0.1.0/24")` returns `True`, because the first block has all addresses
of the second one. To look for one address, write it as a block: `10.0.1.10/32`, or `2001:db8::a/128` for IPv6.

## IPv4 and IPv6

Each `cidr_` function takes both. An IPv4 block and an IPv6 block have no address in common. `cidr_subnet` and
`cidr_address` write an IPv6 address in its shortest form, in lowercase letters, such as `2001:db8::/64`.
`cidr_overlaps` returns each block as you wrote it. castor compares an IPv4 address that is written as IPv6, such as
`::ffff:a00:1`, as IPv6.

The rules of a [security group](aws.md#security-group-rules) and the entries of a [prefix list](aws.md#prefix-lists) take IPv6
blocks, and so do a [route](aws.md#routes), an entry of a [network ACL](aws.md#network-acls) and a
[condition](aws.md#listeners-and-rules) on the address of the client. AWS chooses the IPv6 block of a
[VPC](aws.md#more-blocks-and-ipv6), so a file cannot compute the IPv6 blocks of its subnets. It gives each subnet a number
instead.

The arguments of [CoreWeave](coreweave.md) that have blocks take both, except where that page says otherwise.

## Blocks that castor refuses

Each mistake is an error with its place in the file:

- A text that is not a block, such as `10.0.0.0` or `10.0.0.0/33`. castor also refuses an IPv6 address with an IPv4
  address in it, such as `::ffff:10.0.0.0/112`.
- A block whose address is not its first one, such as `10.0.0.1/16`. Write `10.0.0.0/16`.
- A prefix length that is less than that of the block, or more than 32 for IPv4 or 128 for IPv6.
- An `index` after the last subnet or address, a negative one, or one of 2^63 or more in an IPv6 block.
- More than 1000 blocks in one call of `cidr_overlaps`.

## Check and read names

The functions of `regex` check a text with a regular expression, a pattern that describes the text, and read its parts.
They need no `load`. This pattern is for names such as `payments-invoices-prod`:

```python
BUCKET_NAME = r"^(?P<team>payments|data-platform)-(?P<content>[a-z0-9-]+)-(?P<environment>prod|staging)$"

match = regex.search(BUCKET_NAME, "data-platform-click-logs-staging")
```

In this pattern, `^` is the start of the name and `$` is its end. Without them, `search` also accepts a longer text that
contains such a name. Parentheses make a group, a part of the match that you can read, and `?P<team>` names the group
`team`. `payments|data-platform` matches one of the two texts, so a hyphen in the name of a team does not end the group.
`[a-z0-9-]+` matches one or more lowercase letters, digits and hyphens.

The functions take their arguments in this order, without names:

| Function | Result |
| --- | --- |
| `regex.search(pattern, text)` | The first match, or `None` |
| `regex.search_all(pattern, text)` | A list of all matches |
| `regex.sub(pattern, replacement, text)` | The text with each match replaced. `\1` and `\g<name>` in the replacement stand for a group |
| `regex.split(pattern, text)` | The parts of the text between the matches. The pattern cannot have a group: write `(?:` in place of `(` |

- Write a pattern as a raw string, with an `r` before the quotes, such as `r"\d+"`. Without the `r`, `\` starts an
  escape of the string, such as `\n` for a line feed, and `"\d+"` is an error.
- The type of a match is `Match`. `search` returns `Match | None`, so test for `None` before you read the match.
- `match.text` is the text of the match, `match.groups[1]` that of the first group, and `match.named["team"]` that of
  the group `team`. The text of a group has the type `str | None`, because an optional group can have no part in the
  match. A tag must be a string, so [examples/bucket_names.star](../examples/bucket_names.star) has `if text != None`
  where it makes tags from the groups.
- A pattern has the syntax of [RE2](https://github.com/google/re2/wiki/Syntax), with a few differences. It cannot have a
  lookahead or a lookbehind, which test the text next to a match, as `(?=a)` does. It cannot have a backreference, which
  matches the text of an earlier group again, as `\1` does in a pattern of Python.
- A mistake in a pattern is an error with the place of the call.
- castor stops a run with an error after 100,000,000 steps. A search takes more steps when the text or the pattern is
  longer.

[The README of alondra](https://github.com/c4milo/alondra#the-module-regex) has all the fields of a match, and the
differences from RE2 and from `re` in Python.

## Keep a value out of the output

More people can often read what castor prints than the files, for example in the log of a CI job. `mask` takes a text and
keeps it out of the output:

```python
user_data = mask("""#cloud-config
runcmd:
  - [/opt/agent/enroll, --server, 10.20.30.40]
""")
```

`castor show` then prints `user_data = (masked)`. With `--json`, the value is the object
[`{"masked": true}`](json.md#masked-values). castor uses the real text to check the value and to compare it.

> [!CAUTION]
> `mask` hides the text only from castor's output. The text is still in the file and in git, or in the JSON that you give
> with `--arguments`, and the provider can show it. For example, each person who may call
> `ec2:DescribeInstanceAttribute` or `ec2:DescribeLaunchTemplateVersions` can read `user_data`. So `mask` does not make a
> file a safe place for a password.

Two arguments take a masked value: `user_data` of `aws.instance` and `aws.launch_template`, and each value in the
`engine_env` of an `InferenceRuntime`. They also take a plain string. All other arguments refuse a masked value.

- Mask the whole text. `"TOKEN=" + mask(token)` is an error, also with `%`, `format` and `join`. Write
  `mask("TOKEN=" + token)`.
- [`cloud_config`](cloud_config.md) refuses a masked value, because its result is a plain text. Mask the result, as in
  `user_data = mask(cloud_config(...))`.
- A value from [`--arguments`](../README.md#give-each-environment-its-own-values) is plain until the file masks it. The
  type of the parameter of `main` is `str`, and `main` calls `mask`.
- `print`, `str`, `repr` and `fail` write `<Masked>`. castor refuses a `user_data` or a value of `engine_env` that has
  `<Masked>` in it, because the real text is lost there.
- `Masked` is the type of the result. A function of yours that takes a plain or a masked text has the annotation
  `str | Masked`, as in `def make_server(user_data: str | Masked) -> None:`.
- The results of two calls are never equal, also when their texts are the same. Compare the texts before you mask them.
- The files can call `mask` 65,536 times.

castor also prints lines of a file, beside a mistake in them. There it shows asterisks for each string and comment
between the parentheses of `mask(...)`. The message of a mistake between them, such as a wrong name for `format`, can have
a part of the text. castor then says only that the text has a mistake. It does the same for a problem with a data source
that the file calls between them, or in a function that runs there. Only the message about a missing permission stays,
because it has no part of the text.

Write the text in quotes. Without them, as in `mask(abc-123)`, castor finds a wrong syntax or an unknown name, and shows
asterisks for all that is between the parentheses. For an argument or a field with a wrong name that
castor finds before it runs the file, it shows asterisks for the name.

castor cannot hide the text in these cases, so write it as a string directly between the parentheses:

- The string is in another place. With `proxy = "http://10.0.0.5:3128"` and then `mask(proxy)`, a mistake on the first
  line shows it, because [a text in a file is public](secrets.md#a-text-in-a-file-is-public).
- The call has another form, as in `(mask)("...")`, or another name, as in `m = mask` and then `m("...")`, or a wrong one,
  as in `maks("...")`.
- The text has no quotes, and it has a parenthesis, or the mistake that castor reports is outside the parentheses.
- You give the text to `print`, `fail` or another function before you mask it.
- The text is an argument of a data source, as in `mask(str(aws.data.vpc(tags = {"team": "..."}, ...)))`. castor prints the
  data sources that it reads, with their tags.

[examples/masked_values.star](../examples/masked_values.star) keeps the address of a log server out of the output.
