# User data for cloud-init

Most Linux images have cloud-init, a program that sets up an instance when it starts for the first time. It reads its
settings from the user data of the instance, a text in YAML. A mistake in this text does not stop the instance.
cloud-init writes a warning to a log, skips the setting, and the instance starts without a user or a file that it needs.

`cloud_config` writes this text from arguments that castor checks before any call to a provider:

```python
setup = cloud_config(
    hostname    = "web-1",
    packages    = ["nginx"],
    users       = ["default", cloud_init.User(name = "ana", ssh_authorized_keys = ["ssh-ed25519 AAAA... ana"])],
    write_files = [cloud_init.WriteFile(path = "/etc/motd", content = "Welcome\n", permissions = "0644")],
    runcmd      = [["systemctl", "enable", "--now", "nginx"]],
)
```

The result is a string for `user_data` of `aws_instance` or `aws_launch_template`. It has the line `#cloud-config`, and
then one line of JSON, which cloud-init reads because each JSON text is also YAML.

[examples/web_servers.star](../examples/web_servers.star) sets up two web servers with one function.

`castor show` prints this text in full. `user_data = mask(cloud_config(...))`
[keeps it out of the output](functions.md#keep-a-value-out-of-the-output). An argument of `cloud_config` cannot be a masked
value.

You can still write `user_data` by hand, as in [examples/network_interface.star](../examples/network_interface.star).
castor then checks only its size and its first line.

## Arguments and types

The arguments are the keys that [cloud-init 26.2
documents](https://docs.cloud-init.io/en/latest/reference/modules.html). An argument that takes several settings has a
type in the module `cloud_init`, such as `cloud_init.User`. [The types of cloud_config](cloud_init_types.md) lists all
of them. A function of yours can use the same names in its annotations:

```python
def admin(name: str, key: str) -> cloud_init.User:
    return cloud_init.User(name = name, sudo = "ALL=(ALL) NOPASSWD:ALL", ssh_authorized_keys = [key])
```

- A name in Starlark cannot have a hyphen or a slash, so write an underscore: `launch-index` is `launch_index`, and
  `grub-pc/install_devices` is `grub_pc_install_devices`.
- `None` is the same as no argument.
- A misspelled name or a value of the wrong type is an error, with its position in the file.

## What castor refuses

- **Secrets.** Each person who may describe the instance, and each program on the instance, can read user data. So
  castor refuses passwords, tokens and private keys, such as `password`, `chpasswd`, and `token` of
  `cloud_init.UbuntuPro`. The message says what to do in their place. For example, a command in `runcmd` can get the
  value from a secret store.
- **Deprecated keys.** The message names the new key, such as `package_update` for `apt_update`.
- **Mistakes that cloud-init accepts and then handles badly.** For example, `path` in `write_files` must start with `/`,
  `permissions` must be octal, and text with the encoding `b64` must be base64.

[The list of refused arguments](cloud_init_types.md#arguments-that-castor-refuses) has each one with its reason. castor
also refuses secrets inside these values:

- `registration_key` in `client` of `cloud_init.Landscape`, and `private-cert` in `conf` of `cloud_init.Mcollective`
- `password` and `proxy_password` of a repository in `yum_repos`
- `PrivateKey` and `PresharedKey` in `content` of `cloud_init.WireguardInterface`
- a private key in `validation_cert` of `cloud_init.Chef`

## What castor cannot check

- **Secrets inside other text.** castor does not find a password in a command, in the content of a file, in a URL, in
  `debconf_selections`, in `preseed` of `cloud_init.Lxd`, in the headers of `cloud_init.WriteFileSource`, or in a dict
  such as `autoinstall`. The same is true for `csr_attributes` of `cloud_init.PuppetConf`, `extra_vars` of
  `cloud_init.AnsibleRun`, and `plugin.psk` in `conf` of `cloud_init.Mcollective`.
- **Settings of other programs.** cloud-init passes some dicts to another program, and does not document each setting:
  `autoinstall`, `yum_repos`, `client` of `cloud_init.Landscape`, `conf` of `cloud_init.Mcollective`, `conf` and
  `grains` of `cloud_init.SaltMinion`, the fields of `cloud_init.PuppetConf` and `cloud_init.PuppetCsrAttributes`,
  `initial_attributes` of `cloud_init.Chef`, `options` of `cloud_init.ResolvConf`, `config` of `cloud_init.UbuntuPro`,
  and `repos` and `config` of `cloud_init.Zypper`. castor checks the settings that cloud-init documents, and accepts any
  other. So a misspelled setting is not an error there. `cloud_init.AnsibleRun` is different: it takes only the options
  in its list, and not each one of `ansible-playbook`.
- **What the image has.** castor does not know whether a package, a device, a shell or a group exists.
- **The version of cloud-init in the image.** castor knows version 26.2, and an image can have an older one. See the
  next section.

## Images with an older cloud-init

An older version ignores a setting that it does not know, and writes a warning at most. For example, version 22.2.2, which
Amazon Linux 2023 has, ignores these:

- the arguments `ansible`, `create_hostname_file`, `rpi`, `ubuntu_pro` and `wireguard`
- `append` of `cloud_init.AptSource`
- `config_path` of `cloud_init.Chef`
- `grub_efi_install_devices` of `cloud_init.GrubDpkg`
- `preseed` of `cloud_init.Lxd`, and `mtu` of `cloud_init.LxdBridge`
- `peers` and `allow` of `cloud_init.Ntp`
- `check_exe`, `install_rsyslog` and `packages` of `cloud_init.Rsyslog`
- `doas` of `cloud_init.User`
- `source` of `cloud_init.WriteFile`
- a repository in `yum_repos` that has `metalink` or `mirrorlist` and no `baseurl`

It also takes no `cloud_init.Packages` in `packages`.

cloud-init also skips an argument on a distribution that it does not support for it. The documentation of cloud-init has
the distributions of each one. For example, in version 22.2.2 `ca_certs`, `ntp` and `yum_repos` do not support Amazon Linux,
unless the package of the distribution changes this.

This command on an instance checks its user data with the version of the image:

```sh
sudo cloud-init schema --system
```

## Common surprises

- **`users` replaces the user of the image.** Without `"default"` in the list, cloud-init does not create that user,
  such as `ubuntu` or `ec2-user`.
- **`write_files` runs before `users` and `packages`.** Use `defer = True` for a file that needs a package, or whose owner
  is a user from `users` or from a package.
- **`fs_setup` can delete data.** With `partition = "none"`, cloud-init formats the device each time that a new instance
  starts, also when the device is a volume with data. With `partition = "auto"`, it keeps a file system with the same
  type and label.
- **`autoinstall` is only for the installer of Ubuntu.** An instance of a cloud ignores it.
- **The text has a limit.** AWS allows 16 KiB of user data, and castor refuses more. For a larger file, use `source` of
  `cloud_init.WriteFile`, which gets it from a URL.

## Limits

A list or a dict has 1000 elements or fewer. A value inside a dict without a type is 32 levels deep or less, and a key
has 1022 characters or fewer.
