# ISO images

A computer without an operating system needs a medium to install one from. `iso_image` declares such a medium: an ISO image that
installs an [OCI image](images.md) and a Linux kernel on the disk of a computer. `castor build` makes it on Linux and on
macOS, without root. It can also compile the kernel, and only that needs Docker or Podman. For an AMI, or a virtual machine
that starts without an installation, make a [disk image](disk_images.md) instead.

The ISO image works in three places:

- As a CD of a virtual machine.
- As the virtual CD of the BMC of a server, the small computer that controls the server over the network. The BMC needs
  the URL of the image. [`aws.s3_object`](aws.md#iso-images-in-a-bucket) declares the image as an object in a bucket, and
  castor shows its URL.
- On a USB stick.

One ISO image can start on both amd64 and arm64. The computer needs UEFI. That is the common standard of firmware, the
program that starts a computer. UEFI has a check with the name Secure Boot. When it is on, the firmware starts only
programs with a signature that it knows. castor signs its programs, so Secure Boot can be on after you add your certificate
to the firmware.

## Before you start

You need:

- The program to run, and the other files of its OCI image. They must not need a shared library that the image does not
  have. For a system with packages, such as systemd, use [a root file system](images.md#start-from-a-root-file-system).
- A Linux kernel for the architecture of each image. castor can compile one, which needs [Docker](https://docs.docker.com/get-started/get-docker/)
  or [Podman](https://podman.io/docs/installation). You can also give the file of a finished kernel. [The kernel](#the-kernel)
  explains both.
- A private key and its certificate. Make them once, in the folder of your Starlark file, and use them for all your
  computers:

  ```sh
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=our servers" -keyout secure_boot.key -out secure_boot.pem
  ```

  Each computer that has your certificate starts what this key signs. Keep the key secret, and do not commit it. castor
  takes an RSA key of 2048, 3072 or 4096 bits with the public exponent 65537, in a file with the line `BEGIN PRIVATE KEY`.
  The command above writes such a file. Each UEFI firmware can check 2048 bits, and some cannot check more.

## Declare an ISO image

Write this into `web.star`:

```python
system = oci_image(
    name         = "web",
    files        = {"/usr/bin/server": "build/server"},
    architecture = "amd64",
    entrypoint   = ["/usr/bin/server"],
)
iso_image(
    name        = "web",
    images      = [system],
    kernels     = {"amd64": linux_kernel()},
    cmdline     = "console=ttyS0 panic=10",
    certificate = "secure_boot.pem",
)
```

| Argument | Value |
| --- | --- |
| `name` | The name of the file, without `.iso`. It has the rules of the name of an OCI image |
| `images` | A list with the results of calls of `oci_image`: one, or one for each architecture |
| `kernels` | A dict from each architecture, `"amd64"` or `"arm64"`, to its Linux kernel: the result of `linux_kernel`, or the path of a finished kernel on this computer |
| `cmdline` | The command line, which has the options of Linux: 2047 printable ASCII characters at most. The default is empty |
| `certificate` | The path of the certificate on this computer, a PEM file. All ISO images and disk images of one run need the same key |
| `install_on` | The disk that gets the system: `"smallest_disk"`, or a slot such as `"PciRoot(0x0)/Pci(0x2,0x0)"`. [The disk](#the-disk) explains both. Without it, the computer must have exactly one disk |

The paths start at the folder of the file that you give to castor. The result has the field `name`.

### Two architectures in one ISO image

The firmware of a computer starts only the program for its own architecture, so one ISO image can install both amd64 and
arm64 computers. Declare an OCI image for each architecture, and give both and their kernels to `iso_image`:

```python
iso_image(
    name        = "web",
    images      = [web_amd64, web_arm64],
    kernels     = {"amd64": "build/vmlinuz-amd64", "arm64": "build/vmlinuz-arm64"},
    cmdline     = "console=ttyS0 console=ttyAMA0 panic=10",
    certificate = "secure_boot.pem",
)
```

The file has both systems, so it is about twice as large. A computer reads and installs only its own. Both systems have the
same command line. Linux ignores a console that the computer does not have.

## Build it

`castor build` needs the private key when the file declares an ISO image. The path of the key starts at the current folder:

```console
$ castor build --secure-boot-key secure_boot.key web.star out
castor: compiling Linux 7.3.11 for amd64 with docker. The first build can take more than half an hour. The next build uses the same kernel again
...
sha256:ba921ee27b3b5a84571c6e4a58e96b08c9ba091779a6d376432e72be69b707a2  out/web
sha256:c06645e46e26379352b0cca1803e7c6c599fde3e9a7c1e4ecbc33e627443ecfd  out/web.iso
```

The last digest is that of the ISO image. The same version of castor, the same files and the same key give the same ISO
image on each computer. `castor show` needs no key. When a file declares an
`aws.s3_object`, `castor show` also reads all files of the image, to find its URL.

## Install

1. Attach the ISO image to the computer as a CD, or write it to a USB stick. **This erases the stick**, so first find its
   name with `lsblk` on Linux, or with `diskutil list` on macOS:

   ```sh
   # Linux
   sudo dd if=out/web.iso of=/dev/sdX bs=4M conv=fsync
   ```

   ```sh
   # macOS
   diskutil unmountDisk /dev/diskN
   sudo dd if=out/web.iso of=/dev/rdiskN bs=4m
   ```

2. Add your certificate to the firmware. The file `CASTOR.CER` on the ISO image has it, in the form that firmware reads.
   In the menu of the firmware, add this file to the list `db`, which has the certificates that Secure Boot accepts. Keep
   the certificates that are there: the firmware can need those of Microsoft for a network card or a graphics card.

   Before you save, compare the SHA-256 fingerprint that the menu shows with that of your own certificate. Somebody who
   changed the ISO image can also have changed `CASTOR.CER`:

   ```sh
   openssl x509 -in secure_boot.pem -noout -fingerprint -sha256
   ```

   Then turn Secure Boot on. The firmware can do that only when it has a platform key (PK). When it has none, first restore
   the default keys in the same menu, and then add your certificate.

   A computer with Secure Boot off also installs the system, but its firmware checks no signature.
3. Start the computer, and choose the CD or the USB stick in the boot menu. When the firmware reports `Access Denied` or
   `Security Violation`, your certificate is not in `db`. The installer copies the system to the disk, reads the system
   back to check it, and starts the computer again:

   ```text
   castor: disk of 953869 MiB:
   castor: PciRoot(0x0)/Pci(0x2,0x0)/NVMe(0x1,00-25-38-5A-91-B0-12-34)
   castor: installing 18 MiB
   castor: 10%
   ...
   castor: 100%
   castor: checking the disk
   castor: installed. The computer starts again
   ```

4. The ISO image can stay attached. When the computer starts from it again, the installer finds the system on the disk,
   checks all its bytes, and starts it:

   ```text
   castor: checking the system on the disk
   castor: the disk has this system already, so castor starts it
   castor: starting Linux. If no text follows, check console= in cmdline
   ```

   Without the ISO image, the computer starts from the disk, and castor prints only the last line.

### The disk

`install_on` says which disk gets the system when the computer has more than one:

| `install_on` | The disk |
| --- | --- |
| Not given | The only disk. With more disks, the installer lists them and changes nothing |
| `"smallest_disk"` | The smallest one. When several disks have that size, it is the one whose path comes first in alphabetical order |
| A slot, such as `"PciRoot(0x0)/Pci(0x2,0x0)"` | The one disk in that slot. When the slot has no disk or more than one, the installer lists all disks and changes nothing |

Use `"smallest_disk"` when the disk for the system is smaller than the disks for data. Use a slot when the disks have the same
size, or when the disk for the system is not the smallest.

> [!WARNING]
> `"smallest_disk"` takes the smallest disk that the firmware shows at that moment. When the disk for the system is missing or
> broken, that is a disk for data, and it gets the system if it is blank. An internal SD card can also be the smallest disk.
> Use a slot if that can happen.

To find the slot, start the computer once from an ISO image without `install_on`. The installer then lists the disks. The list
can disappear after 10 seconds, so take a photo of the screen, or record the serial console:

```text
castor: found 2 disks. Without install_on, castor needs exactly one
castor: disk of 953869 MiB:
castor: PciRoot(0x0)/Pci(0x2,0x0)/NVMe(0x1,00-25-38-5A-91-B0-12-34)
castor: disk of 953869 MiB:
castor: PciRoot(0x0)/Pci(0x3,0x0)/NVMe(0x1,00-25-38-5A-91-B0-56-78)
castor: nothing changed. Set install_on of iso_image, and build the image again
```

The line after each size is the path of the disk in the firmware. The last part of an NVMe path has the number of the disk
itself, so leave it out. The rest is the slot, which stays the same when you replace the disk:

```python
install_on = "PciRoot(0x0)/Pci(0x2,0x0)"
```

The last part of a SATA path is the port, so keep it: `"PciRoot(0x0)/Pci(0x17,0x0)/Sata(0x0,0xFFFF,0x0)"`. With another disk
controller, several disks share the first parts of the path. Then give as many parts as you need to name one disk.
Computers of the same model with the same cards usually have the same slots. The names of Linux, such as `/dev/sda`, do not
work here, because the installer runs before Linux.

A disk that the firmware reports as removable, such as most USB sticks, does not count. When any disk has this system already,
the installer starts that system and installs nothing, also when `install_on` names another disk.

The installer never erases data:

- It writes only where the disk has zeros. When it finds data, it stops, and it does not try another disk. If that data
  is in the middle of the disk, the installer can have filled a part of the zeros before it.
- When an installation stops early, for example because the power fails, start from the ISO image again, and the installer
  completes it. When castor says that the ISO image has wrong bytes, erase the disk first.

After it says why it stops, it gives control back to the firmware after 10 seconds.

To install a new version, first erase the whole disk. A virtual machine can get a new disk instead. For a server, start
another Linux, for example from a USB stick, and find the name of the disk with `lsblk`. **The next command deletes all data
on the disk**, and `-z` makes it write zeros:

```sh
sudo blkdiscard -f -z /dev/nvme0n1
```

## The system

The disk gets a unified kernel image: one EFI program with the kernel, its command line and the files of the image. castor
compresses the files with zstd, so that the ISO image is smaller. At each start, Linux unpacks them into memory and does not
use the disk again:

- What the system writes to its files is gone after a restart. The disk has no free partition for data.
- The system needs more than twice the size of its files in memory: more than 2 GiB for files of 1 GiB. This is their size
  without the compression. Linux gives them half of the memory at most.
- The first program is castor's own. It mounts `/proc`, `/sys` and `/dev`, and then becomes the `entrypoint`, which runs
  as root and as process 1. The image cannot have a file at `/init`, or in `/.castor`, `/dev`, `/proc` or `/sys`. The name `/TRAILER!!!` marks the
  end of the files for Linux, so castor refuses it too.
- castor configures no network, loads no kernel module and starts no other service. Your program does that. A kernel with
  `CONFIG_IP_PNP`, such as that of `linux_kernel`, can also set its address, with `ip=` in `cmdline`.
- When the `entrypoint` ends, Linux stops with a kernel panic. With `panic=10` in `cmdline`, the computer starts again
  after 10 seconds.
- Without `console=`, Linux chooses where its messages go. For the console of a BMC, it is often `console=ttyS0` on
  amd64, and `console=ttyAMA0` on arm64.

## The kernel

The kernel is the main program of Linux. It starts first, and it has a driver for each disk, network card and other device of
the computer. A driver is in the kernel itself, or in a separate file, which is a module. Each architecture in `kernels` has
one of these:

- `linux_kernel()`, for a kernel that castor compiles. Use this when you have no kernel yet, or when you want to choose its
  options. It needs Docker or Podman, and time for the first build.
- The path of a finished kernel, such as that of a Linux distribution.

### A kernel that castor compiles

A kernel of `linux_kernel` has no modules: all its drivers are in the kernel itself.

```python
iso_image(
    name        = "gateway",
    images      = [gateway],
    kernels     = {"amd64": linux_kernel(config = {"CONFIG_WIREGUARD": "y"})},
    cmdline     = "console=ttyS0 panic=10 ip=dhcp",
    certificate = "secure_boot.pem",
)
```

[examples/compiled_kernel.star](../examples/compiled_kernel.star) is a complete file with such a kernel.

| Argument | Value |
| --- | --- |
| `version` | A version of Linux from kernel.org, 6.12 or later, such as `"7.3.11"`. The default is a version that castor names, and `castor show` prints it. castor does not compile release candidates |
| `sha256` | The SHA-256 of `linux-<version>.tar.xz`. Give it together with `version`. For Linux 7, copy it from [sha256sums.asc](https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc). For Linux 6, the folder is `v6.x`. The kernel developers sign this file with PGP, and castor does not check that signature |
| `config` | A dict from the name of an option to its value, as in the file `.config` of Linux: `"y"`, `"n"`, a number, or a text with its own quotes such as `'"text"'`. A text can have letters, digits, spaces and `_-+.,:/=@%` |

**What the kernel supports.** The virtual machines of QEMU, KVM, VMware, EC2 (Nitro) and Google Cloud, those of Hyper-V on amd64,
and common servers. The tests of castor start the kernel only in QEMU.

- Disks: NVMe, SATA, virtio, USB sticks, and the RAID controllers of Broadcom and Microchip. On amd64, also the disks of
  Hyper-V and the PVSCSI disks of VMware.
- Network cards: virtio, ENA, gVNIC, VMXNET3, Intel, Broadcom, NVIDIA (Mellanox) and Realtek. On amd64, also those of Hyper-V.
- The network: `ip=` in `cmdline`, IPv6, VLANs, bonds, bridges and nftables.
- RAID 0 and RAID 1 over several disks, and encrypted disks (dm-crypt). For another RAID level, give its option, such as
  `"CONFIG_MD_RAID10": "y"`.
- File systems: ext4, XFS, FAT, overlayfs and ISO 9660.
- What containers need: cgroups, namespaces and seccomp. A program without root can make a user namespace. To forbid that,
  give `"CONFIG_USER_NS": "n"`.

**Tracing with eBPF.** Tools such as bpftrace need a description of the data types in the kernel. Linux can include it in the
kernel, in the BPF Type Format (BTF). castor leaves BTF out, because it makes the kernel larger and the build slower. These
options add it:

```python
linux_kernel(config = {
    "CONFIG_DEBUG_KERNEL":      "y",
    "CONFIG_DEBUG_INFO_DWARF5": "y",
    "CONFIG_DEBUG_INFO_BTF":    "y",
})
```

A tool can need more options. Many need `CONFIG_KPROBES`, `CONFIG_FUNCTION_TRACER` and `CONFIG_FTRACE_SYSCALLS`, and on arm64
also `CONFIG_PERF_EVENTS`.

**The options.** [common.config](../src/linux_kernel/common.config),
[hardening.config](../src/linux_kernel/hardening.config), [amd64.config](../src/linux_kernel/amd64.config) and
[arm64.config](../src/linux_kernel/arm64.config) have the options of castor. Linux gives each other option its default.
`config` adds an option, or replaces one of castor's, with these limits:

- `"m"` is not possible, because castor builds no modules.
- `CONFIG_BINFMT_ELF`, `CONFIG_BLK_DEV_INITRD`, `CONFIG_DEVTMPFS`, `CONFIG_EFI_STUB`, `CONFIG_PROC_FS`, `CONFIG_RD_ZSTD` and
  `CONFIG_SYSFS` must be `"y"`, because the system cannot start without them.

Linux leaves out an option without a message when it does not know it, or when another option is missing. For an option of
`config`, of `hardening.config` or of the list above, castor stops the build and names it. For the other options of castor,
castor prints a line with `castor: note:` after the build. Look for these lines when you choose another `version`, or turn off
an option such as `CONFIG_PCI`.

**How castor compiles it.** castor runs `docker build` and `docker run`, or the same commands of Podman when the computer has no
Docker. Docker needs Buildx, which Docker Desktop and the packages of Docker have. The program must be running: castor does not try Podman when Docker is installed and stopped. To use Podman
then, give `--container-program podman`. In the container, a compiler from Debian compiles the source from kernel.org.
The steps are in [`src/linux_kernel/Dockerfile`](../src/linux_kernel/Dockerfile).
castor pins the source by its SHA-256, the Debian image by its digest, and the packages by a date. So each computer makes the
same kernel, also an arm64 computer for amd64. The container needs the internet: Docker Hub, snapshot.debian.org and
cdn.kernel.org.

**How long it takes.** The first build can take more than half an hour. castor keeps the kernel in its cache, so the next
build needs no container. castor compiles again when `version`, `sha256` or `config` changes, or when a new version of castor
changes its own options or its compiler.

**The cache.** It is the folder `castor/kernels` in `$XDG_CACHE_HOME`, in `~/Library/Caches` on macOS, or in `~/.cache` on Linux.
castor puts the kernels in it into your images, so only your user can have access to the folder. castor deletes no kernel, so delete the
folder when it is too large. When you stop a build with Ctrl-C, a folder `build-...` stays in it, which you can delete too.

Docker also keeps the compiler and the source. `docker builder prune` and `docker image prune` delete them, and also what your other
projects left in the cache of Docker.

**Security fixes.** You do not need a new version of castor for a newer Linux: give the newer `version` and its `sha256`. Then build
the image again, and install it. For an AMI, this is [a new version](disk_images.md#make-a-new-version).

### A finished kernel

A path in `kernels` names the file of a finished kernel. This needs no container. castor takes a kernel that UEFI can start
(`CONFIG_EFI_STUB`), of version 5.9 or later, and for the architecture of its image. The kernel needs no signature.
One that you build yourself also needs `CONFIG_BLK_DEV_INITRD`, `CONFIG_BINFMT_ELF`, `CONFIG_PROC_FS`, `CONFIG_RD_ZSTD`,
`CONFIG_SYSFS` and `CONFIG_DEVTMPFS`. The kernels of distributions have them. castor cannot see which
options a finished kernel has. Without `CONFIG_RD_ZSTD`, or with Linux 5.8, the system starts with a kernel panic. Linux often
prints `compression method zstd not configured` before it.

The drivers that your program needs, such as that of the network card, must be in the kernel itself. As an alternative,
put the modules in the image, and let your program load them. With Secure Boot on, the kernel of most distributions loads
only modules that the distribution signed.

A Linux distribution has its kernel at `/boot/vmlinuz-<version>`, often as a file that only root can read. This copies the
kernel of the computer that you use into the folder `build`:

```sh
sudo install -m 644 -o "$USER" "/boot/vmlinuz-$(uname -r)" build/vmlinuz
```

For arm64, the kernel can be inside another file, and castor says so:

- For a file that gzip compressed, run `gunzip -c vmlinuz-<version> > vmlinuz`.
- For another EFI program with the kernel inside, as in Ubuntu 26.04, run
  `objcopy -O binary --only-section=.linux vmlinuz-<version> vmlinuz` on Linux for arm64. It is in the package `binutils`.

## Configure each machine

Each machine often needs its own address, name or role. Declare an ISO image for each one in a loop, with a configuration
file or a command line of its own. [examples/install_images.star](../examples/install_images.star) does that for the
machines of a rack. The signature covers the configuration too. One run can declare 64 ISO images and 64 OCI images, so
that is 64 machines of one architecture, or 32 machines with an ISO image for both.

With one ISO image for all machines, the program must find its configuration itself. For example, it can read the serial
number of the machine in `/sys/class/dmi/id/product_serial`, and ask a server for the configuration with that number.

## What the signature protects

With Secure Boot on, the firmware refuses an installer or a system that somebody changed after the build. That includes
the kernel, the command line and each file of the image. The signature does not protect from these:

- **Secure Boot that is off.** The firmware then starts any program.
- **Other programs that the firmware accepts.** With the certificates of Microsoft in `db`, it also starts the systems of
  many distributions.
- **An older version, or the ISO image of another machine.** Each one that your key signed stays valid.
- **A stolen key.** Make a new key and certificate, and build the ISO images again. On each computer, remove the old
  certificate from `db`, and add it to the list `dbx`, which has what the firmware refuses. Then add the new certificate to
  `db`. The firmware now refuses the installed system too, so erase the disk and install the new ISO image.
- **A large quantum computer.** It could make a false signature, because the signature is RSA and not post-quantum. castor
  cannot use a post-quantum signature yet: the [UEFI specification 2.11](https://uefi.org/specs/UEFI/2.11/32_Secure_Boot_and_Driver_Signing.html)
  of December 2024 has none for the programs that firmware starts.
- **A program that runs as root in the system.** Linux lets root change parts of the running kernel. With a kernel of
  `linux_kernel`, `lockdown=integrity` in `cmdline` forbids most of that.
- **Readers.** The files are signed but not encrypted.

> [!CAUTION]
> Put no secret in an ISO image. Each person who has the ISO image or the disk can read its files.

## What castor refuses

- Two images for one architecture, an image without a kernel for its architecture, and a kernel without an image.
- For each architecture, a kernel of more than 128 MiB, or a kernel and files that have more than 1 GiB
  together before the compression.
  castor knows the size of a kernel of `linux_kernel` only after `castor build` has compiled it.
- An OCI image `web.iso` next to an ISO image `web`, because both would be `out/web.iso`.
- A key that does not belong to the certificate, that is not RSA, or that a password protects. For a key in the older form
  `BEGIN RSA PRIVATE KEY`, castor prints the command that converts it.
- An `install_on` that is not `"smallest_disk"` and does not have the form of a slot.
- For the installer: a choice that is not exactly one disk, a disk that has data or is too small, and a medium whose bytes changed since the build.

castor does not support BIOS firmware, 32-bit UEFI firmware, or an update of a system that is installed.
