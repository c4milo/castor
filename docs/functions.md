# Built-in functions

A network has a block of addresses, such as `10.0.0.0/16`, and each of its subnets needs a part that no other subnet
has. These functions compute the parts, so that a file does not list each one by hand.

A block is a string in CIDR notation: its first address, a slash, and its prefix length. The prefix length is the number
of bits, from the left, that all addresses of the block have in common. An IPv4 address has 32 bits, so a `/24` leaves 8
bits free and has 2^8 = 256 addresses. A prefix length that is larger by 1 gives a block of half the size. A `/16` has
space for two `/17` blocks, four `/18` blocks or 256 `/24` blocks.

| Function | Result |
| --- | --- |
| `cidr_subnets(cidr_block, prefix_lengths)` | A list with one block for each prefix length |
| `cidr_address(cidr_block, index)` | One address of the block, without a prefix length. The first one has the index 0 |
| `cidr_contains(outer, inner)` | Whether each address of the block `inner` is also in the block `outer` |
| `cidr_overlaps(first, second)` | Whether two blocks have an address in common |
| `cidr_details(cidr_block)` | A `CidrDetails` with the fields `prefix_length`, `first_address`, `last_address` and `address_count` |

Write the names of the arguments, as for every function of castor. Blocks and addresses are strings, so a result can go
directly into an argument such as `cidr_block`.

## Divide a block

```python
private_block, public_block, database_block = cidr_subnets(
    cidr_block     = "10.0.0.0/16",
    prefix_lengths = [18, 20, 20],
)
```

The results are `10.0.0.0/18`, `10.0.64.0/20` and `10.0.80.0/20`. For subnets of one size, repeat the prefix length:
`[24] * 3` gives three `/24` blocks.

`castor show` prints the block that each subnet gets. `aws_vpc` and `aws_subnet` accept only blocks from `/16` to `/28`,
as AWS does. `cidr_subnets` can return a smaller one, and `aws_subnet` then refuses it.

castor takes the prefix lengths in their order. Each subnet gets the lowest free addresses that can hold it. A block can
start only at a multiple of its size, so a large block after a small one leaves a gap. castor fills the gap with a later
block that fits:

```python
cidr_subnets(cidr_block = "10.0.0.0/16", prefix_lengths = [20, 18, 20])
# ["10.0.0.0/20", "10.0.64.0/18", "10.0.16.0/20"]
```

A subnet always fits when the block has enough free addresses for it.

### Add a subnet later

AWS cannot change the block of a subnet. When the block in the file changes, somebody must replace the subnet and
everything in it. So change the list only at its end:

- A new prefix length at the end does not change the blocks before it.
- A prefix length that you insert, remove or change can move each block after it.

To add zones later, first divide the network into one block for each kind of subnet, such as private and public. Make
each block larger than its subnets need today. Then divide it into one subnet for each zone.
[examples/subnets.star](../examples/subnets.star) does this for three zones. Its private block is a `/18`, which has
space for four `/20` subnets, so you can add a fourth zone but not a fifth.

## Take one address

```python
cidr_address(cidr_block = "10.0.1.0/24", index = 10)  # "10.0.1.10"
```

A cloud provider can keep some addresses of a subnet for itself. AWS keeps the first four and the last one.
`cidr_address` returns these too, and `aws_network_interface` refuses them.

## Compare two blocks

This function stops the run when a network overlaps the network of an office:

```python
def check_network(cidr_block: str) -> None:
    if cidr_overlaps(first = cidr_block, second = "10.8.0.0/16"):
        fail(cidr_block + " overlaps the network of the office")
```

`cidr_contains(outer = "10.0.0.0/16", inner = "10.0.1.0/24")` returns `True`, because the first block has all addresses
of the second one. To look for one address, write it as a block: `10.0.1.10/32`, or `2001:db8::a/128` for IPv6.

An IPv4 block and an IPv6 block have no address in common, so `cidr_overlaps` and `cidr_contains` return `False` for
them.

## Read a block

```python
details = cidr_details(cidr_block = "10.0.1.0/24")
details.prefix_length  # 24
details.first_address  # "10.0.1.0"
details.last_address   # "10.0.1.255"
details.address_count  # 256
```

`address_count` counts all addresses, also those that a cloud provider keeps.

## IPv4 and IPv6

Every function takes blocks of both. The results have the shortest form of an IPv6 address, in lowercase letters, such
as `2001:db8::/64`. The `aws_` functions do not take IPv6 blocks yet.

## What castor refuses

Each mistake is an error with its place in the file:

- A text that is not a block, such as `10.0.0.0` or `10.0.0.0/33`. castor also refuses an IPv6 address with an IPv4
  address in it, such as `::ffff:10.0.0.0/112`.
- A block whose address is not its first one, such as `10.0.0.1/16`. Write `10.0.0.0/16`.
- A prefix length that is less than that of the block, or more than 32 for IPv4 or 128 for IPv6.
- A subnet for which the block has no space left.
- An `index` after the last address, a negative one, or one of 2^63 or more in an IPv6 block. For the last address of a
  block, use `cidr_details`.
- More than 1000 prefix lengths in one call.
