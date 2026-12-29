//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
pub const service_metadata = struct {
    /// The first part of the host. It is also the name of the service in a signature.
    pub const endpoint_prefix = "ec2";
    pub const api_version = "2016-11-15";
    /// The word before the number of a list element, as in `Tags.member.1.Key`.
    pub const list_member_name = null;
};

pub const AttachInternetGateway = struct {
    dry_run: ?bool = null,
    internet_gateway_id: []const u8,
    vpc_id: []const u8,

    pub const service = service_metadata;
    pub const action = "AttachInternetGateway";
};

pub const CreateInternetGateway = struct {
    tag_specifications: []const TagSpecification = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateInternetGateway";
};

pub const CreateSubnet = struct {
    tag_specifications: []const TagSpecification = &.{},
    availability_zone: ?[]const u8 = null,
    availability_zone_id: ?[]const u8 = null,
    cidr_block: ?[]const u8 = null,
    ipv6_cidr_block: ?[]const u8 = null,
    outpost_arn: ?[]const u8 = null,
    vpc_id: []const u8,
    ipv6_native: ?bool = null,
    ipv4_ipam_pool_id: ?[]const u8 = null,
    ipv4_netmask_length: ?i32 = null,
    ipv6_ipam_pool_id: ?[]const u8 = null,
    ipv6_netmask_length: ?i32 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateSubnet";
};

pub const CreateTags = struct {
    dry_run: ?bool = null,
    resources: []const []const u8,
    tags: []const Tag,

    pub const query_names = .{
        .resources = "ResourceId",
        .tags = "Tag",
    };

    pub const service = service_metadata;
    pub const action = "CreateTags";
};

pub const CreateVpc = struct {
    cidr_block: ?[]const u8 = null,
    ipv6_pool: ?[]const u8 = null,
    ipv6_cidr_block: ?[]const u8 = null,
    ipv4_ipam_pool_id: ?[]const u8 = null,
    ipv4_netmask_length: ?i32 = null,
    ipv6_ipam_pool_id: ?[]const u8 = null,
    ipv6_netmask_length: ?i32 = null,
    ipv6_cidr_block_network_border_group: ?[]const u8 = null,
    vpc_encryption_control: ?VpcEncryptionControlConfiguration = null,
    tag_specifications: []const TagSpecification = &.{},
    dry_run: ?bool = null,
    instance_tenancy: ?Tenancy = null,
    amazon_provided_ipv6_cidr_block: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateVpc";
};

pub const DescribeAvailabilityZones = struct {
    zone_names: []const []const u8 = &.{},
    zone_ids: []const []const u8 = &.{},
    all_availability_zones: ?bool = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .zone_names = "ZoneName",
        .zone_ids = "ZoneId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeAvailabilityZones";
};

pub const DescribeInstanceTypeOfferings = struct {
    dry_run: ?bool = null,
    location_type: ?LocationType = null,
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeInstanceTypeOfferings";
};

pub const DescribeInternetGateways = struct {
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    internet_gateway_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},

    pub const query_names = .{
        .internet_gateway_ids = "InternetGatewayId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeInternetGateways";
};

pub const DescribeSubnets = struct {
    filters: []const Filter = &.{},
    subnet_ids: []const []const u8 = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
        .subnet_ids = "SubnetId",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeSubnets";
};

pub const DescribeVpcAttribute = struct {
    attribute: VpcAttributeName,
    vpc_id: []const u8,
    dry_run: ?bool = null,

    pub const service = service_metadata;
    pub const action = "DescribeVpcAttribute";
};

pub const DescribeVpcs = struct {
    filters: []const Filter = &.{},
    vpc_ids: []const []const u8 = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
        .vpc_ids = "VpcId",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpcs";
};

pub const ModifySubnetAttribute = struct {
    subnet_id: []const u8,
    attribute: union(enum) {
        assign_ipv6_address_on_creation: AttributeBooleanValue,
        map_public_ip_on_launch: AttributeBooleanValue,
        enable_dns64: AttributeBooleanValue,
        private_dns_hostname_type_on_launch: HostnameType,
        enable_resource_name_dns_a_record_on_launch: AttributeBooleanValue,
        enable_resource_name_dns_aaaa_record_on_launch: AttributeBooleanValue,
        enable_lni_at_device_index: i32,
        disable_lni_at_device_index: AttributeBooleanValue,

        pub const query_names = .{
            .enable_resource_name_dns_aaaa_record_on_launch = "EnableResourceNameDnsAAAARecordOnLaunch",
        };
    },

    pub const service = service_metadata;
    pub const action = "ModifySubnetAttribute";
};

pub const ModifyVpcAttribute = struct {
    vpc_id: []const u8,
    attribute: union(enum) {
        enable_dns_hostnames: AttributeBooleanValue,
        enable_dns_support: AttributeBooleanValue,
        enable_network_address_usage_metrics: AttributeBooleanValue,
    },

    pub const service = service_metadata;
    pub const action = "ModifyVpcAttribute";
};

pub const TagSpecification = struct {
    resource_type: ResourceType,
    tags: []const Tag,

    pub const query_names = .{
        .tags = "Tag",
    };
};

pub const Tag = struct {
    key: []const u8,
    value: ?[]const u8 = null,
};

