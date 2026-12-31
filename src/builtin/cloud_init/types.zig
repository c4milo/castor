//! The arguments of `cloud_config`, from the schema of cloud-init 26.2. `zig build cloud-init-types` writes this
//! file: change tools/cloud_init/overrides.zon, and not this file.
const alondra = @import("alondra");
const Constraint = @import("constraint.zig").Constraint;

const Dict = alondra.Dict;
/// A key that castor refuses with a message of its own, so it takes every value.
const Refused = ?alondra.Value;

const module_name = "cloud_init";

pub const CloudConfig = struct {
    allow_public_ssh_keys: ?bool = null,
    ansible: ?Ansible = null,
    apk_repos: ?ApkRepos = null,
    apt: ?Apt = null,
    apt_pipelining: ?union(enum) {
        boolean: bool,
        integer: i64,
        choice: AptPipelining,
    } = null,
    apt_reboot_if_required: Refused = null,
    apt_update: Refused = null,
    apt_upgrade: Refused = null,
    authkey_hash: ?[]const u8 = null,
    autoinstall: ?Dict([]const u8, alondra.Value) = null,
    bootcmd: ?[]const union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,
    byobu_by_default: ?ByobuByDefault = null,
    ca_certs: ?CaCerts = null,
    chef: ?Chef = null,
    chpasswd: Refused = null,
    cloud_config_modules: ?[]const union(enum) {
        choice: Module,
        list: []const []const u8,
    } = null,
    cloud_final_modules: ?[]const union(enum) {
        choice: Module,
        list: []const []const u8,
    } = null,
    cloud_init_modules: ?[]const union(enum) {
        choice: Module,
        list: []const []const u8,
    } = null,
    create_hostname_file: ?bool = null,
    device_aliases: ?Dict([]const u8, []const u8) = null,
    disable_ec2_metadata: ?bool = null,
    disable_root: ?bool = null,
    disable_root_opts: ?[]const u8 = null,
    disk_setup: ?Dict([]const u8, DiskSetup) = null,
    drivers: ?Drivers = null,
    fan: ?Fan = null,
    final_message: ?[]const u8 = null,
    fqdn: ?[]const u8 = null,
    fs_setup: ?[]const FsSetup = null,
    groups: ?union(enum) {
        text: []const u8,
        list: []const union(enum) {
            text: []const u8,
            dict: Dict([]const u8, union(enum) {
                text: []const u8,
                list: []const []const u8,
            }),
        },
        dict: Dict([]const u8, union(enum) {
            text: []const u8,
            list: []const []const u8,
        }),
    } = null,
    growpart: ?Growpart = null,
    grub_dpkg: ?GrubDpkg = null,
    hostname: ?[]const u8 = null,
    keyboard: ?Keyboard = null,
    landscape: ?Landscape = null,
    launch_index: ?i64 = null,
    locale: ?union(enum) {
        boolean: bool,
        text: []const u8,
    } = null,
    locale_configfile: ?[]const u8 = null,
    lxd: ?Lxd = null,
    manage_etc_hosts: ?union(enum) {
        boolean: bool,
        choice: ManageEtcHosts,
    } = null,
    manage_resolv_conf: ?bool = null,
    mcollective: ?Mcollective = null,
    merge_how: ?union(enum) {
        text: []const u8,
        list: []const MergeStep,
    } = null,
    merge_type: ?union(enum) {
        text: []const u8,
        list: []const MergeStep,
    } = null,
    mount_default_fields: ?[]const ?[]const u8 = null,
    mounts: ?[]const []const []const u8 = null,
    no_ssh_fingerprints: ?bool = null,
    ntp: ?Ntp = null,
    output: ?Output = null,
    package_reboot_if_required: ?bool = null,
    package_update: ?bool = null,
    package_upgrade: ?bool = null,
    packages: ?[]const union(enum) {
        text: []const u8,
        list: []const []const u8,
        packages: Packages,
    } = null,
    password: Refused = null,
    phone_home: ?PhoneHome = null,
    power_state: ?PowerState = null,
    prefer_fqdn_over_hostname: ?bool = null,
    preserve_hostname: ?bool = null,
    puppet: ?Puppet = null,
    random_seed: ?RandomSeed = null,
    reporting: ?Dict([]const u8, union(enum) {
        reporting_log: ReportingLog,
        reporting_print: ReportingPrint,
        reporting_webhook: ReportingWebhook,
        reporting_hyperv: ReportingHyperv,
    }) = null,
    resize_rootfs: ?union(enum) {
        boolean: bool,
        choice: ResizeRootfs,
    } = null,
    resolv_conf: ?ResolvConf = null,
    rh_subscription: Refused = null,
    rpi: ?Rpi = null,
    rsyslog: ?Rsyslog = null,
    runcmd: ?[]const ?union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,
    salt_minion: ?SaltMinion = null,
    snap: ?Snap = null,
    spacewalk: Refused = null,
    ssh: ?Ssh = null,
    ssh_authorized_keys: ?[]const []const u8 = null,
    ssh_deletekeys: ?bool = null,
    ssh_fp_console_blacklist: ?[]const []const u8 = null,
    ssh_genkeytypes: ?[]const SshKeyType = null,
    ssh_import_id: ?[]const []const u8 = null,
    ssh_key_console_blacklist: ?[]const []const u8 = null,
    ssh_keys: Refused = null,
    ssh_publish_hostkeys: ?SshPublishHostkeys = null,
    ssh_pwauth: ?bool = null,
    ssh_quiet_keygen: ?bool = null,
    swap: ?Swap = null,
    system_info: Refused = null,
    timezone: ?[]const u8 = null,
    ubuntu_advantage: Refused = null,
    ubuntu_pro: ?UbuntuPro = null,
    updates: ?Updates = null,
    user: ?union(enum) {
        text: []const u8,
        user: User,
    } = null,
    users: ?union(enum) {
        text: []const u8,
        list: []const union(enum) {
            text: []const u8,
            list: []const []const u8,
            user: User,
        },
    } = null,
    vendor_data: ?VendorData = null,
    wireguard: ?Wireguard = null,
    write_files: ?[]const WriteFile = null,
    yum_repo_dir: ?[]const u8 = null,
    yum_repos: ?Dict([]const u8, Dict([]const u8, union(enum) {
        boolean: bool,
        integer: i64,
        text: []const u8,
    })) = null,
    zypper: ?Zypper = null,

    pub const starlark_module = module_name;
    /// The keys in the file of cloud-init that Starlark cannot have as a name.
    pub const keys = .{
        .launch_index = "launch-index",
    };
    pub const refusals = .{
        .apt_reboot_if_required = "cloud-init deprecated it in version 22.2. Use package_reboot_if_required",
        .apt_update = "cloud-init deprecated it in version 22.2. Use package_update",
        .apt_upgrade = "cloud-init deprecated it in version 22.2. Use package_upgrade",
        .chpasswd = "it holds a secret, and other people can read user data. Use ssh_authorized_keys",
        .password = "it holds a secret, and other people can read user data. Use ssh_authorized_keys",
        .rh_subscription = "it needs a password or an activation key, and other people can read user data. Register the server with a command in runcmd that gets the key from a secret store",
        .spacewalk = "it needs an activation key, and other people can read user data. Register the server with a command in runcmd that gets the key from a secret store",
        .ssh_keys = "it holds a secret, and other people can read user data. Leave it out, and cloud-init generates the host keys",
        .system_info = "cloud-init deprecated it in user data in version 24.2. Set it in the image",
        .ubuntu_advantage = "cloud-init deprecated it in version 24.1. Use ubuntu_pro",
    };
    pub const constraints = .{
        .autoinstall = Constraint{
            .settings = &.{
                .{ .key = "version", .kinds = .{
                    .integer = true,
                }, .is_required = true },
            },
        },
        .bootcmd = Constraint{
            .elements_min = 1,
        },
        .device_aliases = Constraint{
            .key_form = .not_empty,
        },
        .disk_setup = Constraint{
            .key_form = .not_empty,
        },
        .groups = Constraint{
            .elements_min = 1,
            .key_form = .not_empty,
            .element = &.{
                .key_form = .not_empty,
                .entry = &.{
                    .elements_min = 1,
                },
            },
            .entry = &.{
                .elements_min = 1,
            },
        },
        .merge_how = Constraint{
            .elements_min = 1,
        },
        .merge_type = Constraint{
            .elements_min = 1,
        },
        .mount_default_fields = Constraint{
            .elements_min = 6,
            .elements_max = 6,
        },
        .mounts = Constraint{
            .elements_min = 1,
            .element = &.{
                .elements_min = 1,
                .elements_max = 6,
            },
        },
        .packages = Constraint{
            .elements_min = 1,
            .element = &.{
                .elements_min = 2,
                .elements_max = 2,
            },
        },
        .reporting = Constraint{
            .key_form = .not_empty,
        },
        .runcmd = Constraint{
            .elements_min = 1,
        },
        .ssh_authorized_keys = Constraint{
            .elements_min = 1,
        },
        .ssh_fp_console_blacklist = Constraint{
            .is_unique = true,
        },
        .ssh_genkeytypes = Constraint{
            .elements_min = 1,
        },
        .ssh_key_console_blacklist = Constraint{
            .is_unique = true,
        },
        .write_files = Constraint{
            .elements_min = 1,
        },
        .yum_repos = Constraint{
            .entries_min = 1,
            .key_form = .repository_id,
            .entry = &.{
                .key_form = .word,
                .any_of = &.{ "baseurl", "metalink", "mirrorlist" },
                .settings = &.{
                    .{ .key = "baseurl", .kinds = .{
                        .text = true,
                    }, .constraint = .{
                        .form = .uri,
                    } },
                    .{ .key = "metalink", .kinds = .{
                        .text = true,
                    }, .constraint = .{
                        .form = .uri,
                    } },
                    .{ .key = "mirrorlist", .kinds = .{
                        .text = true,
                    }, .constraint = .{
                        .form = .uri,
                    } },
                    .{ .key = "name", .kinds = .{
                        .text = true,
                    } },
                    .{ .key = "enabled", .kinds = .{
                        .boolean = true,
                    } },
                },
            },
        },
    };
};

