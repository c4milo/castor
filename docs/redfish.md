# Redfish

A server has a small second computer, its baseboard management controller (BMC). The BMC has its own network address, and
works also when the server is off or has no operating system. With castor, you can give a server an ISO image through its
BMC, and restart the server so that it starts from that image. So you can install a server without a person at its console.
This page calls the server the host. Virtual media is an image that the BMC shows to the host as a CD drive.

[Redfish](https://www.dmtf.org/standards/redfish) is the HTTP interface of most BMCs.

> [!WARNING]
> We tested this only with emulators, and [no public emulator that we tested](#what-we-tested) starts a host from the image.
> Try castor first with a host that has no data.

## Before you start

- Check that your BMC has virtual media. Some vendors sell it as a license.
- Make an account at the BMC that can change virtual media, change the boot device and restart the host.
- Check that the BMC has TLS 1.3, because castor refuses [a BMC with only TLS 1.2](#the-connection-to-the-bmc). This
  command prints `Cipher is (NONE)` for a BMC without TLS 1.3:
  `openssl s_client -connect 192.0.2.11:443 -tls1_3 < /dev/null`
- Make the ISO image. castor can [build one](iso_images.md), which needs a host with UEFI.
- Put the image on a web server that the BMC can reach. A BMC often has a network of its own. castor does not serve the
  image, but a [bucket of S3](aws.md#iso-images-in-a-bucket) can.

The URL of the image has no password, so each computer that can reach the web server can download it. Put no secret in the
image. The BMC reads the image over the network while the host runs from it, so keep the web server on until the host no
longer uses the image. Give each version of the image its own URL, because castor compares only the URLs.

## Declare the image of a host

[examples/boot_hosts.star](../examples/boot_hosts.star) declares two hosts. This file, `rack.star`, has one:

```python
project(name = "rack-1")
bmc = redfish.service(
    name        = "bmc-1",
    url         = "https://192.0.2.11",
    username    = "castor",
    password    = encrypted_secret(file = "secrets.json", names = ["bmc", "web-1"]),
    certificate = "certificates/web-1.pem",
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

Save the certificate of the BMC in `certificates/web-1.pem`. Many BMCs let you download it in their web interface. You can also
ask the BMC for it. Run these commands in the folder of `rack.star`:

```sh
mkdir -p certificates
openssl s_client -connect 192.0.2.11:443 < /dev/null | openssl x509 > certificates/web-1.pem
openssl x509 -in certificates/web-1.pem -noout -fingerprint -sha256
```

`openssl s_client` takes the certificate of any computer that answers. So compare the fingerprint that the last command prints
with the one that the web interface or the console of the BMC shows. A `verify error` is normal for a certificate that the BMC
made for itself. Commit the file with `rack.star`. It has no secret.

> [!CAUTION]
> `castor apply` and `castor run` send the password to the `url` in the file, also with `--dry-run`. Read a file from another
> person before you run one of them with your key.

## Attach the image

`castor apply` puts the image into the virtual CD drive of each host. It never restarts a host:

```console
$ castor apply --dry-run rack.star
Redfish

 ~ redfish.virtual_media web-1  rack.star:14
     image  "https://images.example.com/old.iso" → "https://images.example.com/2026-12-31/web-1.iso"

= 2 unchanged, ~ 1 to change
$ castor apply rack.star
web-1: replaced https://images.example.com/old.iso with https://images.example.com/2026-12-31/web-1.iso
1 changed, 0 unchanged. castor restarted no host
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
- `castor apply` changes the resources of one provider in each run. It refuses a file that has resources of Redfish and also
  an account of AWS or resources of another provider. Put the resources of Redfish into a file of their own. With
  `--dry-run`, castor compares all of them.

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
| `url` | | `https`, an IP address and an optional port. An IPv6 address needs brackets, such as `https://[2001:db8::11]`. castor cannot look up the name of a BMC yet, so it checks and shows a file with one, and refuses to connect. It accepts `http` only for `localhost`, `127.0.0.1` and `[::1]` |
| `username` | | The account at the BMC. It must be able to change virtual media, change the boot device and restart the host |
| `password` | | The result of [`encrypted_secret`](secrets.md). A plain text is a mistake |
| `certificate` | None | The path of a PEM file with the certificate of the BMC itself, from the folder of the file that you give to castor. castor needs it for each `https` URL. The file can have 4 certificates, for example the old one and the new one while you replace it |
| `allow_classical_key_exchange` | False | Lets this BMC use [a key exchange that a quantum computer could break](#the-connection-to-the-bmc) |

#### The connection to the BMC

castor sends the password only after the BMC has proved that it has the private key of `certificate`. castor does not compare
the name, the address or the dates in the certificate. So a certificate that the BMC made for itself can work. The certificate of
the authority that signed the one of the BMC does not work, because castor cannot compare an IP address with a certificate yet.

The certificate must have version 3, a positive serial number, and a signature with SHA-256 or SHA-384. Its key must be RSA with
2048 to 4096 bits, P-256 or P-384. castor refuses another certificate when it connects, and not when it reads the file.

When the BMC gets a new key, castor refuses the BMC until you replace the file. Some BMCs make a new key after a factory reset,
a change of their host name or an update of their firmware. Save the certificate again after one of them.

castor uses TLS 1.3 with the post-quantum key exchange X25519MLKEM768. Otherwise somebody could record the connection today,
and read the password later with a quantum computer. Few BMCs have this key exchange today. Update the firmware of the BMC
first. If that does not help, and the BMC has TLS 1.3, `allow_classical_key_exchange = True` also lets it use X25519 or P-256.
`castor apply` and `castor run` then name the BMC in their output:

```console
$ castor apply rack.star
bmc-1: allow_classical_key_exchange lets this BMC use a key exchange that a quantum computer could break
0 changed, 1 unchanged. castor restarted no host
```

castor refuses a BMC that has only TLS 1.2, also with this argument. The certificate of a BMC has an RSA or an ECDSA key. So
the proof of who the BMC is does not resist a quantum computer.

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
| [sushy-tools](https://docs.openstack.org/sushy-tools/latest/) with its fake driver, over HTTP, and over HTTPS after we turned on TLS 1.3 in it | `castor apply`, also with `--dry-run`. castor refuses `boot_iso`, because the emulator would start from the image at every boot |
| [Redfish Interface Emulator](https://github.com/DMTF/Redfish-Interface-Emulator) of DMTF | `castor apply --dry-run`. The emulator accepts neither a new image from castor nor a new boot device |

We tested no real BMC. castor's rules for real ones come from the Redfish schemas, the documents of the vendors and the
source of [sushy](https://opendev.org/openstack/sushy).
