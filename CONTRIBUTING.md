# Contributing

## Before you write code

- **A small fix** needs no issue. Open the pull request.
- **A new resource, a dependency, or a change of a function or a limit** needs an issue first.
- **A security bug** goes through the private route of [SECURITY.md](SECURITY.md), not an issue or a pull request.

## Check a change

You need Zig 0.16.0, git and bash. The first build fetches the other tools.

```sh
zig build test
zig build test --release=safe
```

The first command runs the tests, the lint and the format check. It fails when an example is not formatted, so run
`zig build run -- fmt examples` after you change one. It also compares what `castor show` prints for each example with
the `.txt` file beside it. For a new example, add its name to `add_example_checks` in [build.zig](build.zig). After a
change that alters the output on purpose, write the `.txt` file again:

```sh
zig build run -- show examples/instance.star > examples/instance.txt
```

`zig build test -Dtest-filter="volumes"` leaves out the unit tests that do not have that text in
their name. The lint, the example checks and `test/command_test.sh` still run.

After a change to `castor compare` or to `src/cli/aws_client.zig`, also run castor against moto, an emulator of AWS. You need
[uv](https://docs.astral.sh/uv/), which gets Python and moto. CI does not run this test:

```sh
zig build
uv run test/emulator_test.py zig-out/bin/castor
```

## Add a resource

1. Write a struct in `src/aws/` with the arguments of the function. Their names are those of the properties in the
   CloudFormation resource type.
2. Give it `key`, the fields that tell two of them apart, and `rules`, what the value of each field must be. A text or
   a number without a rule does not compile. [lib/dique/dique.zig](lib/dique/dique.zig) has the kinds of rules.
3. Give it `check` when AWS would refuse a combination of values, or of resources. When the rule of one field needs
   code, give the field `Rule.custom` and write the rule there. A type also needs `parent`, the field that leads to
   its account, region and VPC, when it has neither `region` nor `account`, or when a check needs its VPC.
4. Add a field to `Resource` in [src/aws/aws.zig](src/aws/aws.zig). The name of the field is the name of the
   function. Add each new record or enum that a file uses to `value_types` there.
5. Add each new limit to [src/limits.zig](src/limits.zig), and each mistake to
   [test/configuration_test.zig](test/configuration_test.zig), or to a test that it imports. Add the function to the table in the
   README, and its arguments to [docs/aws.md](docs/aws.md).
6. Show how a person uses the resource. Add a file to [examples/](examples) for a real purpose, or add the resource to a
   file there. Put the main lines in the description of the pull request. Do this for a changed resource too.

## Add a request to AWS

Each service has a folder in [lib/aws/](lib/aws), such as [lib/aws/ec2/](lib/aws/ec2). The types of the requests are in
its `types.zig`, and those of the answers in its `outputs.zig`. Both come from AWS's own model of the service, at commit
`8dd9701` of [aws/api-models-aws](https://github.com/aws/api-models-aws). Add the name of the request to the
`operations.zon` of the service, and the members of the answer that castor reads to `outputs` there. Then get the newest
models, and write the types again:

```bash
tools/aws_update.sh
```

The script needs git, curl and jq. It prints the changes, with the new commit for this section. Name the type in the
file of the service, such as `ec2.zig`, and add its parameters to the test beside it. For a new service, also add the
folder of its model to [tools/aws_update.sh](tools/aws_update.sh), and its folder in `lib/aws/` to `aws_services` in
[build.zig](build.zig), to [lib/aws/aws.zig](lib/aws/aws.zig), and to the last test of
[lib/aws/response_test.zig](lib/aws/response_test.zig).

The model allows requests that AWS refuses, and requests that AWS accepts but castor must not send. So `operations.zon`
can also change a type. For example, it can make a member required, or leave one out. `Operations` in
[tools/aws_types.zig](tools/aws_types.zig) has every option.

AWS KMS uses JSON, which the tool does not support. castor has only its request `Decrypt`, written by hand in
[lib/aws/kms.zig](lib/aws/kms.zig).

The script also compares the regions with those of the AWS SDK for Go, and prints each difference. Change
[lib/aws/region.zig](lib/aws/region.zig) by hand, because the SDK does not have the last zone of a region. The list of
regions that AWS publishes has it. A [job on GitHub](.github/workflows/aws_models.yml) runs the script each Monday, and
opens an issue when it prints something.

The models miss many rules, so castor's own ones stay in `src/aws/`.
[test/aws_limits_test.zig](test/aws_limits_test.zig) compares castor's limits with those of the models. Add each new
type that has limits to this test. The module `aws_limits` in [build.zig](build.zig) names the services whose types the
test can use, so add the service there when it is not in the list. The test does not compile when a type that it names
has a limit that the test does not mention.

## Commits

- The subject is `type: description` or `type(scope): description`, in 72 columns or fewer. A scope has lowercase
  letters and hyphens.
- The type is `feat`, `fix`, `docs`, `test`, `refactor`, `perf`, `build`, `ci` or `chore`.
- The body says why, in 100 words or fewer.
- A message names no AI tool, and it has no `Co-Authored-By` line.
- `zig build hooks` makes git check the messages and run the lint before each push.

## Where things are

| Path | Holds |
| --- | --- |
| [src/cli/main.zig](src/cli/main.zig) and [src/cli/source_files.zig](src/cli/source_files.zig) | The program: its command line, and the files that it reads |
| [src/oci_image.zig](src/oci_image.zig) | `oci_image`, its checks, and the list of images |
| [src/cli/layer_files.zig](src/cli/layer_files.zig) and [src/cli/image_layout.zig](src/cli/image_layout.zig) | The part of the program that reads the files of an image, and writes the image |
| [src/cli/aws_client.zig](src/cli/aws_client.zig) | The part of the program that sends signed requests to an emulator of AWS |
| [src/cli/format_files.zig](src/cli/format_files.zig) | The part of the program that runs `castor fmt` |
| [src/configuration.zig](src/configuration.zig) | The run of the files |
| [src/limits.zig](src/limits.zig) | The limits |
| [src/show.zig](src/show.zig) | The output of `castor show` |
| [src/show_comparison.zig](src/show_comparison.zig) | The output of `castor compare` |
| [src/aws/](src/aws) | The resources of AWS, their checks, and the comparison with what AWS has |
| [lib/aws/](lib/aws) | The library that writes and signs requests to AWS, reads the answers and a credentials file, and makes login tokens for RDS. Its tests have a fake EC2 |
| [lib/oci/](lib/oci) | The library that writes the documents of an OCI image. It knows nothing about castor, and does no I/O |
| [lib/dique/](lib/dique) | dique, the library that checks the fields of a struct against the rules that the struct declares. It knows nothing about AWS or castor |
| [test/](test) | The message for each mistake in a file, also in an image, the command line, what `castor show` writes for files that are right, the comparison of declared resources with a fake EC2, the comparison of castor's limits with those of AWS's models, and the test of `castor compare` with moto, which CI does not run |
| [build/](build) and [tools/](tools) | The lint, the check of the commit messages, and the tools that write the types of `lib/aws/` and compare its regions with those of AWS |
| [examples/](examples) | Files that are right, and what `castor show` prints for them |
