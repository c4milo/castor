//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const outputs = @import("outputs.zig");
const Blob = @import("../blob.zig").Blob;

pub const service_metadata = struct {
    /// The first part of the host. It is also the name of the service in a signature.
    pub const endpoint_prefix = "ec2";
    pub const api_version = "2016-11-15";
    /// The word before the number of a list element, as in `Tags.member.1.Key`.
    pub const list_member_name: ?[]const u8 = null;
};

pub const AllocateAddress = struct {
    tag_specifications: []const TagSpecification = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "AllocateAddress";
    pub const Output = outputs.AllocateAddressResult;
};

pub const AssociateAddress = struct {
    allocation_id: []const u8,
    dry_run: ?bool = null,
    allow_reassociation: bool,
    target: union(enum) {
        instance_id: []const u8,
        network_interface_id: []const u8,
    },

    pub const service = service_metadata;
    pub const action = "AssociateAddress";
    pub const Output = outputs.AssociateAddressResult;
};

pub const AssociateRouteTable = struct {
    dry_run: ?bool = null,
    subnet_id: []const u8,
    route_table_id: []const u8,

    pub const service = service_metadata;
    pub const action = "AssociateRouteTable";
    pub const Output = outputs.AssociateRouteTableResult;
};

pub const AttachInternetGateway = struct {
    dry_run: ?bool = null,
    internet_gateway_id: []const u8,
    vpc_id: []const u8,

    pub const service = service_metadata;
    pub const action = "AttachInternetGateway";
    pub const Output = void;
};

pub const AttachNetworkInterface = struct {
    dry_run: ?bool = null,
    network_interface_id: []const u8,
    instance_id: []const u8,
    device_index: i32,

    pub const service = service_metadata;
    pub const action = "AttachNetworkInterface";
    pub const Output = outputs.AttachNetworkInterfaceResult;
};

pub const AttachVolume = struct {
    device: []const u8,
    instance_id: []const u8,
    volume_id: []const u8,
    dry_run: ?bool = null,

    pub const service = service_metadata;
    pub const action = "AttachVolume";
    pub const Output = outputs.VolumeAttachment;
};

pub const AuthorizeSecurityGroupEgress = struct {
    dry_run: ?bool = null,
    group_id: []const u8,
    ip_permissions: []const IpPermission,

    pub const service = service_metadata;
    pub const action = "AuthorizeSecurityGroupEgress";
    pub const Output = outputs.AuthorizeSecurityGroupEgressResult;
};

pub const AuthorizeSecurityGroupIngress = struct {
    group_id: []const u8,
    ip_permissions: []const IpPermission,
    dry_run: ?bool = null,

    pub const service = service_metadata;
    pub const action = "AuthorizeSecurityGroupIngress";
    pub const Output = outputs.AuthorizeSecurityGroupIngressResult;
};

pub const CreateInternetGateway = struct {
    tag_specifications: []const TagSpecification = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateInternetGateway";
    pub const Output = outputs.CreateInternetGatewayResult;
};

pub const CreateLaunchTemplate = struct {
    dry_run: ?bool = null,
    client_token: []const u8,
    launch_template_name: []const u8,
    launch_template_data: RequestLaunchTemplateData,
    tag_specifications: []const TagSpecification = &.{},

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateLaunchTemplate";
    pub const Output = outputs.CreateLaunchTemplateResult;
};

pub const CreateLaunchTemplateVersion = struct {
    dry_run: ?bool = null,
    client_token: []const u8,
    launch_template_id: []const u8,
    launch_template_data: RequestLaunchTemplateData,

    pub const service = service_metadata;
    pub const action = "CreateLaunchTemplateVersion";
    pub const Output = outputs.CreateLaunchTemplateVersionResult;
};

pub const CreateNatGateway = struct {
    allocation_id: []const u8,
    client_token: []const u8,
    dry_run: ?bool = null,
    subnet_id: []const u8,
    tag_specifications: []const TagSpecification = &.{},

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateNatGateway";
    pub const Output = outputs.CreateNatGatewayResult;
};

