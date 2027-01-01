# Use castor from a Zig program

A service can declare resources for each request, such as a network for each new customer. The values come from the
request, and the resources from a file in [Starlark](https://github.com/bazelbuild/starlark), a small language with the
syntax of Python. As a library, castor runs the file with those values in the memory of the service, and gives it the
resources. It reads no file, and it calls no provider.

The code of this page is from [examples/network_service](../examples/network_service), a whole program. `zig build run`
in that folder runs it.

## Add castor to a project

You need Zig 0.16.0. This adds castor to `build.zig.zon`:

```sh
zig fetch --save git+https://github.com/c4milo/castor
```

In `build.zig`, set the option `starlark`, and give the module `castor` to your program. The last line puts the Starlark
file into the program:

```zig
const castor = b.dependency("castor", .{ .target = target, .release = optimize != .Debug, .starlark = true });
const module = b.createModule(.{ .root_source_file = b.path("src/main.zig"), .target = target, .optimize = optimize });
module.addImport("castor", castor.module("castor"));
module.addAnonymousImport("network.star", .{ .root_source_file = b.path("network.star") });
```

Without the option, a project gets only the module `aws`, which sends requests to AWS.

## Write the file

The parameters of a function say which values the file needs. By convention, its name is `main`. This is `network.star`:

```python
production = aws.account(name = "production", id = "222222222222")

def main(customer: str, region: str, cidr_block: str, zones: list[Zone]) -> None:
    project(name = "network-" + customer)
    vpc = aws.vpc(
        name       = customer,
        region     = aws.region(account = production, name = region),
        cidr_block = cidr_block,
    )
    for zone in zones:
        aws.subnet(
            name                    = "%s-%s" % (customer, zone.name),
            vpc                     = vpc,
            cidr_block              = cidr_subnet(
                cidr_block    = cidr_block,
                prefix_length = 20,
                index         = zone.index,
            ),
            availability_zone       = region + zone.name,
            map_public_ip_on_launch = zone.is_public,
        )
```

[AWS resources](aws.md), [CoreWeave resources](coreweave.md) and [Redfish](redfish.md) list the functions that a file can
call. The README of [alondra](https://github.com/c4milo/alondra), the interpreter in castor, describes the language.

A file with resources needs a [project](projects.md). `configuration.resources.project` has its name. For a program that
only reads the resources, give `init` the option `.needs_project = false`, and the file can omit the call.

## Give the values

Declare a struct with a field for each parameter. It can have as many fields as you need:

```zig
const std = @import("std");
const castor = @import("castor");

const Zone = struct { name: []const u8, index: u8, is_public: bool = false };

const Request = struct {
    customer: []const u8,
    region: []const u8,
    cidr_block: []const u8,
    zones: []const Zone,
};
```

`call` runs the file, and then calls the function with the fields of the struct:

```zig
var configuration: castor.Configuration = undefined;
try configuration.init(gpa, .{});
defer configuration.deinit(gpa);

const request: Request = .{
    .customer = "acme",
    .region = "us-east-1",
    .cidr_block = "10.16.0.0/16",
    .zones = &.{ .{ .name = "a", .index = 0 }, .{ .name = "b", .index = 1, .is_public = true } },
};
try configuration.define_type(Zone);
try configuration.call("network.star", @embedFile("network.star"), "main", request);
```

- A field can be a text, a number, a `bool`, an optional, an enum, a slice, or another struct.
- Call `define_type` for each struct and each enum inside the arguments. The file uses the name of the type in Zig. A type
  cannot have a name that castor uses already, such as `Subnet` or `Vpc`.
- `castor show` does not know the types of your program, so it cannot run a file that uses them. For another file,
  `castor show --arguments` calls `main` with [values from JSON](../README.md#give-each-environment-its-own-values).
- The text of the file must stay valid until `reset` or `deinit`, because castor reads its lines again for a message.
- For a file that uses `load`, give `init` a `loader`, which returns the text of each loaded file. The same rule applies to
  these texts.
- For a file that uses [`encrypted_secret`](secrets.md), give `init` a `secret_reader`. Its function `check` gets the file
  and the names that lead to a value, and returns null when the file has an encrypted value there. castor gives the program
  only this reference. The library has no function that decrypts the value yet.
- When Zig does not know the names of the values, `call` also takes a dict. The README of alondra
  [explains it](https://github.com/c4milo/alondra#give-values-to-a-file), and `castor.alondra` has its types.

> [!CAUTION]
> Give no secret to a file, except as a reference with `encrypted_secret`. A message can have a value in it, and
> `castor show` prints the arguments of each resource.
> [`mask()`](functions.md#keep-a-value-out-of-the-output) hides a value only after the file calls it.

## Read the resources

`all` gives the resources of one type, in the order of the calls. `get` gives the resource that an argument names:

```zig
var subnets = configuration.resources.all(castor.ResourceType("aws.subnet"));
while (subnets.next()) |subnet| {
    const vpc = configuration.resources.get(subnet.vpc);
    std.debug.print("{s} {s} in {s}\n", .{ subnet.name, subnet.cidr_block, vpc.name });
}
```

```text
acme-a 10.16.0.0/20 in acme
acme-b 10.16.16.0/20 in acme
```

A file can [mask](functions.md#keep-a-value-out-of-the-output) the `user_data` of an instance or a launch template, and the
values of `engine_env`. `text_of` gives the real text of such a field, masked or not:

```zig
const user_data = configuration.resources.masked_texts.text_of(instance.user_data.?);
```

`castor.show` writes all the resources as `castor show` does, and `castor.JsonShow` writes them as [JSON](json.md).

## Handle a failure

`call` returns `error.Failed`, and `configuration.evaluator.failure` says what is wrong:

- `failure.message()` is the message alone, for the answer to a request.
- The format `{f}` also writes the file, the line and each other type error, for the log of the service.
- `failure.kind` tells the causes apart:

| `kind` | Cause |
| --- | --- |
| `.arguments` | A value is missing, unknown, or of the wrong type for the function. No code has run |
| `.syntax`, `.type` | A mistake in the files, or a type without its `define_type`. No code has run |
| `.evaluation` | castor refuses a value, such as a CIDR block that is not valid, or the run failed in another way |
| `.heap_full`, `.step_limit` | The run needs more memory or more steps than the program allows |
| `.cancelled` | The program stopped the run |

For `.evaluation`, castor cannot tell whether the value came from the program or from the file. `failure.calls()` has the
calls that led to the mistake.

## Run files many times

`reset` forgets the last run and keeps the memory, so that the next run allocates nothing. Call it before each run after
the first one, also after a failure:

```zig
configuration.reset();
try configuration.define_type(Zone);
try configuration.call("network.star", @embedFile("network.star"), "main", request);
```

- `reset` also forgets the types of `define_type`. No text or slice from the last run is valid after it, so copy what you keep.
- A configuration can run one file at a time. For requests in parallel, make one configuration for each thread.
- Each configuration reserves 256 MiB for the values of a run. Set `heap_bytes` in the options of `init` to change that.
- `steps_max` in the same options limits the work of a run. A step is a small part of it, such as a call or an iteration of
  a loop.
- `configuration.evaluator.cancel()` stops the run, for example when a request takes too long. Another thread can call it. End
  that thread, or its timer, before `reset`, because a late call would stop the next run.
