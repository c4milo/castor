# OCI images

`oci_image` declares a container image. castor builds it without a Dockerfile or Docker:

```python
image = oci_image(
    name         = "server",
    files        = {
        "/usr/bin/server":                    "build/server",
        "/etc/ssl/certs/ca-certificates.crt": "certificates/ca-certificates.crt",
    },
    architecture = "amd64",
    entrypoint   = ["/usr/bin/server", "--port", "8080"],
)
```

| Argument | Value |
| --- | --- |
| `name` | 128 characters at most: lowercase letters and digits, with `.`, `_`, `__` or hyphens between them, such as `web-server` |
| `rootfs` | Optional: the path on this computer of a tar file with [a root file system](#start-from-a-root-file-system) |
| `files` | A dict from the path of each file in the image to its path on this computer. Optional with `rootfs` |
| `architecture` | `"amd64"` or `"arm64"` |
| `entrypoint` | The program, by its path in the image, and its arguments |

A path on this computer starts at the folder of the file that you give to castor.

The result has the fields `name` and `digest`. The digest is a string such as `sha256:7aa1…`, which the file can use in
other calls. castor reads the files of each image to compute it, also for `castor show`.

## Build and run an image

`castor build` writes each image into a folder with its name, and prints its digest:

```console
$ castor build server.star out
sha256:7aa18cd1d25e7af3602315bdbd695753d9e6ca0c6c5d403be253d0609d067167  out/server
```

The folder is an [OCI image layout](https://github.com/opencontainers/image-spec/blob/main/image-layout.md). Podman runs
it as it is:

```sh
podman run oci:out/server
```

Docker and OrbStack can load it. The image has no tag, so `docker load` prints its ID, and `docker run <ID>` runs it:

```sh
tar -C out/server -c . | docker load
```

The computer needs the architecture of the image, or an emulator for it. castor does not push an image to a registry yet. A file can
already [declare it in a repository of Amazon ECR](aws.md#container-images).

To install an image on a computer that has no operating system, make an [ISO image](iso_images.md) from it. For
a virtual machine or an AMI, make a [disk image](disk_images.md).

## Start from a root file system

A list of files is enough for one program without shared libraries. For a system with packages, such as systemd, make a
tar file with its root file system, and give it to `rootfs`. castor does not install packages, so another tool makes the
file. For example, this `Dockerfile` has a small Debian with systemd and chronyd:

```dockerfile
FROM debian:13-slim AS system
RUN apt-get update && apt-get install -y --no-install-recommends systemd udev dbus chrony
RUN systemctl enable systemd-networkd

FROM scratch
COPY --from=system / /
```

This command writes the tar file:

```sh
docker build --platform linux/amd64 --output type=tar,dest=build/root.tar .
```

The image then has all of it, and the files of the list:

```python
system = oci_image(
    name         = "host",
    rootfs       = "build/root.tar",
    files        = {"/etc/systemd/network/10-dhcp.network": "host/10-dhcp.network"},
    architecture = "amd64",
    entrypoint   = ["/usr/lib/systemd/systemd"],
)
```

[examples/host_system.star](../examples/host_system.star) makes an ISO image from this system. [A host for
containers](container_host.md) is a larger example, with containerd and disks for data.

- castor keeps the mode, the numbers of the owner and the group, the symbolic links and the hard links. It leaves out the
  times, the other extended attributes, and the mode and the owner of the folder `/`.
- A file of the list takes the place of one in `rootfs` with the same path. It belongs to root, as each file of the list.
- systemd enables a unit with a symbolic link, and `files` cannot make one. Enable the unit in the `Dockerfile`, or list a
  drop-in file, such as `/etc/systemd/system/multi-user.target.d/server.conf` with the lines `[Unit]` and
  `Wants=server.service`.
- castor leaves out what `rootfs` has in `/dev`, `/proc` and `/sys`, because Linux fills these folders.
- The order of the entries in the tar file does not change the digest. For two entries with one path, the last one counts.
- The same `Dockerfile` can give other packages on another day. Keep the tar file when you need the same image again.

## What the image has

- The image has only what is in `rootfs` and in `files`. A program that needs a shared library or a certificate needs its
  file there too. castor does not look for missing shared libraries.
- `files` cannot make a symbolic link. Without a `rootfs`, list a file under each path that the program opens.
- In `files`, an executable file gets the mode `0755`, and any other file `0644`. All of them belong to root. castor leaves
  out the time and the owner of each file.
- The program runs as root, in the folder `/`. The image sets no user and no environment variables. Set them where you
  run the container.

With the same version of castor, the same declaration and the same files give the same digest on each computer. The layer
is not compressed, and a tool that compresses it changes the digest.

## What castor refuses

- An `entrypoint` that cannot run: a file that is missing or not executable, or that is no Linux program for the
  architecture. To run a script, name its interpreter first, and put the interpreter in the list.
- A path on this computer that is outside the folder of the file that you give to castor. No part of the path can be
  `.`, `..` or a symbolic link.
- A file of 8 GiB or more.
- A `rootfs` that is compressed, that has more than 100,000 entries, or whose paths have more than 16 MiB together.
- An entry of `rootfs` that castor cannot keep: a device or a pipe outside `/dev`, `/proc` and `/sys`, a sparse file, a file
  with capabilities or an access control list, or an owner with a number above 2,097,151.
- An entry of `rootfs` whose name starts with `.wh.`, because that name removes a file from an image.
- A file of the list below a symbolic link of `rootfs`. When `/lib` is a link to `usr/lib`, write `/usr/lib/…`.
- A build when the folder of the image, such as `out/server`, has files and no image layout, or has a layout that another
  tool such as skopeo wrote. Other files in `out` do not matter.

`castor build` also fails when the file declares no image.

## Build again

`castor build` replaces the image in `out/server`. It does not delete the blobs of earlier builds in
`out/server/blobs/sha256`. To free the space, delete `out/server` and build again.