pub const CreateNetworkInterface = struct {
    tag_specifications: []const TagSpecification = &.{},
    client_token: []const u8,
    subnet_id: []const u8,
    description: ?[]const u8 = null,
    private_ip_address: ?[]const u8 = null,
    groups: []const []const u8,
    dry_run: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
        .groups = "SecurityGroupId",
    };

    pub const service = service_metadata;
    pub const action = "CreateNetworkInterface";
    pub const Output = outputs.CreateNetworkInterfaceResult;
};

pub const CreateRoute = struct {
    dry_run: ?bool = null,
    route_table_id: []const u8,
    destination_cidr_block: []const u8,
    target: union(enum) {
        gateway_id: []const u8,
        nat_gateway_id: []const u8,
    },

    pub const service = service_metadata;
    pub const action = "CreateRoute";
    pub const Output = outputs.CreateRouteResult;
};

pub const CreateRouteTable = struct {
    tag_specifications: []const TagSpecification = &.{},
    client_token: []const u8,
    dry_run: ?bool = null,
    vpc_id: []const u8,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateRouteTable";
    pub const Output = outputs.CreateRouteTableResult;
};

pub const CreateSecurityGroup = struct {
    description: []const u8,
    group_name: []const u8,
    vpc_id: []const u8,
    tag_specifications: []const TagSpecification = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .description = "GroupDescription",
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateSecurityGroup";
    pub const Output = outputs.CreateSecurityGroupResult;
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
    pub const Output = outputs.CreateSubnetResult;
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
    pub const Output = void;
};

pub const CreateVolume = struct {
    availability_zone: []const u8,
    encrypted: bool,
    iops: ?i32 = null,
    size: i32,
    volume_type: VolumeType,
    tag_specifications: []const TagSpecification = &.{},
    throughput: ?i32 = null,
    client_token: []const u8,
    dry_run: ?bool = null,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateVolume";
    pub const Output = outputs.Volume;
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
    pub const Output = outputs.CreateVpcResult;
};

pub const CreateVpcEndpoint = struct {
    dry_run: ?bool = null,
    vpc_id: []const u8,
    service_name: []const u8,
    route_table_ids: []const []const u8,
    client_token: []const u8,
    tag_specifications: []const TagSpecification = &.{},

    pub const query_names = .{
        .route_table_ids = "RouteTableId",
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "CreateVpcEndpoint";
    pub const Output = outputs.CreateVpcEndpointResult;
};

pub const DescribeAddresses = struct {
    public_ips: []const []const u8 = &.{},
    dry_run: ?bool = null,
    filters: []const Filter = &.{},
    allocation_ids: []const []const u8 = &.{},

    pub const query_names = .{
        .public_ips = "PublicIp",
        .filters = "Filter",
        .allocation_ids = "AllocationId",
    };

    pub const service = service_metadata;
    pub const action = "DescribeAddresses";
    pub const Output = outputs.DescribeAddressesResult;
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
    pub const Output = outputs.DescribeAvailabilityZonesResult;
};

pub const DescribeCustomerGateways = struct {
    customer_gateway_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .customer_gateway_ids = "CustomerGatewayId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeCustomerGateways";
    pub const Output = outputs.DescribeCustomerGatewaysResult;
};

pub const DescribeDhcpOptions = struct {
    dhcp_options_ids: []const []const u8 = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .dhcp_options_ids = "DhcpOptionsId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeDhcpOptions";
    pub const Output = outputs.DescribeDhcpOptionsResult;
};

pub const DescribeEgressOnlyInternetGateways = struct {
    dry_run: ?bool = null,
    egress_only_internet_gateway_ids: []const []const u8 = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .egress_only_internet_gateway_ids = "EgressOnlyInternetGatewayId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 255 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeEgressOnlyInternetGateways";
    pub const Output = outputs.DescribeEgressOnlyInternetGatewaysResult;
};

pub const DescribeFlowLogs = struct {
    dry_run: ?bool = null,
    filter: []const Filter = &.{},
    flow_log_ids: []const []const u8 = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .flow_log_ids = "FlowLogId",
    };

    pub const service = service_metadata;
    pub const action = "DescribeFlowLogs";
    pub const Output = outputs.DescribeFlowLogsResult;
};

