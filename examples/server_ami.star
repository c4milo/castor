# The AMI of a web server, in a file of its own. castor apply makes it in an emulator of AWS. Another file can start
# instances from its ID, with image_id. The AMI has one program and a Linux kernel, and no distribution.

project(name = "server-ami")

production = aws.account(name = "production", id = "222222222222")
virginia = aws.region(account = production, name = "us-east-1")

system = oci_image(
    name         = "web",
    files        = {"/usr/bin/server": "build/server-arm64"},
    architecture = "arm64",
    entrypoint   = ["/usr/bin/server"],
)
# The firmware starts only a disk with the signature of this certificate. castor apply needs its private key, with
# --secure-boot-key. uefi_data.bin has the keys of the firmware, and docs/disk_images.md says how to make it.
disk = disk_image(
    name        = "web",
    image       = system,
    kernel      = linux_kernel(),
    cmdline     = "console=ttyS0 panic=10 ip=dhcp",
    certificate = "secure_boot.pem",
)
snapshot = aws.ebs_snapshot(name = "web", region = virginia, disk_image = disk)
aws.image(name = "web", snapshot = snapshot, uefi_data = "uefi_data.bin")
