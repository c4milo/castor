# A server with systemd and chronyd, and the settings of this server. Its root file system comes from a Dockerfile, and
# docs/images.md has the command that makes it.

system = oci_image(
    name         = "host",
    rootfs       = "build/root.tar",
    files        = {
        "/etc/systemd/network/10-dhcp.network": "host/10-dhcp.network",
        "/etc/chrony/sources.d/our.sources":    "host/our.sources",
        "/etc/resolv.conf":                     "host/resolv.conf",
    },
    architecture = "amd64",
    entrypoint   = ["/usr/lib/systemd/systemd"],
)
iso_image(
    name        = "host",
    images      = [system],
    kernels     = {"amd64": "build/vmlinuz"},
    cmdline     = "console=ttyS0 panic=10",
    certificate = "secure_boot.pem",
)
