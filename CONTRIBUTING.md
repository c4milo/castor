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

After a change to `Configuration`, or to how `build.zig` exports a module, also run the program that uses castor as a library.
CI compares its output with `expected.txt`:

```sh
(cd examples/network_service && zig build run | diff -u expected.txt -)
```

`zig build test -Dtest-filter="volumes"` leaves out the unit tests that do not have that text in
their name. The lint, the example checks and `test/command_test.sh` still run.

After a change to `castor apply`, to `castor adopt`, to `castor identity`, to `src/io/http_client.zig` or to an
`aws_` file in `src/io/`, also run castor against moto, an emulator of AWS. You need [uv](https://docs.astral.sh/uv/), which
gets Python and moto. CI does not run this test:

```sh
zig build
uv run test/emulator_test.py zig-out/bin/castor
uv run test/apply_emulator_test.py zig-out/bin/castor
uv run test/ami_emulator_test.py zig-out/bin/castor
uv run test/tls_emulator_test.py zig-out/bin/castor
```

The last one needs a Python with OpenSSL 3.5 or later.

After a change to `src/redfish/` or to `src/cli/redfish_commands.zig`, also run castor against
[sushy-tools](https://docs.openstack.org/sushy-tools/latest/), an emulator of a BMC. `test/redfish_test.sh` shows a file for it.
Change `url`, give the `uuid` that `curl http://127.0.0.1:8000/redfish/v1/Systems/<ID>` prints, and give `image` a URL that the
emulator can download. Never test castor with a real BMC that is not yours:

```sh
uvx --from sushy-tools sushy-emulator --fake -i 127.0.0.1 --port 8000
```

sushy-tools has HTTPS with only TLS 1.2, which castor refuses. This command turns on TLS 1.3. It needs a Python with OpenSSL 3.5
or later, for the post-quantum key exchange. Give `certificate = "server.pem"` in the file:

```sh
uvx --from sushy-tools python -c 'import ssl; ssl.PROTOCOL_TLSv1_2 = ssl.PROTOCOL_TLS_SERVER
from sushy_tools.emulator.main import main; main()' --fake -i 127.0.0.1 --port 8000 \
  --ssl-certificate src/io/test_tls/server.pem --ssl-key src/io/test_tls/key.pem
```

The tests of the HTTP client and `test/tls_emulator_test.py` use the certificates and the key in `src/io/test_tls/`. To make
new ones, run `src/io/test_tls/make.sh`. It needs OpenSSL 3.4 or later.

After a change to `src/boot/`, `src/disk/` or `src/io/boot_programs/`, also start an ISO image and disk images in virtual
machines. The test needs Ubuntu 26.04, and CI runs it. `boot_files.sh` adds the other architecture to apt on your computer. The job
`boot` of [ci.yml](.github/workflows/ci.yml) shows the packages:

```sh
zig build
sudo test/boot_files.sh boot
test/boot_test.sh zig-out/bin/castor boot
```

Such a change, a new stdx or a new release of Zig can change the digests of the ISO image and the disk
images. Then update `iso_digest`, `disk_digest` and `signed_disk_digest` in `test/command_test.sh`.

The test also needs Docker or Podman, because one of its systems has kernels that castor compiles. The first time, that takes
more than half an hour.

After a change to `examples/container_host/` or to the options of the kernel, start the hosts of that example. The test needs
Ubuntu 26.04 and Docker, and CI runs it. The job `host` of [ci.yml](.github/workflows/ci.yml) shows the packages:

```sh
zig build
docker build --platform linux/amd64 --output type=tar,dest=/tmp/root.tar examples/container_host
docker build --platform linux/amd64 --build-arg RUNTIME_PACKAGES= --output type=tar,dest=/tmp/other_root.tar examples/container_host
test/host_test.sh zig-out/bin/castor amd64 /tmp/root.tar /tmp/other_root.tar /bin/busybox
```

After a change to `src/linux_kernel/`, compile the default kernel for both architectures, and the kernel with BTF for
amd64. `test/kernel_digests.txt` has the digests, and each computer must give the same. Write new ones into it when your change
gives others, and CI then checks them on Linux for amd64 and arm64, with Docker and with Podman:

```sh
zig build
test/kernel_test.sh zig-out/bin/castor amd64
test/kernel_test.sh zig-out/bin/castor arm64
test/kernel_test.sh zig-out/bin/castor amd64-btf
```

To take a newer Linux, change `default_version` and `default_sha256` in `src/linux_kernel/linux_kernel.zig`, and do the same.

Both changes also change the kernel of `examples/ami.star` and `examples/server_ami.star`. Then update `description` and
`ami_name` in `examples/ami.txt` and `examples/server_ami.txt`. For a newer Linux, also update its version and its SHA-256 there.

## Add a resource

1. Write a struct with the arguments of the function. For AWS, put it in `src/resources/aws/`, and use the names of the
   properties in the CloudFormation resource type. For CoreWeave, put it in `src/resources/coreweave/`, and use the
   names in its Terraform provider. For Redfish, put it in `src/resources/redfish/`, and use the names in the schemas of DMTF.
2. Give it `key`, the fields that tell two of them apart, and `rules`, what the value of each field must be. A text or
   a number without a rule does not compile. [src/dique/dique.zig](src/dique/dique.zig) has the kinds of rules.
3. Give it `check` when the provider would refuse a combination of values, or of resources. When the rule of one field needs
   code, give the field `Rule.custom` and write the rule there. A type of AWS also needs `parent`, the field that leads
   to its account, region and VPC, when it has neither `region` nor `account`, or when a check needs its VPC. A type of
   CoreWeave needs it when it belongs to a resource that has a `zone`. When an ID or a slug is the name of the resource, give
   the type `name_field`. When it has an argument with the name `rules`, call the rules `field_rules`.
   When the provider demands an earlier call, find it with `scope.need`, so that the resource waits for it. Add a test to
   [test/dependency_test.zig](test/dependency_test.zig).
4. Add a field to `Resource` in [src/resources/aws/aws.zig](src/resources/aws/aws.zig),
   [src/resources/coreweave/coreweave.zig](src/resources/coreweave/coreweave.zig) or
   [src/resources/redfish/redfish.zig](src/resources/redfish/redfish.zig). The name of the field is the name of the
   function. Add each new record or enum that a file uses to `value_types` there. Redfish
   has none yet, so copy the `value_types` of CoreWeave, and the lines of its `define` that use them.
5. Add each new limit to [src/limits.zig](src/limits.zig), and each mistake to
   [test/configuration_test.zig](test/configuration_test.zig), or to a test that it imports. Add the function to the table in the
   README, and its arguments to [docs/aws.md](docs/aws.md), [docs/coreweave.md](docs/coreweave.md) or [docs/redfish.md](docs/redfish.md).
6. Show how a person uses the resource. Add a file to [examples/](examples) for a real purpose, or add the resource to a
   file there. Put the main lines in the description of the pull request. Do this for a changed resource too.

For a new provider, make a folder in `src/resources/`. Add the provider to `Provider` in
[src/resources/resource.zig](src/resources/resource.zig). The name of its tag is the name of its module. The compiler then
names each `switch` that needs it. Call the `define` of the provider in [src/configuration.zig](src/configuration.zig).

## Add a request to AWS

Each service has a folder in [src/aws/](src/aws), such as [src/aws/ec2/](src/aws/ec2). The types of the requests are in
its `types.zig`, and those of the answers in its `outputs.zig`. Both come from AWS's own model of the service, at commit
`88ab1a9` of [aws/api-models-aws](https://github.com/aws/api-models-aws). Add the name of the request to the
`operations.zon` of the service, and the members of the answer that castor reads to `outputs` there. Then get the newest
models, and write the types again:

```bash
tools/aws_update.sh
```

The script needs git, curl and jq. It prints the changes, with the new commit for this section. Name the type in the
file of the service, such as `ec2.zig`, and add its parameters to the test beside it. For a new service, also add the
folder of its model to [tools/aws_update.sh](tools/aws_update.sh), and its folder in `src/aws/` to `aws_services` in
[build.zig](build.zig), to [src/aws/aws.zig](src/aws/aws.zig), and to the last test of
[src/aws/response_test.zig](src/aws/response_test.zig).

The model allows requests that AWS refuses, and requests that AWS accepts but castor must not send. So `operations.zon`
can also change a type. For example, it can make a member required, or leave one out. `Operations` in
[tools/aws_types.zig](tools/aws_types.zig) has every option.

AWS KMS uses JSON, which the tool does not support. castor has only its request `Decrypt`, written by hand in
[src/aws/kms.zig](src/aws/kms.zig). The EBS direct APIs have a path for each operation, which the tool does not support
either. [src/aws/ebs.zig](src/aws/ebs.zig) has the three requests that write a snapshot, also written by hand.

The script also compares the regions with those of the AWS SDK for Go, and prints each difference. Change
[src/aws/region.zig](src/aws/region.zig) by hand, because the SDK does not have the last zone of a region. The list of
regions that AWS publishes has it. A [job on GitHub](.github/workflows/aws_models.yml) runs the script each Monday, and
opens an issue when it prints something.

The models miss many rules, so castor's own ones stay in `src/resources/aws/`.
[test/aws_limits_test.zig](test/aws_limits_test.zig) compares castor's limits with those of the models. Add each new
type that has limits to this test. The module `aws_limits` in [build.zig](build.zig) names the services whose types the
test can use, so add the service there when it is not in the list. The test does not compile when a type that it names
has a limit that the test does not mention.

[test/aws_required_test.zig](test/aws_required_test.zig) does the same for the arguments that a file must give. Name each
new resource there, with the requests that make it and the source of each member that they require. When castor has no
type for the request yet, write `no_request`, and replace it when castor gets the type. The test does not compile when a
resource is missing from it. It fails when an argument that AWS requires has a default, unless the test gives its source
as `default`. When AWS requires a member and the model does not, add the member with the source `unmodeled`.

## Change the settings of cloud-init

A program writes the types of `cloud_config` from the schema of cloud-init. Do not edit
`src/builtin/cloud_init/types.zig` or `docs/cloud_init_types.md` by hand. [tools/cloud_init/](tools/cloud_init/README.md)
explains how to take a newer schema, and how to refuse a key.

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
| [src/main.zig](src/main.zig) and [src/cli/format_files.zig](src/cli/format_files.zig) | The program: its command line, and `castor fmt` |
| [src/cli/build_images.zig](src/cli/build_images.zig) | `castor build` |
| [src/cli/file_run.zig](src/cli/file_run.zig) | The run of the first file, and the second run after castor has read the data sources |
| [src/cli/arguments_file.zig](src/cli/arguments_file.zig) | The part that reads the JSON of `--arguments` |
| [src/io/source_files.zig](src/io/source_files.zig) | The part that reads the Starlark files |
| [src/oci_image.zig](src/oci_image.zig) | `oci_image`, its checks, and the list of images |
| [src/io/layer_files.zig](src/io/layer_files.zig) and [src/io/image_layout.zig](src/io/image_layout.zig) | The part that reads the files of an image, and writes the image |
| [src/iso_image.zig](src/iso_image.zig) | `iso_image`, its checks, and the list of ISO images |
| [src/disk_image.zig](src/disk_image.zig) | `disk_image`, its checks, and the list of disk images |
| [src/system_checks.zig](src/system_checks.zig) | The checks that ISO images and disk images share: the kernel, the files and the certificate |
| [src/io/system_files.zig](src/io/system_files.zig) | The part that reads the kernels and the certificate of ISO images and disk images, and checks their private key |
| [src/io/iso_file.zig](src/io/iso_file.zig), [src/io/disk_file.zig](src/io/disk_file.zig) | The parts that write an ISO image and a disk image |
| [src/linux_kernel/](src/linux_kernel) | `linux_kernel`, its checks, the options of the kernel, and what the container runs |
| [src/io/kernel_cache.zig](src/io/kernel_cache.zig) and [src/cli/kernel_builds.zig](src/cli/kernel_builds.zig) | The part that compiles a kernel in a container, and keeps it |
| [src/io/boot_programs/](src/io/boot_programs) | The programs that run on the computer that an ISO image starts: the installer, the start of a unified kernel image, and the first program under Linux. A disk image has the last two |
| [src/io/aws_client.zig](src/io/aws_client.zig) | The client of an emulator of AWS |
| [src/io/aws_sessions.zig](src/io/aws_sessions.zig) | The credentials for each account, and the check that they belong to it |
| [src/io/aws_credential_source.zig](src/io/aws_credential_source.zig) and [src/io/credential_process.zig](src/io/credential_process.zig) | Where the first credentials come from |
| [src/io/aws_identity.zig](src/io/aws_identity.zig) | The AWS identity of credentials, and the parts of its ARN |
| [src/io/aws_transport.zig](src/io/aws_transport.zig) and [src/io/secret_filter.zig](src/io/secret_filter.zig) | The part that sends each request and reads its answer, and the part that hides a credential in an answer |
| [src/io/http_client.zig](src/io/http_client.zig) | The HTTP client, which keeps a connection to one server |
| [src/io/root_certificates.zig](src/io/root_certificates.zig) | The part that reads the root certificates of this computer, or those in `AWS_CA_BUNDLE` |
| [src/connection_failure.zig](src/connection_failure.zig) and [src/io/aws_failure.zig](src/io/aws_failure.zig) | Why castor could not connect to a provider, and the words for AWS |
| [src/io/redfish_client.zig](src/io/redfish_client.zig) | The part that sends requests to a BMC |
| [src/cli/bmc_trust.zig](src/cli/bmc_trust.zig) and [src/io/server_certificates.zig](src/io/server_certificates.zig) | How castor knows that a server is the BMC of the file, and why TLS failed |
| [src/cli/redfish_commands.zig](src/cli/redfish_commands.zig) | What `castor apply` and `castor run` do with a BMC |
| [src/configuration.zig](src/configuration.zig) | The run of the files |
| [src/builtin/](src/builtin) | The [built-in functions](docs/functions.md) that belong to no cloud provider, and the computation under them |
| [src/limits.zig](src/limits.zig) | The limits |
| [src/adopt/](src/adopt) | What `castor adopt` does with the resources that it finds: the names, the order, the data sources, the code and the report. `src/resources/aws/` has the part that finds them. After a change to the output, also change [docs/json.md](docs/json.md) |
| [src/show.zig](src/show.zig) | The output of `castor show` |
| [src/plan.zig](src/plan.zig) | What castor has to do for each resource, and what each one waits for |
| [src/show_data_source.zig](src/show_data_source.zig) and [src/lookup_report.zig](src/lookup_report.zig) | The output for data sources, and for what is wrong with them |
| [src/show_comparison.zig](src/show_comparison.zig) and [src/change_lines.zig](src/change_lines.zig) | The output of `castor apply --dry-run`. The second file has the values that differ |
| [src/apply/](src/apply) | The run of `castor apply` for AWS: the order of the creates, the waits, the progress and the result, also with `--json`. After a change to the output, also change [docs/json.md](docs/json.md) |
| [src/cli/apply_command.zig](src/cli/apply_command.zig) and [src/cli/live_area.zig](src/cli/live_area.zig) | The clock, Ctrl-C and the terminal of that run |
| [src/cli/apply_disks.zig](src/cli/apply_disks.zig) and [src/io/temporary_disks.zig](src/io/temporary_disks.zig) | The disks that `castor apply` sends to AWS: the key, the kernels and the temporary files |
| [src/cli/signing.zig](src/cli/signing.zig) | The key of `--secure-boot-key`, and the signature of each image |
| [src/open_creates.zig](src/open_creates.zig) and [src/io/state_folder.zig](src/io/state_folder.zig) | The state of a project: the creates whose result castor may not know, and the folder with the lock |
| [src/show_image_change.zig](src/show_image_change.zig) | The output of `castor apply` for Redfish without `--dry-run`, and of `castor run`, also with `--json`. After a change, also change [docs/json.md](docs/json.md) |
| [src/identity_show.zig](src/identity_show.zig) | The output of `castor identity`, as text and with `--json`, and the connection failures of `castor apply --dry-run` and `castor adopt`. After a change, also change [docs/json.md](docs/json.md) |
| [src/cli/aws_commands.zig](src/cli/aws_commands.zig) | The connection and the comparison of `castor apply`, and the run of `castor identity`. `castor adopt` uses its connection |
| [src/json_show.zig](src/json_show.zig) and [src/json_lines.zig](src/json_lines.zig) | The output of `castor show` and `castor apply --dry-run` with `--json`. After a change, also change [docs/json.md](docs/json.md) |
| [src/cli/reporter.zig](src/cli/reporter.zig) | The choice between text and JSON |
| [src/resources/](src/resources) | The resources and their checks, with a folder for each provider. [aws/](src/resources/aws) also has the comparison with what AWS has, the requests that create a resource (`creation.zig`), and the data sources. The files outside the folders serve all providers |
| [src/aws/](src/aws) | The library that writes and signs requests to AWS, reads the answers, the files of the AWS tools and the output of `credential_process`, and makes login tokens for RDS. Its tests have a fake EC2 |
| [src/redfish/](src/redfish) | The library that logs in to a BMC, and changes the drive, the boot and the power of a host. It knows nothing about castor, and does no I/O. [fake_bmc.zig](test/fake_bmc.zig) is the BMC of its tests |
| [src/oci/](src/oci) | The library that writes the documents of an OCI image. It knows nothing about castor, and does no I/O |
| [src/boot/](src/boot) | The library that makes an ISO image and a disk image: the initramfs, the EFI programs and their signatures. It does no I/O |
| [src/disk/](src/disk) | The library that writes a partition table, a FAT32 volume and an ISO 9660 image. The installer uses it too |
| [src/dique/](src/dique) | dique, the library that checks the fields of a struct against the rules that the struct declares. It knows nothing about AWS or castor |
| [src/uikit/](src/uikit) | uikit, the styles and the parts of what castor prints, such as a title and a summary. It knows nothing about castor, and does no I/O |
| [test/](test) | The message for each mistake in a file, also in an image, the command line, the start of an ISO image and of disk images in virtual machines, what `castor show` writes for files that are right, the comparison of declared resources with a fake EC2, the code that `castor adopt` prints for it, the comparison of castor's limits with those of AWS's models, and the tests of `castor apply`, `castor adopt` and `castor identity` with moto, which CI does not run. [library_test.zig](test/library_test.zig) tests what another program uses |
| [build/](build) and [tools/](tools) | The lint, the check of the commit messages, and the tools that write the types of `src/aws/` and compare its regions with those of AWS |
| [examples/](examples) | Files that are right, and what `castor show` prints for them. [network_service](examples/network_service) is a program that uses castor as a library |