pub const Ansible = struct {
    install_method: ?AnsibleInstallMethod = null,
    run_user: ?[]const u8 = null,
    ansible_config: ?[]const u8 = null,
    setup_controller: ?AnsibleController = null,
    galaxy: ?AnsibleGalaxy = null,
    package_name: ?[]const u8 = null,
    pull: ?[]const AnsiblePull = null,

    pub const starlark_module = module_name;
};

pub const AnsibleController = struct {
    repositories: ?[]const AnsibleRepository = null,
    run_ansible: ?[]const AnsibleRun = null,

    pub const starlark_module = module_name;
};

pub const AnsibleRepository = struct {
    path: []const u8,
    source: []const u8,

    pub const starlark_module = module_name;
};

pub const AnsibleRun = struct {
    playbook_name: []const u8,
    playbook_dir: []const u8,
    become_password_file: ?[]const u8 = null,
    connection_password_file: ?[]const u8 = null,
    list_hosts: ?bool = null,
    syntax_check: ?bool = null,
    timeout: ?f64 = null,
    vault_id: ?[]const u8 = null,
    vault_password_file: ?[]const u8 = null,
    background: ?f64 = null,
    check: ?bool = null,
    diff: ?bool = null,
    module_path: ?[]const u8 = null,
    poll: ?f64 = null,
    args: ?[]const u8 = null,
    extra_vars: ?[]const u8 = null,
    forks: ?f64 = null,
    inventory: ?[]const u8 = null,
    scp_extra_args: ?[]const u8 = null,
    sftp_extra_args: ?[]const u8 = null,
    private_key: ?[]const u8 = null,
    connection: ?[]const u8 = null,
    module_name: ?[]const u8 = null,
    sleep: ?[]const u8 = null,
    tags: ?[]const u8 = null,
    skip_tags: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .timeout = Constraint{
            .number_min = 0,
        },
        .background = Constraint{
            .number_min = 0,
        },
        .poll = Constraint{
            .number_min = 0,
        },
        .forks = Constraint{
            .number_min = 0,
        },
    };
};

