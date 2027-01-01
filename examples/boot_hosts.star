# The ISO image that each host of a rack boots from. The BMC of a host attaches it as a virtual CD. An image that installs a
# system can erase the disks of a host.

project(name = "rack-1")

IMAGES = "https://images.example.com/2026-12-31/"

# The serial number is that of the host, and not of its BMC. castor changes nothing when the BMC reports a different one.
HOSTS = {
    "web-1": ("https://192.0.2.11", "EXAMPLE0001"),
    "web-2": ("https://192.0.2.12", "EXAMPLE0002"),
}

def host(name: str, url: str, serial_number: str) -> ComputerSystem:
    # The encrypted values are only an example, and your key cannot decrypt them. For your own hosts, delete
    # boot_hosts_secrets.json, and run this in its folder for each host: castor secrets set boot_hosts_secrets.json bmc web-1
    bmc = redfish.service(
        name        = name,
        url         = url,
        username    = "castor",
        password    = encrypted_secret(
            file  = "boot_hosts_secrets.json",
            names = ["bmc", name],
        ),
        # Save the certificate of each BMC there, such as certificates/web-1.pem. castor sends the password only to a BMC that has
        # the key of its certificate.
        certificate = "certificates/%s.pem" % name,
    )
    return redfish.computer_system(
        name          = name,
        service       = bmc,
        serial_number = serial_number,
    )

[
    redfish.virtual_media(
        system = host(name, url, serial_number),
        image  = "%s%s.iso" % (IMAGES, name),
    )
    for name, (url, serial_number) in HOSTS.items()
]
