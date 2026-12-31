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
| `files` | A dict from the path of each file in the image to its path on this computer, which starts at the folder of the file that you give to castor |
| `architecture` | `"amd64"` or `"arm64"` |
| `entrypoint` | The program, by its path in the image, and its arguments |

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

The computer needs the architecture of the image, or an emulator for it. castor does not push an image to a registry yet.

To install an image on a computer that has no operating system, make an [ISO image](iso_images.md) from it. For
a virtual machine or an AMI, make a [disk image](disk_images.md).

## What the image has

- The image has only the files in the list. There is no base image, so a program that needs a shared library or a
  certificate needs its file in the list too. castor does not look for missing shared libraries.
- The image has no symbolic links, so list a file under each path that the program opens.
- An executable file gets the mode `0755`, and any other file `0644`. All of them belong to root. castor leaves out the
  time and the owner of each file.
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
- A build when the folder of the image, such as `out/server`, has files and no image layout, or has a layout that another
  tool such as skopeo wrote. Other files in `out` do not matter.

`castor build` also fails when the file declares no image.

## Build again

`castor build` replaces the image in `out/server`. It does not delete the blobs of earlier builds in
`out/server/blobs/sha256`. To free the space, delete `out/server` and build again.