pub const DescribeImages = struct {
    executable_users: []const []const u8 = &.{},
    image_ids: []const []const u8 = &.{},
    owners: []const []const u8 = &.{},
    include_deprecated: ?bool = null,
    include_disabled: ?bool = null,
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .executable_users = "ExecutableBy",
        .image_ids = "ImageId",
        .owners = "Owner",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeImages";
    pub const Output = outputs.DescribeImagesResult;
};

pub const DescribeInstanceAttribute = struct {
    dry_run: ?bool = null,
    instance_id: []const u8,
    attribute: InstanceAttributeName,

    pub const service = service_metadata;
    pub const action = "DescribeInstanceAttribute";
    pub const Output = outputs.InstanceAttribute;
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
    pub const Output = outputs.DescribeInstanceTypeOfferingsResult;
};

pub const DescribeInstanceTypes = struct {
    dry_run: ?bool = null,
    instance_types: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    include_unsupported_in_region: ?bool = null,

    pub const query_names = .{
        .instance_types = "InstanceType",
        .filters = "Filter",
    };

    pub const constraints = .{
        .instance_types = .{ .min = 0, .max = 100 },
        .max_results = .{ .min = 5, .max = 100 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeInstanceTypes";
    pub const Output = outputs.DescribeInstanceTypesResult;
};

pub const DescribeInstances = struct {
    instance_ids: []const []const u8 = &.{},
    include_managed_resources: ?bool = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,

    pub const query_names = .{
        .instance_ids = "InstanceId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeInstances";
    pub const Output = outputs.DescribeInstancesResult;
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
    pub const Output = outputs.DescribeInternetGatewaysResult;
};

pub const DescribeLaunchTemplateVersions = struct {
    dry_run: ?bool = null,
    launch_template_id: ?[]const u8 = null,
    launch_template_name: ?[]const u8 = null,
    versions: []const []const u8 = &.{},
    min_version: ?[]const u8 = null,
    max_version: ?[]const u8 = null,
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    filters: []const Filter = &.{},
    resolve_alias: ?bool = null,
    include_managed_resources: ?bool = null,

    pub const query_names = .{
        .versions = "LaunchTemplateVersion",
        .filters = "Filter",
    };

    pub const constraints = .{
        .launch_template_name = .{ .min = 3, .max = 128 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeLaunchTemplateVersions";
    pub const Output = outputs.DescribeLaunchTemplateVersionsResult;
};

pub const DescribeLaunchTemplates = struct {
    dry_run: ?bool = null,
    launch_template_ids: []const []const u8 = &.{},
    launch_template_names: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    include_managed_resources: ?bool = null,

    pub const query_names = .{
        .launch_template_ids = "LaunchTemplateId",
        .launch_template_names = "LaunchTemplateName",
        .filters = "Filter",
    };

    pub const constraints = .{
        .launch_template_names = .{ .element = .{ .min = 3, .max = 128 } },
        .max_results = .{ .min = 1, .max = 200 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeLaunchTemplates";
    pub const Output = outputs.DescribeLaunchTemplatesResult;
};

pub const DescribeManagedPrefixLists = struct {
    dry_run: ?bool = null,
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    prefix_list_ids: []const []const u8 = &.{},

    pub const query_names = .{
        .filters = "Filter",
        .prefix_list_ids = "PrefixListId",
    };

    pub const constraints = .{
        .max_results = .{ .min = 1, .max = 100 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeManagedPrefixLists";
    pub const Output = outputs.DescribeManagedPrefixListsResult;
};

pub const DescribeNatGateways = struct {
    dry_run: ?bool = null,
    filter: []const Filter = &.{},
    max_results: ?i32 = null,
    nat_gateway_ids: []const []const u8 = &.{},
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .nat_gateway_ids = "NatGatewayId",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeNatGateways";
    pub const Output = outputs.DescribeNatGatewaysResult;
};

pub const DescribeNetworkAcls = struct {
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    network_acl_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},

    pub const query_names = .{
        .network_acl_ids = "NetworkAclId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeNetworkAcls";
    pub const Output = outputs.DescribeNetworkAclsResult;
};

pub const DescribeNetworkInterfaces = struct {
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    include_managed_resources: ?bool = null,
    dry_run: ?bool = null,
    network_interface_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},

    pub const query_names = .{
        .network_interface_ids = "NetworkInterfaceId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeNetworkInterfaces";
    pub const Output = outputs.DescribeNetworkInterfacesResult;
};

pub const DescribeRegions = struct {
    region_names: []const []const u8 = &.{},
    all_regions: ?bool = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .region_names = "RegionName",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeRegions";
    pub const Output = outputs.DescribeRegionsResult;
};

pub const DescribeRouteTables = struct {
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    route_table_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},

    pub const query_names = .{
        .route_table_ids = "RouteTableId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 100 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeRouteTables";
    pub const Output = outputs.DescribeRouteTablesResult;
};

pub const DescribeSecurityGroupRules = struct {
    filters: []const Filter = &.{},
    security_group_rule_ids: []const []const u8 = &.{},
    dry_run: ?bool = null,
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,

    pub const query_names = .{
        .filters = "Filter",
        .security_group_rule_ids = "SecurityGroupRuleId",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeSecurityGroupRules";
    pub const Output = outputs.DescribeSecurityGroupRulesResult;
};

pub const DescribeSecurityGroups = struct {
    group_ids: []const []const u8 = &.{},
    group_names: []const []const u8 = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .group_ids = "GroupId",
        .group_names = "GroupName",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeSecurityGroups";
    pub const Output = outputs.DescribeSecurityGroupsResult;
};

pub const DescribeSnapshots = struct {
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    owner_ids: []const []const u8 = &.{},
    restorable_by_user_ids: []const []const u8 = &.{},
    snapshot_ids: []const []const u8 = &.{},
    dry_run: ?bool = null,
    filters: []const Filter = &.{},

    pub const query_names = .{
        .owner_ids = "Owner",
        .restorable_by_user_ids = "RestorableBy",
        .snapshot_ids = "SnapshotId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeSnapshots";
    pub const Output = outputs.DescribeSnapshotsResult;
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
    pub const Output = outputs.DescribeSubnetsResult;
};

pub const DescribeTags = struct {
    dry_run: ?bool = null,
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeTags";
    pub const Output = outputs.DescribeTagsResult;
};

pub const DescribeTransitGatewayAttachments = struct {
    transit_gateway_attachment_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeTransitGatewayAttachments";
    pub const Output = outputs.DescribeTransitGatewayAttachmentsResult;
};

pub const DescribeTransitGatewayRouteTables = struct {
    transit_gateway_route_table_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeTransitGatewayRouteTables";
    pub const Output = outputs.DescribeTransitGatewayRouteTablesResult;
};

pub const DescribeTransitGatewayVpcAttachments = struct {
    transit_gateway_attachment_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeTransitGatewayVpcAttachments";
    pub const Output = outputs.DescribeTransitGatewayVpcAttachmentsResult;
};

pub const DescribeTransitGateways = struct {
    transit_gateway_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeTransitGateways";
    pub const Output = outputs.DescribeTransitGatewaysResult;
};

pub const DescribeVolumes = struct {
    volume_ids: []const []const u8 = &.{},
    include_managed_resources: ?bool = null,
    dry_run: ?bool = null,
    filters: []const Filter = &.{},
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,

    pub const query_names = .{
        .volume_ids = "VolumeId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeVolumes";
    pub const Output = outputs.DescribeVolumesResult;
};

pub const DescribeVpcAttribute = struct {
    attribute: VpcAttributeName,
    vpc_id: []const u8,
    dry_run: ?bool = null,

    pub const service = service_metadata;
    pub const action = "DescribeVpcAttribute";
    pub const Output = outputs.DescribeVpcAttributeResult;
};

pub const DescribeVpcEndpointServiceConfigurations = struct {
    dry_run: ?bool = null,
    service_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .service_ids = "ServiceId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpcEndpointServiceConfigurations";
    pub const Output = outputs.DescribeVpcEndpointServiceConfigurationsResult;
};

pub const DescribeVpcEndpointServicePermissions = struct {
    dry_run: ?bool = null,
    service_id: []const u8,
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpcEndpointServicePermissions";
    pub const Output = outputs.DescribeVpcEndpointServicePermissionsResult;
};

pub const DescribeVpcEndpoints = struct {
    dry_run: ?bool = null,
    vpc_endpoint_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .vpc_endpoint_ids = "VpcEndpointId",
        .filters = "Filter",
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpcEndpoints";
    pub const Output = outputs.DescribeVpcEndpointsResult;
};

pub const DescribeVpcPeeringConnections = struct {
    next_token: ?[]const u8 = null,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    vpc_peering_connection_ids: []const []const u8 = &.{},
    filters: []const Filter = &.{},

    pub const query_names = .{
        .vpc_peering_connection_ids = "VpcPeeringConnectionId",
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpcPeeringConnections";
    pub const Output = outputs.DescribeVpcPeeringConnectionsResult;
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
    pub const Output = outputs.DescribeVpcsResult;
};

pub const DescribeVpnConnections = struct {
    filters: []const Filter = &.{},
    vpn_connection_ids: []const []const u8 = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
        .vpn_connection_ids = "VpnConnectionId",
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpnConnections";
    pub const Output = outputs.DescribeVpnConnectionsResult;
};

pub const DescribeVpnGateways = struct {
    filters: []const Filter = &.{},
    vpn_gateway_ids: []const []const u8 = &.{},
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
        .vpn_gateway_ids = "VpnGatewayId",
    };

    pub const service = service_metadata;
    pub const action = "DescribeVpnGateways";
    pub const Output = outputs.DescribeVpnGatewaysResult;
};

pub const GetManagedPrefixListEntries = struct {
    dry_run: ?bool = null,
    prefix_list_id: []const u8,
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,

    pub const constraints = .{
        .max_results = .{ .min = 1, .max = 100 },
    };

    pub const service = service_metadata;
    pub const action = "GetManagedPrefixListEntries";
    pub const Output = outputs.GetManagedPrefixListEntriesResult;
};

pub const GetTransitGatewayRouteTablePropagations = struct {
    transit_gateway_route_table_id: []const u8,
    filters: []const Filter = &.{},
    max_results: ?i32 = null,
    next_token: ?[]const u8 = null,
    dry_run: ?bool = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "GetTransitGatewayRouteTablePropagations";
    pub const Output = outputs.GetTransitGatewayRouteTablePropagationsResult;
};

pub const RegisterImage = struct {
    boot_mode: BootModeValues,
    uefi_data: ?[]const u8 = null,
    imds_support: ImdsSupportValues,
    tag_specifications: []const TagSpecification = &.{},
    dry_run: ?bool = null,
    name: []const u8,
    architecture: ArchitectureValues,
    root_device_name: []const u8,
    block_device_mappings: []const BlockDeviceMapping,
    virtualization_type: []const u8,
    ena_support: bool,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
        .block_device_mappings = "BlockDeviceMapping",
    };

    pub const constraints = .{
        .uefi_data = .{ .min = 0, .max = 64000 },
        .name = .{ .min = 3, .max = 128 },
    };

    pub const service = service_metadata;
    pub const action = "RegisterImage";
    pub const Output = outputs.RegisterImageResult;
};

pub const SearchTransitGatewayRoutes = struct {
    transit_gateway_route_table_id: []const u8,
    filters: []const Filter,
    max_results: ?i32 = null,
    dry_run: ?bool = null,
    next_token: ?[]const u8 = null,

    pub const query_names = .{
        .filters = "Filter",
    };

    pub const constraints = .{
        .max_results = .{ .min = 5, .max = 1000 },
    };

    pub const service = service_metadata;
    pub const action = "SearchTransitGatewayRoutes";
    pub const Output = outputs.SearchTransitGatewayRoutesResult;
};

pub const RunInstances = struct {
    image_id: []const u8,
    instance_type: []const u8,
    max_count: i32,
    min_count: i32,
    security_group_ids: []const []const u8,
    subnet_id: []const u8,
    user_data: ?Blob = null,
    tag_specifications: []const TagSpecification = &.{},
    metadata_options: InstanceMetadataOptionsRequest,
    dry_run: ?bool = null,
    disable_api_termination: ?bool = null,
    client_token: []const u8,
    iam_instance_profile: ?IamInstanceProfileSpecification = null,

    pub const query_names = .{
        .security_group_ids = "SecurityGroupId",
        .tag_specifications = "TagSpecification",
    };

    pub const service = service_metadata;
    pub const action = "RunInstances";
    pub const Output = outputs.Reservation;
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
    pub const Output = void;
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
    pub const Output = void;
};

pub const TagSpecification = struct {
    resource_type: ResourceType,
    tags: []const Tag,

    pub const query_names = .{
        .tags = "Tag",
    };
};

pub const IpPermission = struct {
    ip_protocol: []const u8,
    from_port: ?i32 = null,
    to_port: ?i32 = null,
    peers: union(enum) {
        user_id_group_pairs: []const UserIdGroupPair,
        ip_ranges: []const IpRange,

        pub const query_names = .{
            .user_id_group_pairs = "Groups",
        };
    },
};

pub const RequestLaunchTemplateData = struct {
    iam_instance_profile: ?LaunchTemplateIamInstanceProfileSpecificationRequest = null,
    image_id: []const u8,
    instance_type: []const u8,
    user_data: ?Blob = null,
    tag_specifications: []const LaunchTemplateTagSpecificationRequest = &.{},
    security_group_ids: []const []const u8,
    metadata_options: LaunchTemplateInstanceMetadataOptionsRequest,

    pub const query_names = .{
        .tag_specifications = "TagSpecification",
        .security_group_ids = "SecurityGroupId",
    };
};

pub const Tag = struct {
    key: []const u8,
    value: ?[]const u8 = null,
};

pub const VolumeType = enum {
    standard,
    io1,
    io2,
    gp2,
    sc1,
    st1,
    gp3,
    gp3a,
    io2a,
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

pub const InstanceAttributeName = enum {
    instanceType,
    kernel,
    ramdisk,
    userData,
    disableApiTermination,
    instanceInitiatedShutdownBehavior,
    rootDeviceName,
    blockDeviceMapping,
    productCodes,
    sourceDestCheck,
    groupSet,
    ebsOptimized,
    sriovNetSupport,
    enaSupport,
    enclaveOptions,
    disableApiStop,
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

pub const BootModeValues = enum {
    @"legacy-bios",
    uefi,
    @"uefi-preferred",
};

pub const ImdsSupportValues = enum {
    @"v2.0",
};

pub const ArchitectureValues = enum {
    i386,
    x86_64,
    arm64,
    x86_64_mac,
    arm64_mac,
};

pub const BlockDeviceMapping = struct {
    ebs: EbsBlockDevice,
    device_name: []const u8,
};

pub const InstanceMetadataOptionsRequest = struct {
    http_tokens: HttpTokensState,
};

pub const IamInstanceProfileSpecification = struct {
    name: []const u8,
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

pub const UserIdGroupPair = struct {
    description: ?[]const u8 = null,
    group_id: []const u8,
};

pub const IpRange = struct {
    description: ?[]const u8 = null,
    cidr_ip: []const u8,
};

pub const LaunchTemplateIamInstanceProfileSpecificationRequest = struct {
    name: []const u8,
};

pub const LaunchTemplateTagSpecificationRequest = struct {
    resource_type: ResourceType,
    tags: []const Tag,

    pub const query_names = .{
        .tags = "Tag",
    };
};

pub const LaunchTemplateInstanceMetadataOptionsRequest = struct {
    http_tokens: LaunchTemplateHttpTokensState,
};

pub const VpcEncryptionControlMode = enum {
    monitor,
    enforce,
};

pub const VpcEncryptionControlExclusionStateInput = enum {
    enable,
    disable,
};

pub const EbsBlockDevice = struct {
    delete_on_termination: bool,
    snapshot_id: []const u8,
    volume_type: VolumeType,
};

pub const HttpTokensState = enum {
    optional,
    required,
};

pub const LaunchTemplateHttpTokensState = enum {
    optional,
    required,
};
