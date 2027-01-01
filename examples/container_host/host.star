# The system of a server that runs containers.

FILES = {
    "/etc/chrony/sources.d/host.sources":                "container_host/host.sources",
    "/etc/containerd/config.toml":                       "container_host/containerd.toml",
    "/etc/resolv.conf":                                  "container_host/resolv.conf",
    "/etc/systemd/network/10-dhcp.network":              "container_host/10-dhcp.network",
    "/etc/systemd/system/agent.service":                 "container_host/agent.service",
    "/etc/systemd/system/containerd.service.d/srv.conf": "container_host/containerd.conf",
    "/etc/systemd/system/multi-user.target.d/host.conf": "container_host/multi-user.conf",
    "/etc/systemd/system/prepare-disks.service":         "container_host/prepare-disks.service",
    "/etc/systemd/system/srv.mount":                     "container_host/srv.mount",
    "/usr/bin/agent":                                    "build/agent",
    "/usr/libexec/prepare-disks":                        "container_host/prepare-disks",
}

def container_host(
    name: str,
    architecture: str,
    raid_level: str,
    data_disks: int,
    files: dict[str, str] = {},
    cmdline: str = "console=ttyS0 panic=10",
) -> DiskImage:
    # The level decides what a failed disk does to the data, so it has no default.
    if raid_level not in ["raid0", "raid1", "none"]:
        fail("raid_level must be raid0, raid1 or none, and not " + raid_level)
    if data_disks < 1 or (data_disks == 1) != (raid_level == "none"):
        fail("raid0 and raid1 need two data disks or more, and none needs exactly one")
    system = oci_image(
        name         = name,
        rootfs       = "build/root.tar",
        files        = FILES | files,
        architecture = architecture,
        entrypoint   = ["/usr/lib/systemd/systemd"],
    )
    # prepare-disks reads the options that start with host.
    settings = "systemd.hostname=%s host.raid_level=%s host.data_disks=%d" % (
        name,
        raid_level,
        data_disks,
    )
    return disk_image(
        name    = name,
        image   = system,
        kernel  = linux_kernel(),
        cmdline = "%s systemd.machine_id=firmware %s" % (cmdline, settings),
    )