pub const VpcEncryptionControlConfiguration = struct {
    mode: VpcEncryptionControlMode,
    internet_gateway_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    egress_only_internet_gateway_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    nat_gateway_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    virtual_private_gateway_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    vpc_peering_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    lambda_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    vpc_lattice_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    elastic_file_system_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    global_accelerator_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
    api_gateway_v2_exclusion: ?VpcEncryptionControlExclusionStateInput = null,
};

pub const Tenancy = enum {
    default,
    dedicated,
    host,
};

pub const Filter = struct {
    name: []const u8,
    values: []const []const u8,

    pub const query_names = .{
        .values = "Value",
    };
};

pub const LocationType = enum {
    region,
    @"availability-zone",
    @"availability-zone-id",
    outpost,
};

pub const VpcAttributeName = enum {
    enableDnsSupport,
    enableDnsHostnames,
    enableNetworkAddressUsageMetrics,
};

pub const AttributeBooleanValue = struct {
    value: bool,
};

pub const HostnameType = enum {
    @"ip-name",
    @"resource-name",
};

pub const ResourceType = enum {
    @"capacity-reservation",
    @"client-vpn-endpoint",
    @"customer-gateway",
    @"carrier-gateway",
    @"coip-pool",
    @"declarative-policies-report",
    @"dedicated-host",
    @"dhcp-options",
    @"egress-only-internet-gateway",
    @"elastic-ip",
    @"elastic-gpu",
    @"export-image-task",
    @"export-instance-task",
    @"fca-policy",
    fleet,
    @"fpga-image",
    @"host-reservation",
    image,
    @"image-usage-report",
    @"import-image-task",
    @"import-snapshot-task",
    instance,
    @"instance-event-window",
    @"internet-gateway",
    ipam,
    @"ipam-pool",
    @"ipam-scope",
    @"ipv4pool-ec2",
    @"ipv6pool-ec2",
    @"key-pair",
    @"launch-template",
    @"local-gateway",
    @"local-gateway-route-table",
    @"local-gateway-virtual-interface",
    @"local-gateway-virtual-interface-group",
    @"local-gateway-route-table-vpc-association",
    @"local-gateway-route-table-virtual-interface-group-association",
    natgateway,
    @"network-acl",
    @"network-interface",
    @"network-insights-analysis",
    @"network-insights-path",
    @"network-insights-access-scope",
    @"network-insights-access-scope-analysis",
    @"outpost-lag",
    @"placement-group",
    @"prefix-list",
    @"replace-root-volume-task",
    @"reserved-instances",
    @"route-table",
    @"security-group",
    @"security-group-rule",
    @"service-link-virtual-interface",
    snapshot,
    @"spot-fleet-request",
    @"spot-instances-request",
    subnet,
    @"subnet-cidr-reservation",
    @"traffic-mirror-filter",
    @"traffic-mirror-session",
    @"traffic-mirror-target",
    @"transit-gateway",
    @"transit-gateway-attachment",
    @"transit-gateway-connect-peer",
    @"transit-gateway-multicast-domain",
    @"transit-gateway-policy-table",
    @"transit-gateway-metering-policy",
    @"transit-gateway-route-table",
    @"transit-gateway-route-table-announcement",
    volume,
    vpc,
    @"vpc-endpoint",
    @"vpc-endpoint-connection",
    @"vpc-endpoint-service",
    @"vpc-endpoint-service-permission",
    @"vpc-peering-connection",
    @"vpn-connection",
    @"vpn-gateway",
    @"vpc-flow-log",
    @"capacity-reservation-fleet",
    @"traffic-mirror-filter-rule",
    @"vpc-endpoint-connection-device-type",
    @"verified-access-instance",
    @"verified-access-group",
    @"verified-access-endpoint",
    @"verified-access-policy",
    @"verified-access-trust-provider",
    @"vpn-connection-device-type",
    @"vpc-block-public-access-exclusion",
    @"vpc-encryption-control",
    @"route-server",
    @"route-server-endpoint",
    @"route-server-peer",
    @"ipam-resource-discovery",
    @"ipam-resource-discovery-association",
    @"instance-connect-endpoint",
    @"verified-access-endpoint-target",
    @"ipam-external-resource-verification-token",
    @"capacity-block",
    @"mac-modification-task",
    @"ipam-prefix-list-resolver",
    @"ipam-policy",
    @"ipam-prefix-list-resolver-target",
    @"ipam-internet-registry-association",
    @"secondary-interface",
    @"secondary-network",
    @"secondary-subnet",
    @"capacity-manager-data-export",
    @"vpn-concentrator",
    @"ipam-pool-allocation",
    @"capacity-reservation-cancellation-quote",
    @"application-status-check",
    @"capacity-reservation-modification-quote",
    @"secondary-network-acl",
    @"secondary-network-acl-association",
    @"metric-category",
    @"virtual-edge-network-gateway",
    @"virtual-edge-network-gateway-route-table",
    @"virtual-edge-network-gateway-route-table-association",
    @"virtual-edge-network-route-server-peer",
};

pub const VpcEncryptionControlMode = enum {
    monitor,
    enforce,
};

pub const VpcEncryptionControlExclusionStateInput = enum {
    enable,
    disable,
};