pub const AnsibleGalaxy = struct {
    actions: []const []const []const u8,

    pub const starlark_module = module_name;
};

pub const AnsiblePull = struct {
    url: []const u8,
    playbook_names: []const []const u8,
    accept_host_key: ?bool = null,
    clean: ?bool = null,
    full: ?bool = null,
    diff: ?bool = null,
    ssh_common_args: ?[]const u8 = null,
    scp_extra_args: ?[]const u8 = null,
    sftp_extra_args: ?[]const u8 = null,
    private_key: ?[]const u8 = null,
    checkout: ?[]const u8 = null,
    module_path: ?[]const u8 = null,
    timeout: ?[]const u8 = null,
    connection: ?[]const u8 = null,
    vault_id: ?[]const u8 = null,
    vault_password_file: ?[]const u8 = null,
    verify_commit: ?bool = null,
    inventory: ?[]const u8 = null,
    module_name: ?[]const u8 = null,
    sleep: ?[]const u8 = null,
    tags: ?[]const u8 = null,
    skip_tags: ?[]const u8 = null,
    playbook_name: Refused = null,

    pub const starlark_module = module_name;
    pub const refusals = .{
        .playbook_name = "cloud-init deprecated it in version 25.2. Use playbook_names",
    };
};

pub const ApkRepos = struct {
    preserve_repositories: ?bool = null,
    alpine_repo: ?ApkAlpineRepo = null,
    local_repo_base_url: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const fields_min = 1;
};

pub const ApkAlpineRepo = struct {
    version: []const u8,
    base_url: ?[]const u8 = null,
    community_enabled: ?bool = null,
    testing_enabled: ?bool = null,

    pub const starlark_module = module_name;
};

pub const Apt = struct {
    preserve_sources_list: ?bool = null,
    disable_suites: ?[]const []const u8 = null,
    primary: ?[]const AptMirror = null,
    security: ?[]const AptMirror = null,
    add_apt_repo_match: ?[]const u8 = null,
    debconf_selections: ?Dict([]const u8, []const u8) = null,
    sources_list: ?[]const u8 = null,
    conf: ?[]const u8 = null,
    https_proxy: ?[]const u8 = null,
    http_proxy: ?[]const u8 = null,
    proxy: ?[]const u8 = null,
    ftp_proxy: ?[]const u8 = null,
    sources: ?Dict([]const u8, AptSource) = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .disable_suites = Constraint{
            .elements_min = 1,
            .is_unique = true,
        },
        .primary = Constraint{
            .elements_min = 1,
        },
        .security = Constraint{
            .elements_min = 1,
        },
        .debconf_selections = Constraint{
            .entries_min = 1,
            .key_form = .not_empty,
        },
        .sources = Constraint{
            .key_form = .not_empty,
        },
    };
    pub const fields_min = 1;
};

pub const AptMirror = struct {
    arches: []const []const u8,
    uri: ?[]const u8 = null,
    search: ?[]const []const u8 = null,
    search_dns: ?bool = null,
    keyid: ?[]const u8 = null,
    key: ?[]const u8 = null,
    keyserver: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .arches = Constraint{
            .elements_min = 1,
        },
        .uri = Constraint{
            .form = .uri,
        },
        .search = Constraint{
            .elements_min = 1,
            .element = &.{
                .form = .uri,
            },
        },
    };
};

pub const AptSource = struct {
    source: ?[]const u8 = null,
    keyid: ?[]const u8 = null,
    key: ?[]const u8 = null,
    keyserver: ?[]const u8 = null,
    filename: ?[]const u8 = null,
    append: ?bool = null,

    pub const starlark_module = module_name;
    pub const fields_min = 1;
};

pub const CaCerts = struct {
    remove_defaults: ?bool = null,
    trusted: ?[]const []const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .trusted = Constraint{
            .elements_min = 1,
        },
    };
    pub const fields_min = 1;
};

pub const Chef = struct {
    directories: ?[]const []const u8 = null,
    config_path: ?[]const u8 = null,
    validation_cert: ?[]const u8 = null,
    validation_key: ?[]const u8 = null,
    firstboot_path: ?[]const u8 = null,
    exec: ?bool = null,
    client_key: ?[]const u8 = null,
    encrypted_data_bag_secret: ?[]const u8 = null,
    environment: ?[]const u8 = null,
    file_backup_path: ?[]const u8 = null,
    file_cache_path: ?[]const u8 = null,
    json_attribs: ?[]const u8 = null,
    log_level: ?[]const u8 = null,
    log_location: ?[]const u8 = null,
    node_name: ?[]const u8 = null,
    omnibus_url: ?[]const u8 = null,
    omnibus_url_retries: ?i64 = null,
    omnibus_version: ?[]const u8 = null,
    pid_file: ?[]const u8 = null,
    server_url: ?[]const u8 = null,
    show_time: ?bool = null,
    ssl_verify_mode: ?[]const u8 = null,
    validation_name: ?[]const u8 = null,
    force_install: ?bool = null,
    initial_attributes: ?Dict([]const u8, alondra.Value) = null,
    install_type: ?ChefInstallType = null,
    run_list: ?[]const []const u8 = null,
    chef_license: ?ChefLicense = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .directories = Constraint{
            .elements_min = 1,
            .is_unique = true,
        },
    };
    pub const fields_min = 1;
};

pub const DiskSetup = struct {
    table_type: ?DiskSetupTableType = null,
    layout: ?union(enum) {
        boolean: bool,
        choice: DiskSetupLayout,
        list: []const union(enum) {
            integer: i64,
            list: []const union(enum) {
                integer: i64,
                text: []const u8,
            },
        },
    } = null,
    overwrite: ?bool = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .layout = Constraint{
            .element = &.{
                .elements_min = 2,
                .elements_max = 2,
            },
        },
    };
};

