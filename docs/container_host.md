# A host for containers

[examples/container_host.star](../examples/container_host.star) declares two servers that only run containers. Each one has a
small system, with systemd, chronyd and containerd, on a kernel that castor compiles. All other programs run in containers, so
the system changes rarely. The data of the containers is on other disks than the system. Another container runtime can
[take the place of containerd](#use-another-container-runtime).

castor has no function for such a host. The example is Starlark and some files of a Linux system. Copy them, and change what
you need.

## Before you start

You need:

- [Docker](https://docs.docker.com/get-started/get-docker/) with Buildx, to make the root file system and to compile the kernel.
- The agent: a program of your own that starts the containers. The next section says what it must do.
- A virtual machine with UEFI and 2.5 GB of memory, which starts from the disk image. Add one or more blank disks for the data.

## Build the disk

Copy `container_host.star` and the folder `container_host` from `examples/`, and go to the folder that has both. Then:

1. Make the root file system. For an arm64 host, write `linux/arm64`, and change `architecture` in
   `container_host.star`. When its console is `ttyAMA0`, as in QEMU, also add the argument `cmdline = "console=ttyAMA0 panic=10"`:

   ```sh
   docker build --platform linux/amd64 --output type=tar,dest=build/root.tar container_host
   ```

2. Put the agent into `build/agent`, and make it executable. systemd starts it as root, and starts it again when it ends. It can
   use `ctr`, the command of containerd, or the API at `/run/containerd/containerd.sock`. It must start the containers again after
   each restart of the host, because containerd does not.

3. Build the disks. The first build compiles the kernel, which can take more than half an hour:

   ```console
   $ castor build container_host.star out
   sha256:<digest of the OCI image>  out/cache
   sha256:<digest of the OCI image>  out/database
   sha256:<digest of the file>  out/cache.img
   sha256:<digest of the file>  out/database.img
   ```

Start a virtual machine from `out/cache.img`, with three blank disks, or from `out/database.img`, with two. The console then shows
`prepare-disks: made a file system on /dev/md127`. [Disk images and AMIs](disk_images.md) explains how to make an AMI with the file.

For a server, declare an [ISO image](iso_images.md) with the same OCI image and the same command line in `host.star`. Give
the ISO image `install_on`, because the server also has data disks. [The disk](iso_images.md#the-disk) explains how to choose the system disk.

`docker build` takes the newest packages of Debian each time, so another `root.tar` can give another disk. Keep the file when you
need the same disk again.

## Choose the RAID level

`raid_level` has no default, because it decides what happens to the data when a disk fails:

| `raid_level` | `data_disks` | Space | When one disk fails |
| --- | --- | --- | --- |
| `raid0` | 2 or more | All disks together | All data is lost |
| `raid1` | 2 or more | The smallest disk | The data stays, and the host works with the other disks |
| `none` | 1 | The disk | All data is lost |

With `raid1`, let the agent watch `/sys/block/md127/md/degraded`. It is not 0 when a disk failed. Without this, nobody sees the
failure until the last disk fails too.

The kernel of castor has no other level. To use RAID 10 or RAID 5, add its option to `linux_kernel(config = ...)` in `host.star`, and
change the levels in `host.star` and `prepare-disks`.

## Use another container runtime

The argument `runtime` of `container_host` is a dict with the files of the runtime, as `files` of [`oci_image`](images.md). The host
itself has no file of containerd: [containerd.star](../examples/container_host/containerd.star) has them all. For a runtime of your
own, write the files next to `container_host.star`:

1. Make a root file system without containerd. `RUNTIME_PACKAGES` has the packages of Debian that your runtime needs. It can be
   empty:

   ```sh
   docker build --platform linux/amd64 --build-arg RUNTIME_PACKAGES=runc --output type=tar,dest=build/runtime_root.tar container_host
   ```

2. Put your runtime into `build/runtime`, and make it executable. Its shared libraries must be in the root file system.
3. Write `runtime.service`. With `RequiresMountsFor=/srv`, systemd starts it only when the data disks work:

   ```ini
   [Unit]
   RequiresMountsFor=/srv
   Wants=network-online.target
   After=network-online.target

   [Service]
   ExecStart=/usr/bin/runtime --data /srv/runtime
   Restart=always
   RestartSec=2
   Delegate=yes
   ```

   When systemd restarts the service, it also stops the processes in the cgroup of the service. With `KillMode=process`, it stops
   only the runtime, and the containers go on.

4. Write `runtime.conf`, which starts the service with the system:

   ```ini
   [Unit]
   Wants=runtime.service
   ```

5. Replace the call for the host:

   ```python
   RUNTIME = {
       "/etc/systemd/system/multi-user.target.d/runtime.conf": "runtime.conf",
       "/etc/systemd/system/runtime.service":                  "runtime.service",
       "/usr/bin/runtime":                                     "build/runtime",
   }
   container_host(
       "cache",
       architecture = "amd64",
       raid_level   = "raid0",
       data_disks   = 3,
       runtime      = RUNTIME,
       rootfs       = "build/runtime_root.tar",
   )
   ```

The agent of the example is a part of `CONTAINERD`, so this host has none. Your runtime, or one more service, must then do its other
work: report when the data disks fail, and watch the disks of `raid1`. To report failed disks, that service must start without
`RequiresMountsFor=/srv`.

## What happens at the start

This is the start of a host with containerd:

1. `prepare-disks` waits up to 30 seconds for the data disks. It ignores removable disks, disks that are read-only, and each disk with
   an EFI system partition, such as the one with the system.
2. When all disks are blank, it joins them with `mdadm`, and makes an XFS file system with the label `data`. When the disks have the
   array already, it starts the array and keeps the file system.
3. systemd mounts the file system at `/srv`, and starts containerd, which keeps its images and containers in `/srv/containerd`.
4. systemd starts the agent.

A disk is blank when it has no file system, no partition table and no RAID signature, and only zeros in its first and its last
MiB. The script does not read the rest of the disk.

> [!CAUTION]
> `prepare-disks` does not ask before it makes a file system on a blank disk. With `none`, a host that starts with a new disk in
> place of the old one starts without data.

The script stops, and writes nothing to the disks, when:

- there are more data disks than `data_disks`
- there is no array yet, and a disk is missing, has other data or cannot be read
- a disk belongs to an array with another name than `data`, or two disks belong to different arrays
- the array has another level than `raid_level`
- a disk of a `raid0` array is missing

The console and the journal then have a line that starts with `prepare-disks:`, with the reason. containerd does not start,
because it would fill the memory. The agent starts, so that it can report the problem.

When a `raid1` array exists, the host starts with the disks that work and have the newest data, and the script names the other
ones. Each host of this example calls its array `data`, so a host also accepts the array of another one.

To use a disk that has other data, erase it first on another Linux, where `lsblk` shows its name. **The next command deletes all data
on the disk**:

```sh
sudo blkdiscard -f -z /dev/nvme1n1
```

### Replace a disk of raid1

Nobody can log in to the host, so the agent must run the commands. Take the failed disk out before you put in the new one, because
the host refuses more disks than `data_disks`. The host does not add a new disk to the array. Linux sometimes adds a disk
again that was away. When `/proc/mdstat` does not show the disk, add it with this command:

```sh
mdadm /dev/md127 --add /dev/nvme2n1
```

`/proc/mdstat` has the name of the array, and shows when the copy is complete.

## The files

| File | What it does |
| --- | --- |
| `host.star` | The function `container_host`, which declares the OCI image and the disk image |
| `Dockerfile` | Makes the root file system from packages of Debian |
| `prepare-disks`, `prepare-disks.service` | Join the disks and make the file system |
| `srv.mount` | Mounts the data at `/srv` |
| `containerd.star` | The dict `CONTAINERD`, with the next five files |
| `containerd.toml`, `containerd.conf` | Put the data of containerd on `/srv`, and start containerd only with that mount |
| `agent.service`, `multi-user.conf` | Start the agent |
| `build/agent` | Your agent, at `/usr/bin/agent` |
| `10-dhcp.network`, `resolv.conf` | Get the address and the DNS servers from DHCP |
| `host.sources` | The NTP servers of chronyd. The `Dockerfile` removes those of Debian |

The argument `files` of `container_host` adds files for one host, or replaces one of these. For example, use it for the NTP
servers of your own network:

```python
files = {"/etc/chrony/sources.d/host.sources": "our.sources"}
```

## What to know before you use it

- **Memory.** All files of the system are in memory, which takes about 350 MB. What the system writes outside `/srv` is gone
  after a restart, also the journal. Let the agent send the logs to another computer.
- **The name.** The host gets the `name` of its declaration as its host name.
- **Updates.** Build a new disk image, and replace the system disk. The data disks stay. The agent can update the containers
  without a new image.
- **Secrets.** Put no secret in the image. Let the agent get them when it runs.
- **A login.** The host has no SSH server, and nobody can log in with a password.
- **Networks of containers.** The kernel has bridges, `veth` and nftables. It has no `CONFIG_NFT_COMPAT`, so rules of
  `iptables-nft` that use the extensions of `iptables` do not work. The system has no `nft` and no CNI plugins. Let the containers
  use the network of the host, as `ctr run --net-host` does, or add these tools to the `Dockerfile`.

`test/host_test.sh` starts these hosts in virtual machines. It checks that the data stays after a restart and when a `raid1`
disk fails, and that a disk with other data does not change.
