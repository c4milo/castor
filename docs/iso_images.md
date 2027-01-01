# ISO images

A computer without an operating system needs a medium to install one from. `iso_image` declares such a medium: an ISO image that
installs an [OCI image](images.md) and a Linux kernel on the disk of a computer. `castor build` makes it on Linux and on
macOS, without root and without Docker. For an AMI, or a virtual machine that starts without an installation, make a
[disk image](disk_images.md) instead.

The ISO image works in three places:

- As a CD of a virtual machine.
- As the virtual CD of the BMC of a server, the small computer that controls the server over the network.
- On a USB stick.

One ISO image can start on both amd64 and arm64. The computer needs UEFI. That is the common standard of firmware, the
program that starts a computer. UEFI has a check with the name Secure Boot. When it is on, the firmware starts only
programs with a signature that it knows. castor signs its programs, so Secure Boot can be on after you add your certificate
to the firmware.

## Before you start

You need:

- The program to run, and the other files of its OCI image. They must not need a shared library that the image does not
  have. For a system with packages, such as systemd, use [a root file system](images.md#start-from-a-root-file-system).
- A Linux kernel for the architecture of each image. [The kernel](#the-kernel) says which ones work, and how to copy one.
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
    kernels     = {"amd64": "build/vmlinuz"},
    cmdline     = "console=ttyS0 panic=10",
    certificate = "secure_boot.pem",
)
```

| Argument | Value |
| --- | --- |
| `name` | The name of the file, without `.iso`. It has the rules of the name of an OCI image |
| `images` | A list with the results of calls of `oci_image`: one, or one for each architecture |
| `kernels` | A dict from each architecture, `"amd64"` or `"arm64"`, to the path of its Linux kernel on this computer |
| `cmdline` | The command line, which has the options of Linux: 2047 printable ASCII characters at most. The default is empty |
| `certificate` | The path of the certificate on this computer, a PEM file. All ISO images and disk images of one run need the same key |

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
sha256:ba921ee27b3b5a84571c6e4a58e96b08c9ba091779a6d376432e72be69b707a2  out/web
sha256:c06645e46e26379352b0cca1803e7c6c599fde3e9a7c1e4ecbc33e627443ecfd  out/web.iso
```

The second digest is that of the file. The same version of castor, the same files and the same key give the same ISO
image on each computer. `castor show` needs no key.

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

The installer never erases data:

- It installs only when the computer has exactly one disk besides the ISO image. With more disks, it lists them and
  changes nothing. A disk that the firmware reports as removable, such as most USB sticks, does not count.
- It writes only where the disk has zeros. When it finds data, it stops. If that data is in the middle of the disk, the
  installer can have filled a part of the zeros before it.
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

The disk gets a unified kernel image: one EFI program with the kernel, its command line and the files of the image. At each
start, Linux unpacks the files into memory and does not use the disk again:

- What the system writes to its files is gone after a restart. The disk has no free partition for data.
- The system needs more than twice its size in memory: more than 2 GiB for a system of 1 GiB.
- The first program is castor's own. It mounts `/proc`, `/sys` and `/dev`, and then becomes the `entrypoint`, which runs
  as root and as process 1. The image cannot have a file at `/init`, or in `/.castor`, `/dev`, `/proc` or `/sys`. The name `/TRAILER!!!` marks the
  end of the files for Linux, so castor refuses it too.
- castor configures no network, loads no kernel module and starts no other service. Your program does that. A kernel with
  `CONFIG_IP_PNP` can also set its address, with `ip=` in `cmdline`.
- When the `entrypoint` ends, Linux stops with a kernel panic. With `panic=10` in `cmdline`, the computer starts again
  after 10 seconds.
- Without `console=`, Linux chooses where its messages go. For the console of a BMC, it is often `console=ttyS0` on
  amd64, and `console=ttyAMA0` on arm64.

## The kernel

castor does not build or download a kernel. It takes one that UEFI can start (`CONFIG_EFI_STUB`), of version 5.8 or later,
and for the architecture of its image. The kernel needs no signature.
One that you build yourself also needs `CONFIG_BLK_DEV_INITRD`, `CONFIG_BINFMT_ELF`, `CONFIG_PROC_FS`, `CONFIG_SYSFS` and
`CONFIG_DEVTMPFS`. The kernels of distributions have them.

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
- **Readers.** The files are signed but not encrypted.

> [!CAUTION]
> Put no secret in an ISO image. Each person who has the ISO image or the disk can read its files.

## What castor refuses

- Two images for one architecture, an image without a kernel for its architecture, and a kernel without an image.
- For each architecture, a kernel of more than 128 MiB, or a kernel and files of more than 1 GiB together.
- An OCI image `web.iso` next to an ISO image `web`, because both would be `out/web.iso`.
- A key that does not belong to the certificate, that is not RSA, or that a password protects. For a key in the older form
  `BEGIN RSA PRIVATE KEY`, castor prints the command that converts it.
- For the installer: a disk that is too small, and a medium whose bytes changed since the build.

castor does not support BIOS firmware, 32-bit UEFI firmware, or an update of a system that is installed.