pub const Drivers = struct {
    nvidia: ?DriversNvidia = null,

    pub const starlark_module = module_name;
};

pub const DriversNvidia = struct {
    license_accepted: bool,
    version: ?[]const u8 = null,

    pub const starlark_module = module_name;
    /// The keys in the file of cloud-init that Starlark cannot have as a name.
    pub const keys = .{
        .license_accepted = "license-accepted",
    };
};

pub const Fan = struct {
    config: []const u8,
    config_path: ?[]const u8 = null,

    pub const starlark_module = module_name;
};

pub const FsSetup = struct {
    label: ?[]const u8 = null,
    filesystem: ?[]const u8 = null,
    device: ?[]const u8 = null,
    partition: ?FsSetupPartition = null,
    overwrite: ?bool = null,
    replace_fs: ?[]const u8 = null,
    extra_opts: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,
    cmd: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,

    pub const starlark_module = module_name;
};

pub const Growpart = struct {
    mode: ?GrowpartMode = null,
    devices: ?[]const []const u8 = null,
    ignore_growroot_disabled: ?bool = null,

    pub const starlark_module = module_name;
};

pub const GrubDpkg = struct {
    enabled: ?bool = null,
    grub_pc_install_devices: ?[]const u8 = null,
    grub_pc_install_devices_empty: ?bool = null,
    grub_efi_install_devices: ?[]const u8 = null,

    pub const starlark_module = module_name;
    /// The keys in the file of cloud-init that Starlark cannot have as a name.
    pub const keys = .{
        .grub_pc_install_devices = "grub-pc/install_devices",
        .grub_pc_install_devices_empty = "grub-pc/install_devices_empty",
        .grub_efi_install_devices = "grub-efi/install_devices",
    };
};

pub const Keyboard = struct {
    layout: []const u8,
    model: ?[]const u8 = null,
    variant: ?[]const u8 = null,
    options: ?[]const u8 = null,

    pub const starlark_module = module_name;
};

pub const Landscape = struct {
    client: Dict([]const u8, alondra.Value),

    pub const starlark_module = module_name;
    pub const constraints = .{
        .client = Constraint{
            .settings = &.{
                .{ .key = "url", .kinds = .{
                    .text = true,
                } },
                .{ .key = "ping_url", .kinds = .{
                    .text = true,
                } },
                .{ .key = "data_path", .kinds = .{
                    .text = true,
                } },
                .{ .key = "log_level", .kinds = .{
                    .text = true,
                }, .constraint = .{
                    .texts = &.{ "debug", "info", "warning", "error", "critical" },
                } },
                .{ .key = "computer_title", .kinds = .{
                    .text = true,
                }, .is_required = true },
                .{ .key = "account_name", .kinds = .{
                    .text = true,
                }, .is_required = true },
                .{ .key = "registration_key", .refusal = "it holds a secret, and other people can read user data. Register the server with a command in runcmd that gets the key from a secret store" },
                .{ .key = "tags", .kinds = .{
                    .text = true,
                }, .constraint = .{
                    .form = .tags,
                } },
                .{ .key = "http_proxy", .kinds = .{
                    .text = true,
                } },
                .{ .key = "https_proxy", .kinds = .{
                    .text = true,
                } },
            },
        },
    };
};

pub const Lxd = struct {
    init: ?LxdInit = null,
    bridge: ?LxdBridge = null,
    preseed: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const fields_min = 1;
};

pub const LxdInit = struct {
    network_address: ?[]const u8 = null,
    network_port: ?i64 = null,
    storage_backend: ?LxdInitStorageBackend = null,
    storage_create_device: ?[]const u8 = null,
    storage_create_loop: ?i64 = null,
    storage_pool: ?[]const u8 = null,
    trust_password: Refused = null,

    pub const starlark_module = module_name;
    pub const refusals = .{
        .trust_password = "it holds a secret, and other people can read user data. Set it with a command in runcmd that gets it from a secret store",
    };
};

pub const LxdBridge = struct {
    mode: LxdBridgeMode,
    name: ?[]const u8 = null,
    mtu: ?i64 = null,
    ipv4_address: ?[]const u8 = null,
    ipv4_netmask: ?i64 = null,
    ipv4_dhcp_first: ?[]const u8 = null,
    ipv4_dhcp_last: ?[]const u8 = null,
    ipv4_dhcp_leases: ?i64 = null,
    ipv4_nat: ?bool = null,
    ipv6_address: ?[]const u8 = null,
    ipv6_netmask: ?i64 = null,
    ipv6_nat: ?bool = null,
    domain: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .mtu = Constraint{
            .number_min = -1,
        },
    };
};

pub const Mcollective = struct {
    conf: ?Dict([]const u8, union(enum) {
        boolean: bool,
        integer: i64,
        text: []const u8,
    }) = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .conf = Constraint{
            .key_form = .not_empty,
            .settings = &.{
                .{ .key = "public-cert", .kinds = .{
                    .text = true,
                } },
                .{ .key = "private-cert", .refusal = "it holds a secret, and other people can read user data. Write the file with a command in runcmd that gets the key from a secret store" },
            },
        },
    };
};

pub const MergeStep = struct {
    name: MergeStepName,
    settings: []const MergeStepSettings,

    pub const starlark_module = module_name;
};

pub const Ntp = struct {
    pools: ?[]const []const u8 = null,
    servers: ?[]const []const u8 = null,
    peers: ?[]const []const u8 = null,
    allow: ?[]const []const u8 = null,
    ntp_client: ?[]const u8 = null,
    enabled: ?bool = null,
    config: ?NtpConfig = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .pools = Constraint{
            .is_unique = true,
            .element = &.{
                .form = .hostname,
            },
        },
        .servers = Constraint{
            .is_unique = true,
            .element = &.{
                .form = .hostname,
            },
        },
        .peers = Constraint{
            .is_unique = true,
            .element = &.{
                .form = .hostname,
            },
        },
        .allow = Constraint{
            .is_unique = true,
        },
    };
};

