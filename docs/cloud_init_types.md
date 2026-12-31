# The types of cloud_config

`zig build cloud-init-types` writes this page from the schema of cloud-init 26.2. [cloud_config.md](cloud_config.md)
shows how to use the types, and the [documentation of cloud-init](https://docs.cloud-init.io/en/latest/reference/modules.html)
says what each key does. A `?` marks an optional argument.

## Arguments of cloud_config

All arguments are optional.

- `allow_public_ssh_keys`: `bool`
- `ansible`: `cloud_init.Ansible`
- `apk_repos`: `cloud_init.ApkRepos`
- `apt`: `cloud_init.Apt`
- `apt_pipelining`: `bool | int | cloud_init.AptPipelining`
- `authkey_hash`: `str`
- `autoinstall`: `dict[str, typing.Any]`
- `bootcmd`: `list[str | list[str]]`
- `byobu_by_default`: `cloud_init.ByobuByDefault`
- `ca_certs`: `cloud_init.CaCerts`
- `chef`: `cloud_init.Chef`
- `cloud_config_modules`: `list[cloud_init.Module | list[str]]`
- `cloud_final_modules`: `list[cloud_init.Module | list[str]]`
- `cloud_init_modules`: `list[cloud_init.Module | list[str]]`
- `create_hostname_file`: `bool`
- `device_aliases`: `dict[str, str]`
- `disable_ec2_metadata`: `bool`
- `disable_root`: `bool`
- `disable_root_opts`: `str`
- `disk_setup`: `dict[str, cloud_init.DiskSetup]`
- `drivers`: `cloud_init.Drivers`
- `fan`: `cloud_init.Fan`
- `final_message`: `str`
- `fqdn`: `str`
- `fs_setup`: `list[cloud_init.FsSetup]`
- `groups`: `str | list[str | dict[str, str | list[str]]] | dict[str, str | list[str]]`
- `growpart`: `cloud_init.Growpart`
- `grub_dpkg`: `cloud_init.GrubDpkg`
- `hostname`: `str`
- `keyboard`: `cloud_init.Keyboard`
- `landscape`: `cloud_init.Landscape`
- `launch_index`: `int`
- `locale`: `bool | str`
- `locale_configfile`: `str`
- `lxd`: `cloud_init.Lxd`
- `manage_etc_hosts`: `bool | cloud_init.ManageEtcHosts`
- `manage_resolv_conf`: `bool`
- `mcollective`: `cloud_init.Mcollective`
- `merge_how`: `str | list[cloud_init.MergeStep]`
- `merge_type`: `str | list[cloud_init.MergeStep]`
- `mount_default_fields`: `list[str | None]`
- `mounts`: `list[list[str]]`
- `no_ssh_fingerprints`: `bool`
- `ntp`: `cloud_init.Ntp`
- `output`: `cloud_init.Output`
- `package_reboot_if_required`: `bool`
- `package_update`: `bool`
- `package_upgrade`: `bool`
- `packages`: `list[str | list[str] | cloud_init.Packages]`
- `phone_home`: `cloud_init.PhoneHome`
- `power_state`: `cloud_init.PowerState`
- `prefer_fqdn_over_hostname`: `bool`
- `preserve_hostname`: `bool`
- `puppet`: `cloud_init.Puppet`
- `random_seed`: `cloud_init.RandomSeed`
- `reporting`: `dict[str, cloud_init.ReportingLog | cloud_init.ReportingPrint | cloud_init.ReportingWebhook | cloud_init.ReportingHyperv]`
- `resize_rootfs`: `bool | cloud_init.ResizeRootfs`
- `resolv_conf`: `cloud_init.ResolvConf`
- `rpi`: `cloud_init.Rpi`
- `rsyslog`: `cloud_init.Rsyslog`
- `runcmd`: `list[str | list[str] | None]`
- `salt_minion`: `cloud_init.SaltMinion`
- `snap`: `cloud_init.Snap`
- `ssh`: `cloud_init.Ssh`
- `ssh_authorized_keys`: `list[str]`
- `ssh_deletekeys`: `bool`
- `ssh_fp_console_blacklist`: `list[str]`
- `ssh_genkeytypes`: `list[cloud_init.SshKeyType]`
- `ssh_import_id`: `list[str]`
- `ssh_key_console_blacklist`: `list[str]`
- `ssh_publish_hostkeys`: `cloud_init.SshPublishHostkeys`
- `ssh_pwauth`: `bool`
- `ssh_quiet_keygen`: `bool`
- `swap`: `cloud_init.Swap`
- `timezone`: `str`
- `ubuntu_pro`: `cloud_init.UbuntuPro`
- `updates`: `cloud_init.Updates`
- `user`: `str | cloud_init.User`
- `users`: `str | list[str | list[str] | cloud_init.User]`
- `vendor_data`: `cloud_init.VendorData`
- `wireguard`: `cloud_init.Wireguard`
- `write_files`: `list[cloud_init.WriteFile]`
- `yum_repo_dir`: `str`
- `yum_repos`: `dict[str, dict[str, bool | int | str]]`
- `zypper`: `cloud_init.Zypper`

## Types with arguments

### cloud_init.Ansible

- `install_method?`: `cloud_init.AnsibleInstallMethod`
- `run_user?`: `str`
- `ansible_config?`: `str`
- `setup_controller?`: `cloud_init.AnsibleController`
- `galaxy?`: `cloud_init.AnsibleGalaxy`
- `package_name?`: `str`
- `pull?`: `list[cloud_init.AnsiblePull]`

### cloud_init.AnsibleController

- `repositories?`: `list[cloud_init.AnsibleRepository]`
- `run_ansible?`: `list[cloud_init.AnsibleRun]`

### cloud_init.AnsibleRepository

- `path`: `str`
- `source`: `str`

### cloud_init.AnsibleRun

- `playbook_name`: `str`
- `playbook_dir`: `str`
- `become_password_file?`: `str`
- `connection_password_file?`: `str`
- `list_hosts?`: `bool`
- `syntax_check?`: `bool`
- `timeout?`: `float`
- `vault_id?`: `str`
- `vault_password_file?`: `str`
- `background?`: `float`
- `check?`: `bool`
- `diff?`: `bool`
- `module_path?`: `str`
- `poll?`: `float`
- `args?`: `str`
- `extra_vars?`: `str`
- `forks?`: `float`
- `inventory?`: `str`
- `scp_extra_args?`: `str`
- `sftp_extra_args?`: `str`
- `private_key?`: `str`
- `connection?`: `str`
- `module_name?`: `str`
- `sleep?`: `str`
- `tags?`: `str`
- `skip_tags?`: `str`

### cloud_init.AnsibleGalaxy

- `actions`: `list[list[str]]`

### cloud_init.AnsiblePull

- `url`: `str`
- `playbook_names`: `list[str]`
- `accept_host_key?`: `bool`
- `clean?`: `bool`
- `full?`: `bool`
- `diff?`: `bool`
- `ssh_common_args?`: `str`
- `scp_extra_args?`: `str`
- `sftp_extra_args?`: `str`
- `private_key?`: `str`
- `checkout?`: `str`
- `module_path?`: `str`
- `timeout?`: `str`
- `connection?`: `str`
- `vault_id?`: `str`
- `vault_password_file?`: `str`
- `verify_commit?`: `bool`
- `inventory?`: `str`
- `module_name?`: `str`
- `sleep?`: `str`
- `tags?`: `str`
- `skip_tags?`: `str`

### cloud_init.ApkRepos

- `preserve_repositories?`: `bool`
- `alpine_repo?`: `cloud_init.ApkAlpineRepo`
- `local_repo_base_url?`: `str`

### cloud_init.ApkAlpineRepo

- `version`: `str`
- `base_url?`: `str`
- `community_enabled?`: `bool`
- `testing_enabled?`: `bool`

### cloud_init.Apt

- `preserve_sources_list?`: `bool`
- `disable_suites?`: `list[str]`
- `primary?`: `list[cloud_init.AptMirror]`
- `security?`: `list[cloud_init.AptMirror]`
- `add_apt_repo_match?`: `str`
- `debconf_selections?`: `dict[str, str]`
- `sources_list?`: `str`
- `conf?`: `str`
- `https_proxy?`: `str`
- `http_proxy?`: `str`
- `proxy?`: `str`
- `ftp_proxy?`: `str`
- `sources?`: `dict[str, cloud_init.AptSource]`

### cloud_init.AptMirror

- `arches`: `list[str]`
- `uri?`: `str`
- `search?`: `list[str]`
- `search_dns?`: `bool`
- `keyid?`: `str`
- `key?`: `str`
- `keyserver?`: `str`

### cloud_init.AptSource

- `source?`: `str`
- `keyid?`: `str`
- `key?`: `str`
- `keyserver?`: `str`
- `filename?`: `str`
- `append?`: `bool`

### cloud_init.CaCerts

- `remove_defaults?`: `bool`
- `trusted?`: `list[str]`

### cloud_init.Chef

- `directories?`: `list[str]`
- `config_path?`: `str`
- `validation_cert?`: `str`
- `validation_key?`: `str`
- `firstboot_path?`: `str`
- `exec?`: `bool`
- `client_key?`: `str`
- `encrypted_data_bag_secret?`: `str`
- `environment?`: `str`
- `file_backup_path?`: `str`
- `file_cache_path?`: `str`
- `json_attribs?`: `str`
- `log_level?`: `str`
- `log_location?`: `str`
- `node_name?`: `str`
- `omnibus_url?`: `str`
- `omnibus_url_retries?`: `int`
- `omnibus_version?`: `str`
- `pid_file?`: `str`
- `server_url?`: `str`
- `show_time?`: `bool`
- `ssl_verify_mode?`: `str`
- `validation_name?`: `str`
- `force_install?`: `bool`
- `initial_attributes?`: `dict[str, typing.Any]`
- `install_type?`: `cloud_init.ChefInstallType`
- `run_list?`: `list[str]`
- `chef_license?`: `cloud_init.ChefLicense`

### cloud_init.DiskSetup

- `table_type?`: `cloud_init.DiskSetupTableType`
- `layout?`: `bool | cloud_init.DiskSetupLayout | list[int | list[int | str]]`
- `overwrite?`: `bool`

### cloud_init.Drivers

- `nvidia?`: `cloud_init.DriversNvidia`

### cloud_init.DriversNvidia

- `license_accepted`: `bool`
- `version?`: `str`

### cloud_init.Fan

- `config`: `str`
- `config_path?`: `str`

### cloud_init.FsSetup

- `label?`: `str`
- `filesystem?`: `str`
- `device?`: `str`
- `partition?`: `cloud_init.FsSetupPartition`
- `overwrite?`: `bool`
- `replace_fs?`: `str`
- `extra_opts?`: `str | list[str]`
- `cmd?`: `str | list[str]`

### cloud_init.Growpart

- `mode?`: `cloud_init.GrowpartMode`
- `devices?`: `list[str]`
- `ignore_growroot_disabled?`: `bool`

### cloud_init.GrubDpkg

- `enabled?`: `bool`
- `grub_pc_install_devices?`: `str`
- `grub_pc_install_devices_empty?`: `bool`
- `grub_efi_install_devices?`: `str`

### cloud_init.Keyboard

- `layout`: `str`
- `model?`: `str`
- `variant?`: `str`
- `options?`: `str`

### cloud_init.Landscape

- `client`: `dict[str, typing.Any]`

### cloud_init.Lxd

- `init?`: `cloud_init.LxdInit`
- `bridge?`: `cloud_init.LxdBridge`
- `preseed?`: `str`

### cloud_init.LxdInit

- `network_address?`: `str`
- `network_port?`: `int`
- `storage_backend?`: `cloud_init.LxdInitStorageBackend`
- `storage_create_device?`: `str`
- `storage_create_loop?`: `int`
- `storage_pool?`: `str`

### cloud_init.LxdBridge

- `mode`: `cloud_init.LxdBridgeMode`
- `name?`: `str`
- `mtu?`: `int`
- `ipv4_address?`: `str`
- `ipv4_netmask?`: `int`
- `ipv4_dhcp_first?`: `str`
- `ipv4_dhcp_last?`: `str`
- `ipv4_dhcp_leases?`: `int`
- `ipv4_nat?`: `bool`
- `ipv6_address?`: `str`
- `ipv6_netmask?`: `int`
- `ipv6_nat?`: `bool`
- `domain?`: `str`

### cloud_init.Mcollective

- `conf?`: `dict[str, bool | int | str]`

### cloud_init.MergeStep

- `name`: `cloud_init.MergeStepName`
- `settings`: `list[cloud_init.MergeStepSettings]`

### cloud_init.Ntp

- `pools?`: `list[str]`
- `servers?`: `list[str]`
- `peers?`: `list[str]`
- `allow?`: `list[str]`
- `ntp_client?`: `str`
- `enabled?`: `bool`
- `config?`: `cloud_init.NtpConfig`

### cloud_init.NtpConfig

- `confpath?`: `str`
- `check_exe?`: `str`
- `packages?`: `list[str]`
- `service_name?`: `str`
- `template?`: `str`

### cloud_init.Output

- `all?`: `str | list[str] | cloud_init.OutputTarget`
- `init?`: `str | list[str] | cloud_init.OutputTarget`
- `config?`: `str | list[str] | cloud_init.OutputTarget`
- `final?`: `str | list[str] | cloud_init.OutputTarget`

### cloud_init.OutputTarget

- `output?`: `str`
- `error?`: `str`

### cloud_init.Packages

- `apt?`: `list[str | list[str]]`
- `snap?`: `list[str | list[str]]`

### cloud_init.PhoneHome

- `url`: `str`
- `post?`: `cloud_init.PhoneHomePost | list[cloud_init.PhoneHomeKey]`
- `tries?`: `int`

### cloud_init.PowerState

- `mode`: `cloud_init.PowerStateMode`
- `delay?`: `int | cloud_init.PowerStateDelay`
- `message?`: `str`
- `timeout?`: `int`
- `condition?`: `bool | str | list[str]`

### cloud_init.Puppet

- `install?`: `bool`
- `version?`: `str`
- `install_type?`: `cloud_init.PuppetInstallType`
- `collection?`: `str`
- `aio_install_url?`: `str`
- `cleanup?`: `bool`
- `conf_file?`: `str`
- `ssl_dir?`: `str`
- `csr_attributes_path?`: `str`
- `package_name?`: `str`
- `exec?`: `bool`
- `exec_args?`: `list[str]`
- `start_service?`: `bool`
- `conf?`: `cloud_init.PuppetConf`
- `csr_attributes?`: `cloud_init.PuppetCsrAttributes`

### cloud_init.PuppetConf

- `main?`: `dict[str, typing.Any]`
- `server?`: `dict[str, typing.Any]`
- `agent?`: `dict[str, typing.Any]`
- `user?`: `dict[str, typing.Any]`
- `ca_cert?`: `str`

### cloud_init.PuppetCsrAttributes

- `custom_attributes?`: `dict[str, typing.Any]`
- `extension_requests?`: `dict[str, typing.Any]`

### cloud_init.RandomSeed

- `file?`: `str`
- `data?`: `str`
- `encoding?`: `cloud_init.RandomSeedEncoding`
- `command?`: `list[str]`
- `command_required?`: `bool`

### cloud_init.ReportingLog

- `type`: `cloud_init.ReportingLogType`
- `level?`: `cloud_init.ReportingLogLevel`

### cloud_init.ReportingPrint

- `type`: `cloud_init.ReportingPrintType`

### cloud_init.ReportingWebhook

- `type`: `cloud_init.ReportingWebhookType`
- `endpoint`: `str`
- `timeout?`: `float`
- `retries?`: `int`

### cloud_init.ReportingHyperv

- `type`: `cloud_init.ReportingHypervType`
- `kvp_file_path?`: `str`
- `event_types?`: `list[str]`

### cloud_init.ResolvConf

- `nameservers?`: `list[str]`
- `searchdomains?`: `list[str]`
- `domain?`: `str`
- `sortlist?`: `list[str]`
- `options?`: `dict[str, typing.Any]`

### cloud_init.Rpi

- `interfaces?`: `cloud_init.RpiInterfaces`
- `enable_usb_gadget?`: `bool`

### cloud_init.RpiInterfaces

- `spi?`: `bool`
- `i2c?`: `bool`
- `serial?`: `bool | cloud_init.RpiSerial`
- `onewire?`: `bool`

### cloud_init.RpiSerial

- `console?`: `bool`
- `hardware?`: `bool`

### cloud_init.Rsyslog

- `config_dir?`: `str`
- `config_filename?`: `str`
- `configs?`: `list[str | cloud_init.RsyslogConfig]`
- `remotes?`: `dict[str, str]`
- `service_reload_command?`: `cloud_init.RsyslogServiceReloadCommand | list[str]`
- `install_rsyslog?`: `bool`
- `check_exe?`: `str`
- `packages?`: `list[str]`

### cloud_init.RsyslogConfig

- `content`: `str`
- `filename?`: `str`

### cloud_init.SaltMinion

- `pkg_name?`: `str`
- `service_name?`: `str`
- `config_dir?`: `str`
- `conf?`: `dict[str, typing.Any]`
- `grains?`: `dict[str, typing.Any]`
- `pki_dir?`: `str`

### cloud_init.Snap

- `assertions?`: `list[str] | dict[str, str]`
- `commands?`: `list[str | list[str]] | dict[str, str | list[str]]`

### cloud_init.Ssh

- `emit_keys_to_console`: `bool`

### cloud_init.SshPublishHostkeys

- `enabled?`: `bool`
- `blacklist?`: `list[str]`

### cloud_init.Swap

- `filename?`: `str`
- `size?`: `int | str`
- `maxsize?`: `int | str`

### cloud_init.UbuntuPro

- `enable?`: `list[str]`
- `enable_beta?`: `list[str]`
- `features?`: `cloud_init.UbuntuProFeatures`
- `config?`: `dict[str, typing.Any]`

### cloud_init.UbuntuProFeatures

- `disable_auto_attach?`: `bool`

### cloud_init.Updates

- `network?`: `cloud_init.UpdatesNetwork`

### cloud_init.UpdatesNetwork

- `when`: `list[cloud_init.UpdatesNetworkWhen]`

### cloud_init.User

- `name?`: `str`
- `doas?`: `list[str]`
- `expiredate?`: `str`
- `gecos?`: `str`
- `groups?`: `str | list[str]`
- `homedir?`: `str`
- `inactive?`: `str`
- `lock_passwd?`: `bool`
- `no_create_home?`: `bool`
- `no_log_init?`: `bool`
- `no_user_group?`: `bool`
- `create_groups?`: `bool`
- `primary_group?`: `str`
- `selinux_user?`: `str`
- `shell?`: `str`
- `snapuser?`: `str`
- `ssh_authorized_keys?`: `list[str]`
- `ssh_import_id?`: `list[str]`
- `ssh_redirect_user?`: `bool`
- `system?`: `bool`
- `sudo?`: `str | list[str | None]`
- `uid?`: `int`

### cloud_init.VendorData

- `enabled?`: `bool`
- `prefix?`: `str | list[int | str]`

### cloud_init.Wireguard

- `interfaces`: `list[cloud_init.WireguardInterface]`
- `readinessprobe?`: `list[str]`

### cloud_init.WireguardInterface

- `name`: `str`
- `config_path`: `str`
- `content`: `str`

### cloud_init.WriteFile

- `path`: `str`
- `content?`: `str`
- `source?`: `cloud_init.WriteFileSource`
- `owner?`: `str`
- `permissions?`: `str`
- `encoding?`: `cloud_init.WriteFileEncoding`
- `append?`: `bool`
- `defer?`: `bool`

### cloud_init.WriteFileSource

- `uri`: `str`
- `headers?`: `dict[str, str]`

### cloud_init.Zypper

- `repos?`: `list[dict[str, typing.Any]]`
- `config?`: `dict[str, typing.Any]`

## Fixed texts

An argument of one of these types takes only the texts in its row.

| Type | Texts |
| --- | --- |
| `cloud_init.AptPipelining` | `os` |
| `cloud_init.ByobuByDefault` | `enable-system`, `enable-user`, `disable-system`, `disable-user`, `enable`, `disable`, `user`, `system` |
| `cloud_init.Module` | `ansible`, `apk-configure`, `apk_configure`, `apt-configure`, `apt_configure`, `apt-pipelining`, `apt_pipelining`, `bootcmd`, `byobu`, `ca-certs`, `ca_certs`, `chef`, `disable-ec2-metadata`, `disable_ec2_metadata`, `disk-setup`, `disk_setup`, `fan`, `final-message`, `final_message`, `growpart`, `grub-dpkg`, `grub_dpkg`, `install-hotplug`, `install_hotplug`, `keyboard`, `keys-to-console`, `keys_to_console`, `landscape`, `locale`, `lxd`, `mcollective`, `mounts`, `ntp`, `package-update-upgrade-install`, `package_update_upgrade_install`, `phone-home`, `phone_home`, `power-state-change`, `power_state_change`, `puppet`, `raspberry_pi`, `reset-rmc`, `reset_rmc`, `resizefs`, `resolv-conf`, `resolv_conf`, `rh-subscription`, `rh_subscription`, `rsyslog`, `runcmd`, `salt-minion`, `salt_minion`, `scripts-per-boot`, `scripts_per_boot`, `scripts-per-instance`, `scripts_per_instance`, `scripts-per-once`, `scripts_per_once`, `scripts-user`, `scripts_user`, `scripts-vendor`, `scripts_vendor`, `seed-random`, `seed_random`, `set-hostname`, `set_hostname`, `set-passwords`, `set_passwords`, `snap`, `spacewalk`, `ssh`, `ssh-authkey-fingerprints`, `ssh_authkey_fingerprints`, `ssh-import-id`, `ssh_import_id`, `timezone`, `ubuntu-advantage`, `ubuntu_advantage`, `ubuntu-autoinstall`, `ubuntu_autoinstall`, `ubuntu-drivers`, `ubuntu_drivers`, `ubuntu_pro`, `update-etc-hosts`, `update_etc_hosts`, `update-hostname`, `update_hostname`, `users-groups`, `users_groups`, `wireguard`, `write-files`, `write_files`, `write-files-deferred`, `write_files_deferred`, `yum-add-repo`, `yum_add_repo`, `zypper-add-repo`, `zypper_add_repo` |
| `cloud_init.ManageEtcHosts` | `localhost` |
| `cloud_init.ResizeRootfs` | `noblock` |
| `cloud_init.SshKeyType` | `ecdsa`, `ed25519`, `rsa` |
| `cloud_init.AnsibleInstallMethod` | `distro`, `pip` |
| `cloud_init.ChefInstallType` | `packages`, `gems`, `omnibus` |
| `cloud_init.ChefLicense` | `accept`, `accept-silent`, `accept-no-persist` |
| `cloud_init.DiskSetupTableType` | `mbr`, `gpt` |
| `cloud_init.DiskSetupLayout` | `remove` |
| `cloud_init.FsSetupPartition` | `auto`, `any`, `none` |
| `cloud_init.GrowpartMode` | `auto`, `growpart`, `gpart`, `off` |
| `cloud_init.LxdInitStorageBackend` | `zfs`, `dir`, `lvm`, `btrfs` |
| `cloud_init.LxdBridgeMode` | `none`, `existing`, `new` |
| `cloud_init.MergeStepName` | `list`, `dict`, `str` |
| `cloud_init.MergeStepSettings` | `allow_delete`, `no_replace`, `replace`, `append`, `prepend`, `recurse_dict`, `recurse_list`, `recurse_array`, `recurse_str` |
| `cloud_init.PhoneHomePost` | `all` |
| `cloud_init.PhoneHomeKey` | `pub_key_rsa`, `pub_key_ecdsa`, `pub_key_ed25519`, `instance_id`, `hostname`, `fqdn` |
| `cloud_init.PowerStateMode` | `poweroff`, `reboot`, `halt` |
| `cloud_init.PowerStateDelay` | `now` |
| `cloud_init.PuppetInstallType` | `packages`, `aio` |
| `cloud_init.RandomSeedEncoding` | `raw`, `base64`, `b64`, `gzip`, `gz` |
| `cloud_init.ReportingLogType` | `log` |
| `cloud_init.ReportingLogLevel` | `DEBUG`, `INFO`, `WARN`, `ERROR`, `FATAL` |
| `cloud_init.ReportingPrintType` | `print` |
| `cloud_init.ReportingWebhookType` | `webhook` |
| `cloud_init.ReportingHypervType` | `hyperv` |
| `cloud_init.RsyslogServiceReloadCommand` | `auto` |
| `cloud_init.UpdatesNetworkWhen` | `boot-new-instance`, `boot-legacy`, `boot`, `hotplug` |
| `cloud_init.WriteFileEncoding` | `gz`, `gzip`, `gz+base64`, `gzip+base64`, `gz+b64`, `gzip+b64`, `b64`, `base64`, `text/plain` |

## Arguments that castor refuses

| Argument | Why |
| --- | --- |
| `apt_reboot_if_required` of `cloud_config` | cloud-init deprecated it in version 22.2. Use package_reboot_if_required |
| `apt_update` of `cloud_config` | cloud-init deprecated it in version 22.2. Use package_update |
| `apt_upgrade` of `cloud_config` | cloud-init deprecated it in version 22.2. Use package_upgrade |
| `chpasswd` of `cloud_config` | it holds a secret, and other people can read user data. Use ssh_authorized_keys |
| `password` of `cloud_config` | it holds a secret, and other people can read user data. Use ssh_authorized_keys |
| `rh_subscription` of `cloud_config` | it needs a password or an activation key, and other people can read user data. Register the server with a command in runcmd that gets the key from a secret store |
| `spacewalk` of `cloud_config` | it needs an activation key, and other people can read user data. Register the server with a command in runcmd that gets the key from a secret store |
| `ssh_keys` of `cloud_config` | it holds a secret, and other people can read user data. Leave it out, and cloud-init generates the host keys |
| `system_info` of `cloud_config` | cloud-init deprecated it in user data in version 24.2. Set it in the image |
| `ubuntu_advantage` of `cloud_config` | cloud-init deprecated it in version 24.1. Use ubuntu_pro |
| `playbook_name` of `AnsiblePull` | cloud-init deprecated it in version 25.2. Use playbook_names |
| `trust_password` of `LxdInit` | it holds a secret, and other people can read user data. Set it with a command in runcmd that gets it from a secret store |
| `consumer_key` of `ReportingWebhook` | it holds a secret, and other people can read user data. Use an endpoint that needs no credentials |
| `token_key` of `ReportingWebhook` | it holds a secret, and other people can read user data. Use an endpoint that needs no credentials |
| `token_secret` of `ReportingWebhook` | it holds a secret, and other people can read user data. Use an endpoint that needs no credentials |
| `consumer_secret` of `ReportingWebhook` | it holds a secret, and other people can read user data. Use an endpoint that needs no credentials |
| `public_key` of `SaltMinion` | cloud-init ignores it without private_key, which castor refuses because it is a secret. Let the minion create its key |
| `private_key` of `SaltMinion` | it holds a secret, and other people can read user data. Let the minion create its key, and accept the key on the master |
| `token` of `UbuntuPro` | it holds a secret, and other people can read user data. Attach the server with a command in runcmd that gets the token from a secret store |
| `passwd` of `User` | it holds a secret, and other people can read user data. Use ssh_authorized_keys |
| `hashed_passwd` of `User` | it holds a secret, and other people can read user data. Use ssh_authorized_keys |
| `plain_text_passwd` of `User` | it holds a secret, and other people can read user data. Use ssh_authorized_keys |
