# Contributing

## Check a change

You need Zig 0.16.0 and git. The first build fetches the other tools.

```sh
zig build test
zig build test --release=safe
```

The first command runs the tests, the lint and the format check. It also compares what `castor show` prints for
`examples/instance.star` and `examples/cells.star` with the `.txt` file beside each one. For a new example, add its
name to `add_example_checks` in [build.zig](build.zig). After a change that alters the output on purpose, write the
file again:

```sh
zig build run -- show examples/instance.star > examples/instance.txt
```

`zig build test -Dtest-filter="volumes"` leaves out the unit tests that do not have that text in
their name. The lint and the example checks still run.

## Add a resource

1. Write a struct in `src/aws/` with the arguments of the function. Their names are those of the properties in the
   CloudFormation resource type.
2. Give it `key`, the fields that tell two of them apart, and `check`, which refuses what AWS would refuse. A type
   also needs `parent`, the field that leads to its account, region and VPC, when it has neither `region` nor
   `account`, or when a check needs its VPC.
3. Add a field to `Resource` in [src/aws/aws.zig](src/aws/aws.zig). The name of the field is the name of the
   function. Add each new record or enum that a file uses to `value_types` there.
4. Add each new limit to [src/limits.zig](src/limits.zig), and each mistake to
   [test/configuration_test.zig](test/configuration_test.zig). Add the function to the README.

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
| [src/main.zig](src/main.zig) and [src/source_files.zig](src/source_files.zig) | The program: its command line, and the files that it reads |
| [src/configuration.zig](src/configuration.zig) | The run of the files |
| [src/limits.zig](src/limits.zig) | The limits |
| [src/show.zig](src/show.zig) | The output of `castor show` |
| [src/aws/](src/aws) | The resources of AWS and their checks |
| [test/](test) | The message for each mistake in a file, and what `castor show` writes for files that are right |
| [build/](build) and [tools/](tools) | The lint, and the check of the commit messages |
| [examples/](examples) | Files that are right, and what `castor show` prints for them |