pub const NtpConfig = struct {
    confpath: ?[]const u8 = null,
    check_exe: ?[]const u8 = null,
    packages: ?[]const []const u8 = null,
    service_name: ?[]const u8 = null,
    template: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .packages = Constraint{
            .is_unique = true,
        },
    };
    pub const fields_min = 1;
};

pub const Output = struct {
    all: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
        output_target: OutputTarget,
    } = null,
    init: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
        output_target: OutputTarget,
    } = null,
    config: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
        output_target: OutputTarget,
    } = null,
    final: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
        output_target: OutputTarget,
    } = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .all = Constraint{
            .elements_min = 2,
            .elements_max = 2,
        },
        .init = Constraint{
            .elements_min = 2,
            .elements_max = 2,
        },
        .config = Constraint{
            .elements_min = 2,
            .elements_max = 2,
        },
        .final = Constraint{
            .elements_min = 2,
            .elements_max = 2,
        },
    };
};

pub const OutputTarget = struct {
    output: ?[]const u8 = null,
    @"error": ?[]const u8 = null,

    pub const starlark_module = module_name;
};

pub const Packages = struct {
    apt: ?[]const union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,
    snap: ?[]const union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .apt = Constraint{
            .element = &.{
                .elements_min = 2,
                .elements_max = 2,
            },
        },
        .snap = Constraint{
            .element = &.{
                .elements_min = 2,
                .elements_max = 2,
            },
        },
    };
};

pub const PhoneHome = struct {
    url: []const u8,
    post: ?union(enum) {
        choice: PhoneHomePost,
        list: []const PhoneHomeKey,
    } = null,
    tries: ?i64 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .url = Constraint{
            .form = .uri,
        },
    };
};

pub const PowerState = struct {
    mode: PowerStateMode,
    delay: ?union(enum) {
        integer: i64,
        choice: PowerStateDelay,
    } = null,
    message: ?[]const u8 = null,
    timeout: ?i64 = null,
    condition: ?union(enum) {
        boolean: bool,
        text: []const u8,
        list: []const []const u8,
    } = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .delay = Constraint{
            .number_min = 0,
        },
    };
};

pub const Puppet = struct {
    install: ?bool = null,
    version: ?[]const u8 = null,
    install_type: ?PuppetInstallType = null,
    collection: ?[]const u8 = null,
    aio_install_url: ?[]const u8 = null,
    cleanup: ?bool = null,
    conf_file: ?[]const u8 = null,
    ssl_dir: ?[]const u8 = null,
    csr_attributes_path: ?[]const u8 = null,
    package_name: ?[]const u8 = null,
    exec: ?bool = null,
    exec_args: ?[]const []const u8 = null,
    start_service: ?bool = null,
    conf: ?PuppetConf = null,
    csr_attributes: ?PuppetCsrAttributes = null,

    pub const starlark_module = module_name;
};

pub const PuppetConf = struct {
    main: ?Dict([]const u8, alondra.Value) = null,
    server: ?Dict([]const u8, alondra.Value) = null,
    agent: ?Dict([]const u8, alondra.Value) = null,
    user: ?Dict([]const u8, alondra.Value) = null,
    ca_cert: ?[]const u8 = null,

    pub const starlark_module = module_name;
};

pub const PuppetCsrAttributes = struct {
    custom_attributes: ?Dict([]const u8, alondra.Value) = null,
    extension_requests: ?Dict([]const u8, alondra.Value) = null,

    pub const starlark_module = module_name;
};

pub const RandomSeed = struct {
    file: ?[]const u8 = null,
    data: ?[]const u8 = null,
    encoding: ?RandomSeedEncoding = null,
    command: ?[]const []const u8 = null,
    command_required: ?bool = null,

    pub const starlark_module = module_name;
};

pub const ReportingLog = struct {
    type: ReportingLogType,
    level: ?ReportingLogLevel = null,

    pub const starlark_module = module_name;
};

pub const ReportingPrint = struct {
    type: ReportingPrintType,

    pub const starlark_module = module_name;
};

pub const ReportingWebhook = struct {
    type: ReportingWebhookType,
    endpoint: []const u8,
    consumer_key: Refused = null,
    token_key: Refused = null,
    token_secret: Refused = null,
    consumer_secret: Refused = null,
    timeout: ?f64 = null,
    retries: ?i64 = null,

    pub const starlark_module = module_name;
    pub const refusals = .{
        .consumer_key = "it holds a secret, and other people can read user data. Use an endpoint that needs no credentials",
        .token_key = "it holds a secret, and other people can read user data. Use an endpoint that needs no credentials",
        .token_secret = "it holds a secret, and other people can read user data. Use an endpoint that needs no credentials",
        .consumer_secret = "it holds a secret, and other people can read user data. Use an endpoint that needs no credentials",
    };
    pub const constraints = .{
        .endpoint = Constraint{
            .form = .uri,
        },
        .timeout = Constraint{
            .number_min = 0,
        },
        .retries = Constraint{
            .number_min = 0,
        },
    };
};

pub const ReportingHyperv = struct {
    type: ReportingHypervType,
    kvp_file_path: ?[]const u8 = null,
    event_types: ?[]const []const u8 = null,

    pub const starlark_module = module_name;
};

pub const ResolvConf = struct {
    nameservers: ?[]const []const u8 = null,
    searchdomains: ?[]const []const u8 = null,
    domain: ?[]const u8 = null,
    sortlist: ?[]const []const u8 = null,
    options: ?Dict([]const u8, alondra.Value) = null,

    pub const starlark_module = module_name;
};

pub const Rpi = struct {
    interfaces: ?RpiInterfaces = null,
    enable_usb_gadget: ?bool = null,

    pub const starlark_module = module_name;
};

