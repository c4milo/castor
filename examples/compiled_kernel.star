# An ISO image for a VPN gateway. castor compiles its Linux kernel in a container, with WireGuard in it. The computer gets its
# address from DHCP before the program starts.

KERNEL = linux_kernel(
    config = {
        "CONFIG_WIREGUARD": "y",
        # The program does not use XFS.
        "CONFIG_XFS_FS":    "n",
    },
)

gateway = oci_image(
    name         = "vpn-gateway",
    files        = {
        "/usr/bin/gateway":  "build/gateway",
        "/etc/gateway.toml": "gateway.toml",
    },
    architecture = "amd64",
    entrypoint   = ["/usr/bin/gateway", "--config", "/etc/gateway.toml"],
)

iso_image(
    name        = "vpn-gateway",
    images      = [gateway],
    kernels     = {"amd64": KERNEL},
    cmdline     = "console=ttyS0 panic=10 ip=dhcp",
    certificate = "secure_boot.pem",
)
