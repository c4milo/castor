# Disk images and AMIs

A virtual machine starts from a disk. `disk_image` declares the disk: an [OCI image](images.md) and a Linux kernel, in a file
that a virtual machine with UEFI firmware can start. UEFI is the standard for the program that starts a computer.
`aws.ebs_snapshot` declares an EBS snapshot that holds the disk. `aws.image` declares an AMI from the snapshot, and
`aws.instance` can use the AMI. `castor build` makes the disk on Linux and on macOS, without root and without an instance. It
needs Docker or Podman only to compile a kernel.

`castor apply` sends the disk to an emulator of AWS, and [makes the AMI](#make-the-ami-with-castor-apply) there. castor does
not call AWS yet. For an AMI at AWS, castor writes the file, and you [upload it](#make-the-ami-by-hand) with two other tools.

To install an OCI image on a server, make an [ISO image](iso_images.md) instead.

## Before you start

You need:

- The program to run, and the other files of its OCI image. They must not need a shared library that the image does not
  have. For a system with packages, such as systemd, use [a root file system](images.md#start-from-a-root-file-system).
- [Docker](https://docs.docker.com/get-started/get-docker/) with Buildx, or [Podman](https://podman.io/docs/installation), to
  compile the Linux kernel. You do not need it when you have [a finished kernel](#the-kernel).
- For Secure Boot only: a certificate, its private key, and [a file with the keys of the firmware](#secure-boot).
- To make the AMI with `castor apply`: [an emulator of AWS](../README.md#see-what-castor-would-change-in-an-emulator).
- To make the AMI at AWS: [coldsnap, the AWS CLI, `jq` and credentials of AWS](#make-the-ami-by-hand).

## Declare a disk and its AMI

Write this into `web.star`:

```python
project(name = "shop")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

system = oci_image(
    name         = "web",
    files        = {"/usr/bin/server": "build/server"},
    architecture = "arm64",
    entrypoint   = ["/usr/bin/server"],
)
disk = disk_image(
    name    = "web",
    image   = system,
    kernel  = linux_kernel(),
    cmdline = "console=ttyS0 panic=10 ip=dhcp",
)
snapshot = aws.ebs_snapshot(name = "web", region = virginia, disk_image = disk)
image = aws.image(name = "web", snapshot = snapshot)
```

An instance then takes the result of `aws.image`:

```python
aws.instance(
    name            = "web-1",
    subnet          = subnet,
    image           = image,
    instance_type   = "m7g.medium",
    security_groups = [group],
)
```

`aws.launch_template` has the argument `image` too. An AMI that no file declares, such as one of Ubuntu, goes in `image_id`.
[examples/ami.star](../examples/ami.star) is a complete file with the network. It needs one file of yours,
`build/server-arm64`. [examples/server_ami.star](../examples/server_ami.star) has only a signed disk and its AMI, so
`castor apply` can create all of it. It also needs the two files of [Secure Boot](#secure-boot), `secure_boot.pem` and
`uefi_data.bin`.

These are the arguments of `disk_image`:

| Argument | Value |
| --- | --- |
| `name` | The name of the file, without `.img`. It has the rules of the name of an OCI image |
| `image` | The result of a call of `oci_image` |
| `kernel` | The Linux kernel: the result of `linux_kernel`, or the path of a finished kernel on this computer. [The kernel](#the-kernel) explains both |
| `cmdline` | The command line, which has the options of Linux: 2047 printable ASCII characters at most. The default is empty |
| `certificate` | Optional. The path of a certificate for [Secure Boot](#secure-boot) on this computer, a PEM file |

These are the arguments of `aws.ebs_snapshot`:

| Argument | Value |
| --- | --- |
| `name` | The value of the tag `castor:name` |
| `region` | The region of the snapshot. The AMI is in the same region |
| `disk_image` | The result of a call of `disk_image` |
| `tags` | As for [each resource](aws.md#functions) |

And these are the arguments of `aws.image`:

| Argument | Value |
| --- | --- |
| `name` | The start of the name of the AMI: 63 characters at most. They can be ASCII letters, digits, spaces and `()[]./-'@_` |
| `snapshot` | The result of a call of `aws.ebs_snapshot`. An instance needs an AMI of its own region |
| `uefi_data` | The path of a file with the keys for [Secure Boot](#secure-boot). It is required for a disk with a certificate, and castor refuses it for any other disk |
| `tags` | As for [each resource](aws.md#functions) |

The paths start at the folder of the file that you give to castor. For an AMI in two regions, call `disk_image` once, and
`aws.ebs_snapshot` and `aws.image` twice.

## Build the disk

```console
$ castor build web.star out
sha256:<digest of the OCI image>  out/web
sha256:<digest of the file>  out/web.img
```

The same version of castor and the same files give the same disk on each computer. The size of the disk is a whole number of
GiB, because AWS sells volumes in GiB. castor does not write the empty part, so the file takes less space on your computer
than its size. `ls -ls` shows both numbers.

When a file declares an `aws.ebs_snapshot`, `castor show` and `castor apply --dry-run` also read all files of the disk,
because the [description of the snapshot](#the-name-of-the-ami-and-the-description-of-the-snapshot) has their digest.

## The system

The disk has one partition with a unified kernel image: one EFI program with the kernel, its command line and the files of
the OCI image. The firmware starts it directly, without a boot loader. The system is the same as the one that an ISO image
installs, so [the same rules](iso_images.md#the-system) apply: the files are in memory, and what the system writes to them is
gone after a restart.

On an instance, these points are also important:

- **The network.** castor configures none. With `ip=dhcp` in `cmdline`, Linux gets its address from the VPC before it
  starts your program.
- **`user_data`.** The image has no cloud-init, so nothing reads the user data unless your program does.
- **Data.** To keep data, attach an `aws.volume`, and let your program mount it.
- **The console.** With `console=ttyS0`, the messages of Linux are in the system log of the instance.
- **A login.** The image has no SSH server and no shell, unless `files` or `rootfs` has them.

> [!CAUTION]
> Put no secret in a disk image. Each person who can use the AMI or read its snapshot can read its files.

### The kernel

`kernel` has one of these:

- `linux_kernel()`, for a kernel that castor compiles. Its architecture is that of the image. Without `config`, it has all
  options of the table below. The first build can take more than half an hour. [A kernel that castor compiles](iso_images.md#a-kernel-that-castor-compiles)
  has the arguments, and says what the kernel supports.
- The path of a finished kernel. [A finished kernel](iso_images.md#a-finished-kernel) says which kernels castor accepts, and how to
  copy one.

On AWS, a finished kernel itself, and not a module, also needs these options:

| Option | Why |
| --- | --- |
| `CONFIG_ENA_ETHERNET` | The driver of the network card |
| `CONFIG_IP_PNP_DHCP` | For `ip=dhcp` |
| `CONFIG_SERIAL_8250_CONSOLE` | For `console=ttyS0` |
| `CONFIG_BLK_DEV_NVME` | Only for a program that uses volumes. The start of the system does not need it |

castor cannot see in a finished kernel which options it has. The kernels of many distributions have ENA only as a module. For such a
kernel, put the module in the OCI image, and let your program load it and configure the network.

### The instance type

The AMI needs a type with UEFI. All types with a Graviton processor (arm64) have it. Of the types with an Intel or AMD
processor (amd64), those on [Nitro](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/launch-instance-boot-mode.html) have it,
with some exceptions such as bare metal. castor does not check the type.

## Secure Boot

With Secure Boot, the firmware of an instance starts only programs with a signature that it knows. It is off for an AMI
that has no keys. To turn it on, sign the disk, and give the AMI the certificate:

1. Make a private key and its certificate, as [for an ISO image](iso_images.md#before-you-start). The same key can sign both.
2. Write the certificate into a file with the keys of the firmware. This needs `cert-to-efi-sig-list` from the package
   `efitools`, which is for Linux (on macOS, use a container), and [python-uefivars](https://github.com/awslabs/python-uefivars) of AWS:

   ```sh
   cert-to-efi-sig-list -g "$(uuidgen)" secure_boot.pem secure_boot.esl
   uefivars -i none -o aws -O uefi_data.bin -P secure_boot.esl -K secure_boot.esl --db secure_boot.esl
   ```

   [AWS explains](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/create-ami-with-uefi-secure-boot.html) the keys. The
   file has only the certificate, and not your private key.
3. Name both files:

   ```python
   disk = disk_image(
       name        = "web",
       image       = system,
       kernel      = linux_kernel(),
       cmdline     = "console=ttyS0 panic=10 ip=dhcp",
       certificate = "secure_boot.pem",
   )
   snapshot = aws.ebs_snapshot(name = "web", region = virginia, disk_image = disk)
   image = aws.image(name = "web", snapshot = snapshot, uefi_data = "uefi_data.bin")
   ```

4. Build the disk with the private key:

   ```sh
   castor build --secure-boot-key secure_boot.key web.star out
   ```

   `castor apply` takes the same option, and builds the disk itself.

5. [Register the AMI](#make-the-ami-by-hand) with the file, start an instance, and
   [verify that Secure Boot is on](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/verify-uefi-secure-boot.html). The
   commands of AWS need a shell. When your image has none, your program can mount `efivarfs` and read the
   variable `SecureBoot`.

castor does not read what is in `uefi_data`, so do not leave out the last step:

- Without a platform key (the option `-P` above), Secure Boot stays off. The instance starts, and nothing says that its
  firmware checks no signature.
- With a platform key, but without the certificate of the disk in `db`, the instance does not start.

When somebody gets your private key, make a new key, a new certificate and a new `uefi_data`. Then make a new AMI, replace the
instances, and deregister the old AMI. An instance keeps the keys of the AMI that it started from.

[What the signature protects](iso_images.md#what-the-signature-protects) also applies to a disk image. Bare metal types have
no Secure Boot.

## Make the AMI with castor apply

`castor apply` makes the snapshot and the AMI that the emulator does not have. First start moto, an emulator of
AWS. In the folder of your file, write the file `credentials` and set the two variables, as in
[See what castor would change in an emulator](../README.md#see-what-castor-would-change-in-an-emulator). Use a file whose
resources castor [can create](aws.md#create-resources). This is [examples/server_ami.star](../examples/server_ami.star), next to
its files `build/server-arm64`, `secure_boot.pem` and `uefi_data.bin`:

```sh
castor apply --secure-boot-key secure_boot.key server_ami.star
```

castor does these steps:

1. It compares the file with the emulator. When the snapshot is there and complete, castor needs no key and no container program,
   and builds no disk.
2. It reads the private key of a disk with a certificate, and compiles the kernel of `linux_kernel` when the cache does not have it.
   `--container-program` chooses Docker or Podman, as for `castor build`.
3. It builds the disk in a temporary file. When this or the step before fails, castor has created nothing.
4. It starts the snapshot, and sends each block of 512 KiB that has data. In a terminal, the line of the snapshot shows
   how much AWS has, such as `sent 12 of 40 MiB`.
5. It waits until the snapshot is complete, for 15 minutes at most, and then registers the AMI.

The upload uses the [EBS direct APIs](https://docs.aws.amazon.com/ebs/latest/userguide/ebs-accessing-snapshot.html). So it needs
no S3 bucket, no IAM role for an import and no instance. The credentials need the permissions `ebs:StartSnapshot`,
`ebs:PutSnapshotBlock`, `ebs:CompleteSnapshot`, `ec2:RegisterImage` and `ec2:CreateTags`, and those to read snapshots and AMIs.

AWS encrypts the snapshot when the account has
[encryption by default](https://docs.aws.amazon.com/ebs/latest/userguide/encryption-by-default.html) in the region. If its KMS key is
one of yours, the credentials also need `kms:CreateGrant`, `kms:Decrypt`, `kms:DescribeKey`,
`kms:GenerateDataKeyWithoutPlaintext` and `kms:ReEncrypt*` for that key.

The temporary file is in the folder of the variable `TMPDIR`, or in `/tmp`. It needs as much space as the data of the disk,
and a file with several new disks needs the space for all of them. Only your user can read it, and it is gone when castor ends,
also after a crash.

When you press Ctrl-C during the upload, castor stops after the current block. AWS then has a snapshot with a part of the disk,
in the state `pending`, and no AMI can use it. Run the same command again: castor sends the whole disk to the same snapshot.
After 60 minutes without a request, AWS gives the snapshot the state `error`. castor then makes a new one. Delete the old one
yourself.

After a change to the disk, the snapshot and the AMI need a replacement, also when the snapshot is not complete. castor cannot
replace a resource yet, so it names the snapshot and creates nothing. First delete the old AMI and its snapshot, or remove the
tags of castor from them, as in [Make a new version](#make-a-new-version).

> [!NOTE]
> moto 5.2.7 differs from AWS in two ways. It drops the tags of a new AMI, so each later run makes another AMI. And it shows a
> snapshot as complete before castor has sent the disk, so after Ctrl-C the next run makes an AMI from a part of the disk. Start
> moto again before each run.

## Make the AMI by hand

castor cannot send a request to AWS yet. For an AMI at AWS, upload the disk with
[coldsnap](https://github.com/awslabs/coldsnap), a tool of AWS, and register the snapshot with the AWS CLI. You need:

- coldsnap 0.7.0 or later, the AWS CLI and `jq`, which reads the output of castor.
- Credentials of AWS that can make snapshots and AMIs in the account of the file.

If you have set the two variables for the emulator in this terminal, remove them first. Otherwise these commands go to the emulator,
with its false keys:

```sh
unset AWS_ENDPOINT_URL AWS_SHARED_CREDENTIALS_FILE
```

The snapshot needs the description that `castor show` prints, and the AMI needs the name that it prints as `ami_name`. Both
need the name of your [project](projects.md), here `shop`. Write the commands into a script, `make_ami.sh`, and run it with
`bash make_ami.sh`. `set -e` stops the script when a command fails. Without it, a failed build would leave an old disk in `out`, and the script would upload that disk with the description of the
new one. Do not change a file while the script runs, for the same reason.

```sh
set -e
castor build web.star out
json=$(mktemp)
castor show --json web.star > "$json"
description=$(jq -r 'select(.function == "aws.ebs_snapshot").description' "$json")
name=$(jq -r 'select(.function == "aws.image").ami_name' "$json")
rm "$json"
snapshot=$(coldsnap --region us-east-1 upload --wait --description "$description" \
    --tag Key=castor:project,Value=shop --tag Key=castor:name,Value=web out/web.img)
aws ec2 register-image --region us-east-1 --name "$name" \
    --architecture arm64 --virtualization-type hvm --boot-mode uefi --ena-support --imds-support v2.0 \
    --root-device-name /dev/xvda \
    --block-device-mappings "DeviceName=/dev/xvda,Ebs={SnapshotId=$snapshot,VolumeType=gp3,DeleteOnTermination=true}" \
    --tag-specifications 'ResourceType=image,Tags=[{Key=castor:project,Value=shop},{Key=castor:name,Value=web}]'
```

A signed disk also needs its private key for the build, and `--uefi-data` for the AMI:

```sh
set -e
castor build --secure-boot-key secure_boot.key web.star out
json=$(mktemp)
castor show --json web.star > "$json"
description=$(jq -r 'select(.function == "aws.ebs_snapshot").description' "$json")
name=$(jq -r 'select(.function == "aws.image").ami_name' "$json")
rm "$json"
snapshot=$(coldsnap --region us-east-1 upload --wait --description "$description" \
    --tag Key=castor:project,Value=shop --tag Key=castor:name,Value=web out/web.img)
aws ec2 register-image --region us-east-1 --name "$name" \
    --architecture arm64 --virtualization-type hvm --boot-mode uefi --ena-support --imds-support v2.0 \
    --root-device-name /dev/xvda --uefi-data "$(cat uefi_data.bin)" \
    --block-device-mappings "DeviceName=/dev/xvda,Ebs={SnapshotId=$snapshot,VolumeType=gp3,DeleteOnTermination=true}" \
    --tag-specifications 'ResourceType=image,Tags=[{Key=castor:project,Value=shop},{Key=castor:name,Value=web}]'
```

For amd64, write `--architecture x86_64`. When the file declares more than one snapshot or AMI, also select by `.name`
and `.region`.

When the script stops after the upload has started, a snapshot can exist already. Look for it, and delete it before you run
the script again, because castor stops when two snapshots of disk images have the same tags. `castor show web.star` prints the
description of the snapshot. The first command lists the snapshots with this description, and the second deletes one. When the
list has two, delete the one with the later `StartTime`:

```sh
aws ec2 describe-snapshots --region us-east-1 --owner-ids self \
    --filters Name=tag:castor:project,Values=shop Name=tag:castor:name,Values=web \
    Name=description,Values=sha256:7aa1...
aws ec2 delete-snapshot --region us-east-1 --snapshot-id snap-0123456789abcdef0
```

`register-image` prints the ID of the AMI. castor cannot make the instance yet, so start it with that ID, and with a subnet and a
security group of yours:

```sh
aws ec2 run-instances --region us-east-1 --image-id ami-0123456789abcdef0 --instance-type m7g.medium \
    --subnet-id subnet-0123456789abcdef0 --security-group-ids sg-0123456789abcdef0 \
    --tag-specifications 'ResourceType=instance,Tags=[{Key=castor:project,Value=shop},{Key=castor:name,Value=web-1}]'
```

### Make a new version

After a change to the disk, make the new snapshot and the new AMI with the same script. The old ones and the new ones then
have the same tags. castor finds a resource only by its project and its name, so `castor apply --dry-run` stops, and says that
`web` is two resources at AWS. Before you run it again, remove the tags from the old AMI and its snapshot:

```sh
aws ec2 delete-tags --region us-east-1 --resources ami-0123456789abcdef0 snap-0123456789abcdef0 \
    --tags Key=castor:project Key=castor:name
```

When no instance and no launch template needs the old AMI, deregister it. Its snapshot costs money until you delete it. This
command deletes both. When another AMI uses the snapshot, AWS keeps the snapshot:

```sh
aws ec2 deregister-image --region us-east-1 --image-id ami-0123456789abcdef0 --delete-associated-snapshots
```

## The name of the AMI and the description of the snapshot

Nobody can change what a snapshot or an AMI holds. So each has a text with a SHA-256 digest of what it holds:

| At AWS | Text | The digest covers |
| --- | --- | --- |
| The description of the snapshot | The digest, such as `sha256:7aa1...` | The disk and its certificate |
| The name of the AMI | The `name` from the file, a hyphen, and the digest | The disk, its certificate and the keys in `uefi_data` |

A change of any of them gives another text, and that is a new snapshot or a new AMI. The digest does not cover the signature,
because `castor show` and `castor apply --dry-run` have no private key. So it is another digest than the one that `castor build`
prints.

For a kernel of `linux_kernel`, the digest covers what castor compiles, and not the kernel itself: the source, the options, the
compiler and the steps. So `castor show` and `castor apply --dry-run` need no container, also before the first build. When one
of these changes, the snapshot and the AMI get another text.

`castor apply --dry-run` compares only with [an emulator of AWS](../README.md#see-what-castor-would-change-in-an-emulator)
today. It finds the snapshot and the AMI by the tags `castor:project` and `castor:name`, among those that the account owns.
When the text is another one, castor shows that `description` or `ami_name` differs, and that this forces a replacement. The cause can be a file of the
image, the kernel, the command line or the certificate. A new version of castor can also be the cause, because the disk has
programs of castor, and because castor can change its kernel options, its compiler
or how it compresses the files. A change of `uefi_data` replaces only
the AMI.

A backup of an instance or a volume can have its tags, also those of castor. AWS Backup, for example, copies them to the
AMIs and the snapshots that it makes. So castor skips each snapshot whose description is not such a digest, and each AMI whose
name does not end with one.

castor trusts the name and the description. It cannot see at AWS which disk or which keys an AMI has, and it does not
compare the snapshot of an AMI with the one that the file declares. It also does not say that an AMI is disabled.

## What castor refuses

- A kernel for another architecture than that of the image, a kernel of more than 128 MiB, or a kernel and files that have
  more than 1 GiB together before the compression. castor knows the size of a kernel of `linux_kernel` only after it
  has compiled it.
- An OCI image `web.img` next to a disk image `web`, because both would be `out/web.img`.
- A disk with a certificate in an AMI without `uefi_data`, because Secure Boot would be off. It also refuses `uefi_data` for a
  disk without a certificate, because Secure Boot would refuse the disk.
- Two certificates for different keys in one run, because castor takes one key.
- An instance or a launch template with both `image` and `image_id`, or with neither.

castor does not make a disk for BIOS firmware, and a disk image has no partition for data.