pub const RpiInterfaces = struct {
    spi: ?bool = null,
    i2c: ?bool = null,
    serial: ?union(enum) {
        boolean: bool,
        rpi_serial: RpiSerial,
    } = null,
    onewire: ?bool = null,

    pub const starlark_module = module_name;
};

pub const RpiSerial = struct {
    console: ?bool = null,
    hardware: ?bool = null,

    pub const starlark_module = module_name;
};

pub const Rsyslog = struct {
    config_dir: ?[]const u8 = null,
    config_filename: ?[]const u8 = null,
    configs: ?[]const union(enum) {
        text: []const u8,
        rsyslog_config: RsyslogConfig,
    } = null,
    remotes: ?Dict([]const u8, []const u8) = null,
    service_reload_command: ?union(enum) {
        choice: RsyslogServiceReloadCommand,
        list: []const []const u8,
    } = null,
    install_rsyslog: ?bool = null,
    check_exe: ?[]const u8 = null,
    packages: ?[]const []const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .packages = Constraint{
            .is_unique = true,
        },
    };
};

pub const RsyslogConfig = struct {
    content: []const u8,
    filename: ?[]const u8 = null,

    pub const starlark_module = module_name;
};

pub const SaltMinion = struct {
    pkg_name: ?[]const u8 = null,
    service_name: ?[]const u8 = null,
    config_dir: ?[]const u8 = null,
    conf: ?Dict([]const u8, alondra.Value) = null,
    grains: ?Dict([]const u8, alondra.Value) = null,
    public_key: Refused = null,
    private_key: Refused = null,
    pki_dir: ?[]const u8 = null,

    pub const starlark_module = module_name;
    pub const refusals = .{
        .public_key = "cloud-init ignores it without private_key, which castor refuses because it is a secret. Let the minion create its key",
        .private_key = "it holds a secret, and other people can read user data. Let the minion create its key, and accept the key on the master",
    };
};

pub const Snap = struct {
    assertions: ?union(enum) {
        list: []const []const u8,
        dict: Dict([]const u8, []const u8),
    } = null,
    commands: ?union(enum) {
        list: []const union(enum) {
            text: []const u8,
            list: []const []const u8,
        },
        dict: Dict([]const u8, union(enum) {
            text: []const u8,
            list: []const []const u8,
        }),
    } = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .assertions = Constraint{
            .elements_min = 1,
            .is_unique = true,
            .entries_min = 1,
        },
        .commands = Constraint{
            .elements_min = 1,
            .entries_min = 1,
        },
    };
    pub const fields_min = 1;
};

pub const Ssh = struct {
    emit_keys_to_console: bool,

    pub const starlark_module = module_name;
};

pub const SshPublishHostkeys = struct {
    enabled: ?bool = null,
    blacklist: ?[]const []const u8 = null,

    pub const starlark_module = module_name;
};

pub const Swap = struct {
    filename: ?[]const u8 = null,
    size: ?union(enum) {
        integer: i64,
        text: []const u8,
    } = null,
    maxsize: ?union(enum) {
        integer: i64,
        text: []const u8,
    } = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .size = Constraint{
            .form = .size,
            .texts = &.{"auto"},
        },
        .maxsize = Constraint{
            .form = .size,
        },
    };
};

pub const UbuntuPro = struct {
    enable: ?[]const []const u8 = null,
    enable_beta: ?[]const []const u8 = null,
    token: Refused = null,
    features: ?UbuntuProFeatures = null,
    config: ?Dict([]const u8, alondra.Value) = null,

    pub const starlark_module = module_name;
    pub const refusals = .{
        .token = "it holds a secret, and other people can read user data. Attach the server with a command in runcmd that gets the token from a secret store",
    };
    pub const constraints = .{
        .config = Constraint{
            .settings = &.{
                .{ .key = "http_proxy", .kinds = .{
                    .text = true,
                    .none = true,
                }, .constraint = .{
                    .form = .uri,
                } },
                .{ .key = "https_proxy", .kinds = .{
                    .text = true,
                    .none = true,
                }, .constraint = .{
                    .form = .uri,
                } },
                .{ .key = "global_apt_http_proxy", .kinds = .{
                    .text = true,
                    .none = true,
                }, .constraint = .{
                    .form = .uri,
                } },
                .{ .key = "global_apt_https_proxy", .kinds = .{
                    .text = true,
                    .none = true,
                }, .constraint = .{
                    .form = .uri,
                } },
                .{ .key = "ua_apt_http_proxy", .kinds = .{
                    .text = true,
                    .none = true,
                }, .constraint = .{
                    .form = .uri,
                } },
                .{ .key = "ua_apt_https_proxy", .kinds = .{
                    .text = true,
                    .none = true,
                }, .constraint = .{
                    .form = .uri,
                } },
            },
        },
    };
};

pub const UbuntuProFeatures = struct {
    disable_auto_attach: ?bool = null,

    pub const starlark_module = module_name;
};

pub const Updates = struct {
    network: ?UpdatesNetwork = null,

    pub const starlark_module = module_name;
};

pub const UpdatesNetwork = struct {
    when: []const UpdatesNetworkWhen,

    pub const starlark_module = module_name;
};

