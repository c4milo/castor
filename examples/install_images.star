# An ISO image for each machine of a rack, with the configuration of that machine. Each one starts on amd64 and on arm64.

MACHINES = {
    "web1": "10.0.1.11",
    "web2": "10.0.1.12",
}

def system(machine: str, architecture: str) -> OciImage:
    return oci_image(
        name         = "%s-%s" % (machine, architecture),
        files        = {
            "/usr/bin/server":  "build/server-" + architecture,
            "/etc/server.toml": "machines/%s.toml" % machine,
        },
        architecture = architecture,
        entrypoint   = ["/usr/bin/server", "--config", "/etc/server.toml"],
    )

def install_image(machine: str, address: str) -> IsoImage:
    # Linux sets the address before it starts the server. For that, the kernel itself needs CONFIG_IP_PNP and the driver of
    # the network card. Linux uses the console that the machine has: ttyS0 or ttyAMA0.
    return iso_image(
        name        = machine,
        images      = [system(machine, "amd64"), system(machine, "arm64")],
        kernels     = {"amd64": "build/vmlinuz-amd64", "arm64": "build/vmlinuz-arm64"},
        cmdline     = "console=ttyS0 console=ttyAMA0 panic=10 ip=%s::10.0.1.1:255.255.255.0::eth0:off"
            % address,
        certificate = "secure_boot.pem",
        # Each machine also has larger disks, for its data.
        install_on  = "smallest_disk",
    )

[install_image(machine, address) for machine, address in MACHINES.items()]
