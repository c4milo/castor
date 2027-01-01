# Redfish

A server has a small second computer, its baseboard management controller (BMC). The BMC has its own network address, and
works also when the server is off or has no operating system. With castor, you can give a server an ISO image through its
BMC, and restart the server so that it starts from that image. So you can install a server without a person at its console.
This page calls the server the host. Virtual media is an image that the BMC shows to the host as a CD drive.

[Redfish](https://www.dmtf.org/standards/redfish) is the HTTP interface of most BMCs.

> [!WARNING]
> castor cannot connect with HTTPS yet, so it cannot reach a real BMC. Today it works only with an emulator on your
> computer, and [no public emulator that we tested](#what-we-tested) starts a host from the image. castor checks and shows a
> file with `https` URLs. It refuses to apply it, and to run an action.

## Before you start

- Check that your BMC has virtual media. Some vendors sell it as a license.
- Make an account at the BMC that can change virtual media, change the boot device and restart the host.
- Make the ISO image. castor can [build one](iso_images.md), which needs a host with UEFI.
- Put the image on a web server that the BMC can reach. A BMC often has a network of its own. castor does not serve the image.

The URL of the image has no password, so each computer that can reach the web server can download it. Put no secret in the
image. The BMC reads the image over the network while the host runs from it, so keep the web server on until the host no
longer uses the image. Give each version of the image its own URL, because castor compares only the URLs.

## Declare the image of a host

[examples/boot_hosts.star](../examples/boot_hosts.star) declares two hosts. This file, `rack.star`, has one:

```python
project(name = "rack-1")
bmc = redfish.service(
    name     = "bmc-1",
    url      = "https://192.0.2.11",
    username = "castor",
    password = encrypted_secret(file = "secrets.json", names = ["bmc", "web-1"]),
)
host = redfish.computer_system(
    name          = "web-1",
    service       = bmc,
    serial_number = "EXAMPLE0001",
)
redfish.virtual_media(
    system = host,
    image  = "https://images.example.com/2026-12-31/web-1.iso",
)
```

Write the password into the [encrypted file](secrets.md), in the folder of `rack.star`. The first command makes
your private key, and changes nothing when you have one. Each person who runs castor for these hosts must be a
[reader of the file](secrets.md#share-a-file-with-your-team):

```sh
castor secrets keygen ana
castor secrets set secrets.json bmc web-1
```

castor cannot connect to the `https` URL of this BMC today. To try the commands below, start an emulator. Use its URL, such as
`http://127.0.0.1:8000`, and the `uuid` or the `serial_number` that it gives.

> [!CAUTION]
> `castor apply` and `castor run` send the password to the `url` in the file, also with `--dry-run`. Read a file from another
> person before you run one of them with your key.

## Attach the image

`castor apply` puts the image into the virtual CD drive of each host. It never restarts a host:

```console
$ castor apply --dry-run rack.star
Redfish

 ~ redfish.virtual_media web-1  rack.star:13
     image  "https://images.example.com/old.iso" → "https://images.example.com/2026-12-31/web-1.iso"

= 2 the same, ~ 1 to change
$ castor apply rack.star
web-1: replaced https://images.example.com/old.iso with https://images.example.com/2026-12-31/web-1.iso
1 changed, 0 the same. castor restarted no host
```

> [!CAUTION]
> The image stays in the drive after `castor apply`. When the boot order of a host has the CD drive before the disk, the
> host starts from the image at its next restart, for any reason. An image that installs a system can then erase the disks.
> Before you run `castor apply`, put the disk before the CD drive in the boot order of the firmware.
>
> castor also ejects another image that is in the drive. A host that runs or installs from that image then fails. Make sure
> that no host does so.

- castor reads every host first. When one BMC does not answer in 2 minutes, or has another host than the file says, castor
  changes nothing.
- `--dry-run` changes nothing. It shows the URL of the image in the drive, and then the one in the file. For an empty drive,
  it shows the `redfish.virtual_media` as new. castor hides the URL of an old image when it can have a password.
- castor changes the hosts one after the other. Each one can take more than a minute.
- castor stops at the first change that fails. The drive of that host can then be empty. Run the command again to continue.
- When you delete a `redfish.virtual_media` from the file, castor does not eject its image. castor has no command for that.
  Eject it in the web interface of the BMC.
- `castor apply` changes only resources of Redfish. It refuses a file that also declares other ones, such as an `aws.vpc`, or
  that reads some of AWS. With `--dry-run`, it compares all of them.

## Start a host from the image

> [!CAUTION]
> This command restarts the host at once, and castor does not ask you again. An image that installs a system can erase the
> disks of the host.

```console
$ castor run rack.star web-1 boot_iso
web-1: the BMC accepted the restart (GracefulRestart). The next boot starts from https://images.example.com/2026-12-31/web-1.iso
A BMC cannot say which system started, so look at the console of the host
```

`web-1` is the `name` of the `redfish.computer_system`. The command restarts one host. For several hosts, run it once for
each. Before the restart, castor checks these things, and stops when one is wrong:

1. The BMC has a host with the `serial_number` and the `uuid` of the file.
2. The image in the drive is the one in the file. If not, run `castor apply` first.
3. The BMC accepts the CD drive for the next boot alone. Some BMCs and emulators use it for every boot. An image that
   installs a system would then do so at each restart.

A host that is off starts. For a host that is on, castor asks the BMC for `GracefulRestart`, in which the operating system
stops its programs first. How well that works depends on the BMC and the operating system. `--force` asks for `ForceRestart`,
which restarts the host without stopping its operating system. **Data that the host has not written to its disks is lost.**
Use it only for a host whose operating system does not answer.

When the restart fails, castor restores the old boot device. If the BMC refuses that too, the message says so. Then turn off
the one-time boot in the web interface of the BMC before anybody restarts the host. Do the same after you stop
`castor run` before it ends, because castor cannot restore anything then. When the answer to the restart is lost, castor does
not know whether the host restarts, and says so.

## Arguments

### `redfish.service`

The BMC, and how castor logs in to it.

| Argument | Default | Meaning |
| --- | --- | --- |
| `name` | | What the files and the messages call the BMC. The BMC does not know it |
| `url` | | `https`, a host and an optional port. castor accepts `http` only for `localhost`, `127.0.0.1` and `[::1]` |
| `username` | | The account at the BMC. It must be able to change virtual media, change the boot device and restart the host |
| `password` | | The result of [`encrypted_secret`](secrets.md). A plain text is a mistake |
| `certificate` | None | The path of a PEM file, from the folder of the file that you give to castor. It has the certificate of the BMC, or of the authority that signed it. Without it, castor will trust the authorities of your computer. It has no effect yet |
| `allow_classical_key_exchange` | False | Allows a TLS 1.3 key exchange that a quantum computer could break, for this BMC. It has no effect yet |

castor has no HTTPS yet, so it does not check that the file of `certificate` exists. When castor has HTTPS, it will work like
this. castor will use TLS 1.3 with a post-quantum key exchange, so that nobody can record a password today and decrypt it
later. Many BMCs do not have it. `allow_classical_key_exchange` will make an exception for one BMC. castor will refuse a BMC
that has only TLS 1.2, also with the exception. The certificate of a BMC has an RSA or an ECDSA key, so the proof of who the
BMC is will not resist a quantum computer.

castor makes a session at the BMC, and deletes it at the end. A BMC without sessions gets the password with each request.

### `redfish.computer_system`

A host that the BMC controls.

| Argument | Default | Meaning |
| --- | --- | --- |
| `name` | | What the files, the messages and `castor run` call the host |
| `service` | | The `redfish.service` of its BMC |
| `serial_number` | None | The `SerialNumber` that the BMC gives for the host. castor ignores the case |
| `uuid` | None | The `UUID` that the BMC gives for the host |

A host needs `serial_number`, `uuid` or both. castor compares them before each change, so that a wrong address does not
change another host. castor ignores the case of both. The web interface of most BMCs shows them on the page about the system.

On a Dell server, do not write the service tag. Redfish gives the service tag as `SKU`, which castor does not compare, and
`SerialNumber` is another number. Use `uuid`, or the `SerialNumber` that the BMC gives.

Some BMCs have the virtual CD drive at their manager. When such a manager controls several hosts, castor cannot know which
host gets the image, and refuses.

### `redfish.virtual_media`

The ISO image in the first virtual CD drive of a host. A host can have one.

| Argument | Default | Meaning |
| --- | --- | --- |
| `system` | | The `redfish.computer_system` |
| `image` | | The URL of the image, with `http`, `https` or `nfs`. It cannot have a password, a query or a fragment, because castor and the BMC show it |

A BMC can refuse a scheme. OpenBMC, for example, takes neither `http` nor `nfs`.

## What we tested

| BMC | Result |
| --- | --- |
| The BMC in memory of castor's own tests | All commands |
| [sushy-tools](https://docs.openstack.org/sushy-tools/latest/) with its fake driver | `castor apply`, also with `--dry-run`. castor refuses `boot_iso`, because the emulator would start from the image at every boot |
| [Redfish Interface Emulator](https://github.com/DMTF/Redfish-Interface-Emulator) of DMTF | `castor apply --dry-run`. The emulator accepts neither a new image from castor nor a new boot device |

We tested no real BMC. castor's rules for real ones come from the Redfish schemas, the documents of the vendors and the
source of [sushy](https://opendev.org/openstack/sushy).