pub const User = struct {
    name: ?[]const u8 = null,
    doas: ?[]const []const u8 = null,
    expiredate: ?[]const u8 = null,
    gecos: ?[]const u8 = null,
    groups: ?union(enum) {
        text: []const u8,
        list: []const []const u8,
    } = null,
    homedir: ?[]const u8 = null,
    inactive: ?[]const u8 = null,
    lock_passwd: ?bool = null,
    no_create_home: ?bool = null,
    no_log_init: ?bool = null,
    no_user_group: ?bool = null,
    passwd: Refused = null,
    hashed_passwd: Refused = null,
    plain_text_passwd: Refused = null,
    create_groups: ?bool = null,
    primary_group: ?[]const u8 = null,
    selinux_user: ?[]const u8 = null,
    shell: ?[]const u8 = null,
    snapuser: ?[]const u8 = null,
    ssh_authorized_keys: ?[]const []const u8 = null,
    ssh_import_id: ?[]const []const u8 = null,
    ssh_redirect_user: ?bool = null,
    system: ?bool = null,
    sudo: ?union(enum) {
        text: []const u8,
        list: []const ?[]const u8,
    } = null,
    uid: ?i64 = null,

    pub const starlark_module = module_name;
    pub const refusals = .{
        .passwd = "it holds a secret, and other people can read user data. Use ssh_authorized_keys",
        .hashed_passwd = "it holds a secret, and other people can read user data. Use ssh_authorized_keys",
        .plain_text_passwd = "it holds a secret, and other people can read user data. Use ssh_authorized_keys",
    };
    pub const constraints = .{
        .doas = Constraint{
            .elements_min = 1,
        },
        .expiredate = Constraint{
            .form = .date,
        },
        .groups = Constraint{
            .elements_min = 1,
        },
        .ssh_authorized_keys = Constraint{
            .elements_min = 1,
        },
        .ssh_import_id = Constraint{
            .elements_min = 1,
        },
    };
    pub const exactly_one_of = [_][]const u8{ "name", "snapuser" };
};

pub const VendorData = struct {
    enabled: ?bool = null,
    prefix: ?union(enum) {
        text: []const u8,
        list: []const union(enum) {
            integer: i64,
            text: []const u8,
        },
    } = null,

    pub const starlark_module = module_name;
};

pub const Wireguard = struct {
    interfaces: []const WireguardInterface,
    readinessprobe: ?[]const []const u8 = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .interfaces = Constraint{
            .elements_min = 1,
        },
        .readinessprobe = Constraint{
            .is_unique = true,
        },
    };
};

pub const WireguardInterface = struct {
    name: []const u8,
    config_path: []const u8,
    content: []const u8,

    pub const starlark_module = module_name;
};

pub const WriteFile = struct {
    path: []const u8,
    content: ?[]const u8 = null,
    source: ?WriteFileSource = null,
    owner: ?[]const u8 = null,
    permissions: ?[]const u8 = null,
    encoding: ?WriteFileEncoding = null,
    append: ?bool = null,
    @"defer": ?bool = null,

    pub const starlark_module = module_name;
};

pub const WriteFileSource = struct {
    uri: []const u8,
    headers: ?Dict([]const u8, []const u8) = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .uri = Constraint{
            .form = .uri,
        },
    };
};

pub const Zypper = struct {
    repos: ?[]const Dict([]const u8, alondra.Value) = null,
    config: ?Dict([]const u8, alondra.Value) = null,

    pub const starlark_module = module_name;
    pub const constraints = .{
        .repos = Constraint{
            .elements_min = 1,
            .element = &.{
                .settings = &.{
                    .{ .key = "id", .kinds = .{
                        .text = true,
                    }, .is_required = true },
                    .{ .key = "baseurl", .kinds = .{
                        .text = true,
                    }, .constraint = .{
                        .form = .uri,
                    }, .is_required = true },
                },
            },
        },
    };
    pub const fields_min = 1;
};

pub const AptPipelining = enum {
    os,

    pub const starlark_module = module_name;
};

pub const ByobuByDefault = enum {
    @"enable-system",
    @"enable-user",
    @"disable-system",
    @"disable-user",
    enable,
    disable,
    user,
    system,

    pub const starlark_module = module_name;
};

pub const Module = enum {
    ansible,
    @"apk-configure",
    apk_configure,
    @"apt-configure",
    apt_configure,
    @"apt-pipelining",
    apt_pipelining,
    bootcmd,
    byobu,
    @"ca-certs",
    ca_certs,
    chef,
    @"disable-ec2-metadata",
    disable_ec2_metadata,
    @"disk-setup",
    disk_setup,
    fan,
    @"final-message",
    final_message,
    growpart,
    @"grub-dpkg",
    grub_dpkg,
    @"install-hotplug",
    install_hotplug,
    keyboard,
    @"keys-to-console",
    keys_to_console,
    landscape,
    locale,
    lxd,
    mcollective,
    mounts,
    ntp,
    @"package-update-upgrade-install",
    package_update_upgrade_install,
    @"phone-home",
    phone_home,
    @"power-state-change",
    power_state_change,
    puppet,
    raspberry_pi,
    @"reset-rmc",
    reset_rmc,
    resizefs,
    @"resolv-conf",
    resolv_conf,
    @"rh-subscription",
    rh_subscription,
    rsyslog,
    runcmd,
    @"salt-minion",
    salt_minion,
    @"scripts-per-boot",
    scripts_per_boot,
    @"scripts-per-instance",
    scripts_per_instance,
    @"scripts-per-once",
    scripts_per_once,
    @"scripts-user",
    scripts_user,
    @"scripts-vendor",
    scripts_vendor,
    @"seed-random",
    seed_random,
    @"set-hostname",
    set_hostname,
    @"set-passwords",
    set_passwords,
    snap,
    spacewalk,
    ssh,
    @"ssh-authkey-fingerprints",
    ssh_authkey_fingerprints,
    @"ssh-import-id",
    ssh_import_id,
    timezone,
    @"ubuntu-advantage",
    ubuntu_advantage,
    @"ubuntu-autoinstall",
    ubuntu_autoinstall,
    @"ubuntu-drivers",
    ubuntu_drivers,
    ubuntu_pro,
    @"update-etc-hosts",
    update_etc_hosts,
    @"update-hostname",
    update_hostname,
    @"users-groups",
    users_groups,
    wireguard,
    @"write-files",
    write_files,
    @"write-files-deferred",
    write_files_deferred,
    @"yum-add-repo",
    yum_add_repo,
    @"zypper-add-repo",
    zypper_add_repo,

    pub const starlark_module = module_name;
};

pub const ManageEtcHosts = enum {
    localhost,

    pub const starlark_module = module_name;
};

pub const ResizeRootfs = enum {
    noblock,

    pub const starlark_module = module_name;
};

pub const SshKeyType = enum {
    ecdsa,
    ed25519,
    rsa,

    pub const starlark_module = module_name;
};

pub const AnsibleInstallMethod = enum {
    distro,
    pip,

    pub const starlark_module = module_name;
};

pub const ChefInstallType = enum {
    packages,
    gems,
    omnibus,

    pub const starlark_module = module_name;
};

pub const ChefLicense = enum {
    accept,
    @"accept-silent",
    @"accept-no-persist",

    pub const starlark_module = module_name;
};

pub const DiskSetupTableType = enum {
    mbr,
    gpt,

    pub const starlark_module = module_name;
};

pub const DiskSetupLayout = enum {
    remove,

    pub const starlark_module = module_name;
};

pub const FsSetupPartition = enum {
    auto,
    any,
    none,

    pub const starlark_module = module_name;
};

pub const GrowpartMode = enum {
    auto,
    growpart,
    gpart,
    off,

    pub const starlark_module = module_name;
};

pub const LxdInitStorageBackend = enum {
    zfs,
    dir,
    lvm,
    btrfs,

    pub const starlark_module = module_name;
};

pub const LxdBridgeMode = enum {
    none,
    existing,
    new,

    pub const starlark_module = module_name;
};

pub const MergeStepName = enum {
    list,
    dict,
    str,

    pub const starlark_module = module_name;
};

pub const MergeStepSettings = enum {
    allow_delete,
    no_replace,
    replace,
    append,
    prepend,
    recurse_dict,
    recurse_list,
    recurse_array,
    recurse_str,

    pub const starlark_module = module_name;
};

pub const PhoneHomePost = enum {
    all,

    pub const starlark_module = module_name;
};

pub const PhoneHomeKey = enum {
    pub_key_rsa,
    pub_key_ecdsa,
    pub_key_ed25519,
    instance_id,
    hostname,
    fqdn,

    pub const starlark_module = module_name;
};

pub const PowerStateMode = enum {
    poweroff,
    reboot,
    halt,

    pub const starlark_module = module_name;
};

pub const PowerStateDelay = enum {
    now,

    pub const starlark_module = module_name;
};

pub const PuppetInstallType = enum {
    packages,
    aio,

    pub const starlark_module = module_name;
};

pub const RandomSeedEncoding = enum {
    raw,
    base64,
    b64,
    gzip,
    gz,

    pub const starlark_module = module_name;
};

pub const ReportingLogType = enum {
    log,

    pub const starlark_module = module_name;
};

pub const ReportingLogLevel = enum {
    DEBUG,
    INFO,
    WARN,
    ERROR,
    FATAL,

    pub const starlark_module = module_name;
};

pub const ReportingPrintType = enum {
    print,

    pub const starlark_module = module_name;
};

pub const ReportingWebhookType = enum {
    webhook,

    pub const starlark_module = module_name;
};

pub const ReportingHypervType = enum {
    hyperv,

    pub const starlark_module = module_name;
};

pub const RsyslogServiceReloadCommand = enum {
    auto,

    pub const starlark_module = module_name;
};

pub const UpdatesNetworkWhen = enum {
    @"boot-new-instance",
    @"boot-legacy",
    boot,
    hotplug,

    pub const starlark_module = module_name;
};

pub const WriteFileEncoding = enum {
    gz,
    gzip,
    @"gz+base64",
    @"gzip+base64",
    @"gz+b64",
    @"gzip+b64",
    b64,
    base64,
    @"text/plain",

    pub const starlark_module = module_name;
};

/// The types of the module `cloud_init`. The arguments of `cloud_config` itself are those of `CloudConfig`.
pub const module_types = .{
    Ansible,
    AnsibleController,
    AnsibleRepository,
    AnsibleRun,
    AnsibleGalaxy,
    AnsiblePull,
    ApkRepos,
    ApkAlpineRepo,
    Apt,
    AptMirror,
    AptSource,
    CaCerts,
    Chef,
    DiskSetup,
    Drivers,
    DriversNvidia,
    Fan,
    FsSetup,
    Growpart,
    GrubDpkg,
    Keyboard,
    Landscape,
    Lxd,
    LxdInit,
    LxdBridge,
    Mcollective,
    MergeStep,
    Ntp,
    NtpConfig,
    Output,
    OutputTarget,
    Packages,
    PhoneHome,
    PowerState,
    Puppet,
    PuppetConf,
    PuppetCsrAttributes,
    RandomSeed,
    ReportingLog,
    ReportingPrint,
    ReportingWebhook,
    ReportingHyperv,
    ResolvConf,
    Rpi,
    RpiInterfaces,
    RpiSerial,
    Rsyslog,
    RsyslogConfig,
    SaltMinion,
    Snap,
    Ssh,
    SshPublishHostkeys,
    Swap,
    UbuntuPro,
    UbuntuProFeatures,
    Updates,
    UpdatesNetwork,
    User,
    VendorData,
    Wireguard,
    WireguardInterface,
    WriteFile,
    WriteFileSource,
    Zypper,
    AptPipelining,
    ByobuByDefault,
    Module,
    ManageEtcHosts,
    ResizeRootfs,
    SshKeyType,
    AnsibleInstallMethod,
    ChefInstallType,
    ChefLicense,
    DiskSetupTableType,
    DiskSetupLayout,
    FsSetupPartition,
    GrowpartMode,
    LxdInitStorageBackend,
    LxdBridgeMode,
    MergeStepName,
    MergeStepSettings,
    PhoneHomePost,
    PhoneHomeKey,
    PowerStateMode,
    PowerStateDelay,
    PuppetInstallType,
    RandomSeedEncoding,
    ReportingLogType,
    ReportingLogLevel,
    ReportingPrintType,
    ReportingWebhookType,
    ReportingHypervType,
    RsyslogServiceReloadCommand,
    UpdatesNetworkWhen,
    WriteFileEncoding,
};
