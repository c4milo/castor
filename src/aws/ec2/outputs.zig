//! The answers, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const xml = @import("stdx").encoding.xml;

pub const AllocateAddressResult = struct {
    allocation_id: []const u8,
    public_ip: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const AssociateAddressResult = struct {
    association_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const AssociateRouteTableResult = struct {
    association_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const AttachNetworkInterfaceResult = struct {
    attachment_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const VolumeAttachment = struct {
    volume_id: ?[]const u8 = null,
    instance_id: ?[]const u8 = null,
    device: ?[]const u8 = null,
    state: []const u8,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .state = .{ .name = "status" },
    };
};

pub const AuthorizeSecurityGroupEgressResult = struct {
    security_group_rules: []const SecurityGroupRule = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .security_group_rules = .{ .name = "securityGroupRuleSet", .item_name = "item" },
    };
    pub const not_empty = .{"security_group_rules"};
};

pub const AuthorizeSecurityGroupIngressResult = struct {
    security_group_rules: []const SecurityGroupRule = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .security_group_rules = .{ .name = "securityGroupRuleSet", .item_name = "item" },
    };
    pub const not_empty = .{"security_group_rules"};
};

pub const CreateInternetGatewayResult = struct {
    internet_gateway: InternetGateway,

    pub const xml_name_style = .camel_case;
};

pub const CreateLaunchTemplateResult = struct {
    launch_template: LaunchTemplate,
    warning: ?ValidationWarning = null,

    pub const xml_name_style = .camel_case;
};

pub const CreateLaunchTemplateVersionResult = struct {
    launch_template_version: LaunchTemplateVersion,
    warning: ?ValidationWarning = null,

    pub const xml_name_style = .camel_case;
};

pub const CreateNatGatewayResult = struct {
    nat_gateway: NatGateway,

    pub const xml_name_style = .camel_case;
};

pub const CreateNetworkInterfaceResult = struct {
    network_interface: NetworkInterface,

    pub const xml_name_style = .camel_case;
};

pub const CreateRouteResult = struct {
    @"return": ?bool = null,

    pub const xml_name_style = .camel_case;
};

pub const CreateRouteTableResult = struct {
    route_table: RouteTable,

    pub const xml_name_style = .camel_case;
};

pub const CreateSecurityGroupResult = struct {
    group_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const CreateSubnetResult = struct {
    subnet: Subnet,

    pub const xml_name_style = .camel_case;
};

pub const Volume = struct {
    iops: ?i32 = null,
    tags: []const Tag = &.{},
    volume_type: ?[]const u8 = null,
    throughput: ?i32 = null,
    volume_id: []const u8,
    size: ?i32 = null,
    availability_zone: ?[]const u8 = null,
    state: []const u8,
    attachments: []const VolumeAttachment = &.{},
    encrypted: ?bool = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .state = .{ .name = "status" },
        .attachments = .{ .name = "attachmentSet", .item_name = "item" },
    };
};

pub const CreateVpcResult = struct {
    vpc: Vpc,

    pub const xml_name_style = .camel_case;
};

pub const CreateVpcEndpointResult = struct {
    vpc_endpoint: VpcEndpoint,

    pub const xml_name_style = .camel_case;
};

pub const DescribeAddressesResult = struct {
    addresses: []const Address = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .addresses = .{ .name = "addressesSet", .item_name = "item" },
    };
};

pub const DescribeAvailabilityZonesResult = struct {
    availability_zones: []const AvailabilityZone = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .availability_zones = .{ .name = "availabilityZoneInfo", .item_name = "item" },
    };
};

pub const DescribeCustomerGatewaysResult = struct {
    customer_gateways: []const CustomerGateway = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .customer_gateways = .{ .name = "customerGatewaySet", .item_name = "item" },
    };
};

pub const DescribeDhcpOptionsResult = struct {
    next_token: ?[]const u8 = null,
    dhcp_options: []const DhcpOptions = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .dhcp_options = .{ .name = "dhcpOptionsSet", .item_name = "item" },
    };
};

pub const DescribeEgressOnlyInternetGatewaysResult = struct {
    egress_only_internet_gateways: []const EgressOnlyInternetGateway = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .egress_only_internet_gateways = .{ .name = "egressOnlyInternetGatewaySet", .item_name = "item" },
    };
};

pub const DescribeFlowLogsResult = struct {
    flow_logs: []const FlowLog = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .flow_logs = .{ .name = "flowLogSet", .item_name = "item" },
    };
};

pub const DescribeImagesResult = struct {
    next_token: ?[]const u8 = null,
    images: []const Image = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .images = .{ .name = "imagesSet", .item_name = "item" },
    };
};

pub const InstanceAttribute = struct {
    disable_api_termination: ?AttributeBooleanValue = null,
    user_data: ?AttributeValue = null,

    pub const xml_name_style = .camel_case;
};

pub const DescribeInstanceTypeOfferingsResult = struct {
    instance_type_offerings: []const InstanceTypeOffering = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .instance_type_offerings = .{ .name = "instanceTypeOfferingSet", .item_name = "item" },
    };
};

pub const DescribeInstanceTypesResult = struct {
    instance_types: []const InstanceTypeInfo = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .instance_types = .{ .name = "instanceTypeSet", .item_name = "item" },
    };
};

pub const DescribeInstancesResult = struct {
    next_token: ?[]const u8 = null,
    reservations: []const Reservation = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .reservations = .{ .name = "reservationSet", .item_name = "item" },
    };
};

pub const DescribeInternetGatewaysResult = struct {
    internet_gateways: []const InternetGateway = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .internet_gateways = .{ .name = "internetGatewaySet", .item_name = "item" },
    };
};

pub const DescribeLaunchTemplateVersionsResult = struct {
    launch_template_versions: []const LaunchTemplateVersion = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .launch_template_versions = .{ .name = "launchTemplateVersionSet", .item_name = "item" },
    };
};

pub const DescribeLaunchTemplatesResult = struct {
    launch_templates: []const LaunchTemplate = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .launch_templates = .{ .item_name = "item" },
    };
};

pub const DescribeManagedPrefixListsResult = struct {
    next_token: ?[]const u8 = null,
    prefix_lists: []const ManagedPrefixList = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .prefix_lists = .{ .name = "prefixListSet", .item_name = "item" },
    };
};

pub const DescribeNatGatewaysResult = struct {
    nat_gateways: []const NatGateway = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .nat_gateways = .{ .name = "natGatewaySet", .item_name = "item" },
    };
};

pub const DescribeNetworkAclsResult = struct {
    network_acls: []const NetworkAcl = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .network_acls = .{ .name = "networkAclSet", .item_name = "item" },
    };
};

pub const DescribeNetworkInterfacesResult = struct {
    network_interfaces: []const NetworkInterface = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .network_interfaces = .{ .name = "networkInterfaceSet", .item_name = "item" },
    };
};

pub const DescribeRegionsResult = struct {
    regions: []const Region = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .regions = .{ .name = "regionInfo", .item_name = "item" },
    };
};

pub const DescribeRouteTablesResult = struct {
    route_tables: []const RouteTable = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .route_tables = .{ .name = "routeTableSet", .item_name = "item" },
    };
};

pub const DescribeSecurityGroupRulesResult = struct {
    security_group_rules: []const SecurityGroupRule = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .security_group_rules = .{ .name = "securityGroupRuleSet", .item_name = "item" },
    };
};

pub const DescribeSecurityGroupsResult = struct {
    next_token: ?[]const u8 = null,
    security_groups: []const SecurityGroup = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .security_groups = .{ .name = "securityGroupInfo", .item_name = "item" },
    };
};

pub const DescribeSnapshotsResult = struct {
    next_token: ?[]const u8 = null,
    snapshots: []const Snapshot = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .snapshots = .{ .name = "snapshotSet", .item_name = "item" },
    };
};

pub const DescribeSubnetsResult = struct {
    next_token: ?[]const u8 = null,
    subnets: []const Subnet = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .subnets = .{ .name = "subnetSet", .item_name = "item" },
    };
};

pub const DescribeTagsResult = struct {
    next_token: ?[]const u8 = null,
    tags: []const TagDescription = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const DescribeTransitGatewayAttachmentsResult = struct {
    transit_gateway_attachments: []const TransitGatewayAttachment = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .transit_gateway_attachments = .{ .item_name = "item" },
    };
};

pub const DescribeTransitGatewayRouteTablesResult = struct {
    transit_gateway_route_tables: []const TransitGatewayRouteTable = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .transit_gateway_route_tables = .{ .item_name = "item" },
    };
};

pub const DescribeTransitGatewayVpcAttachmentsResult = struct {
    transit_gateway_vpc_attachments: []const TransitGatewayVpcAttachment = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .transit_gateway_vpc_attachments = .{ .item_name = "item" },
    };
};

pub const DescribeTransitGatewaysResult = struct {
    transit_gateways: []const TransitGateway = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .transit_gateways = .{ .name = "transitGatewaySet", .item_name = "item" },
    };
};

pub const DescribeVolumesResult = struct {
    next_token: ?[]const u8 = null,
    volumes: []const Volume = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .volumes = .{ .name = "volumeSet", .item_name = "item" },
    };
};

pub const DescribeVpcAttributeResult = struct {
    enable_dns_hostnames: ?AttributeBooleanValue = null,
    enable_dns_support: ?AttributeBooleanValue = null,
    enable_network_address_usage_metrics: ?AttributeBooleanValue = null,
    vpc_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const DescribeVpcEndpointServiceConfigurationsResult = struct {
    service_configurations: []const ServiceConfiguration = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .service_configurations = .{ .name = "serviceConfigurationSet", .item_name = "item" },
    };
};

pub const DescribeVpcEndpointServicePermissionsResult = struct {
    allowed_principals: []const AllowedPrincipal = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .allowed_principals = .{ .item_name = "item" },
    };
};

pub const DescribeVpcEndpointsResult = struct {
    vpc_endpoints: []const VpcEndpoint = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .vpc_endpoints = .{ .name = "vpcEndpointSet", .item_name = "item" },
    };
};

pub const DescribeVpcPeeringConnectionsResult = struct {
    vpc_peering_connections: []const VpcPeeringConnection = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .vpc_peering_connections = .{ .name = "vpcPeeringConnectionSet", .item_name = "item" },
    };
};

pub const DescribeVpcsResult = struct {
    next_token: ?[]const u8 = null,
    vpcs: []const Vpc = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .vpcs = .{ .name = "vpcSet", .item_name = "item" },
    };
};

pub const DescribeVpnConnectionsResult = struct {
    vpn_connections: []const VpnConnection = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .vpn_connections = .{ .name = "vpnConnectionSet", .item_name = "item" },
    };
};

pub const DescribeVpnGatewaysResult = struct {
    vpn_gateways: []const VpnGateway = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .vpn_gateways = .{ .name = "vpnGatewaySet", .item_name = "item" },
    };
};

pub const GetManagedPrefixListEntriesResult = struct {
    entries: []const PrefixListEntry = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .entries = .{ .name = "entrySet", .item_name = "item" },
    };
};

pub const GetTransitGatewayRouteTablePropagationsResult = struct {
    transit_gateway_route_table_propagations: []const TransitGatewayRouteTablePropagation = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .transit_gateway_route_table_propagations = .{ .item_name = "item" },
    };
};

pub const RegisterImageResult = struct {
    image_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const SearchTransitGatewayRoutesResult = struct {
    routes: []const TransitGatewayRoute = &.{},
    additional_routes_available: ?bool = null,
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .routes = .{ .name = "routeSet", .item_name = "item" },
    };
};

pub const Reservation = struct {
    instances: []const Instance = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .instances = .{ .name = "instancesSet", .item_name = "item" },
    };
    pub const not_empty = .{"instances"};
};

pub const SecurityGroupRule = struct {
    security_group_rule_id: []const u8,
    group_id: []const u8,
    is_egress: bool,
    ip_protocol: []const u8,
    from_port: ?i32 = null,
    to_port: ?i32 = null,
    cidr_ipv4: ?[]const u8 = null,
    cidr_ipv6: ?[]const u8 = null,
    prefix_list_id: ?[]const u8 = null,
    referenced_group_info: ?ReferencedSecurityGroup = null,
    description: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const InternetGateway = struct {
    attachments: []const InternetGatewayAttachment = &.{},
    internet_gateway_id: []const u8,
    owner_id: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attachments = .{ .name = "attachmentSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const LaunchTemplate = struct {
    launch_template_id: []const u8,
    launch_template_name: ?[]const u8 = null,
    default_version_number: ?i64 = null,
    latest_version_number: ?i64 = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const ValidationWarning = struct {
    errors: []const ValidationError = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .errors = .{ .name = "errorSet", .item_name = "item" },
    };
};

pub const LaunchTemplateVersion = struct {
    launch_template_id: []const u8,
    version_number: i64,
    default_version: ?bool = null,
    launch_template_data: ?ResponseLaunchTemplateData = null,

    pub const xml_name_style = .camel_case;
};

pub const NatGateway = struct {
    failure_code: ?[]const u8 = null,
    failure_message: ?[]const u8 = null,
    nat_gateway_addresses: []const NatGatewayAddress = &.{},
    nat_gateway_id: []const u8,
    state: []const u8,
    subnet_id: ?[]const u8 = null,
    vpc_id: ?[]const u8 = null,
    tags: []const Tag = &.{},
    connectivity_type: ?[]const u8 = null,
    availability_mode: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .nat_gateway_addresses = .{ .name = "natGatewayAddressSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const NetworkInterface = struct {
    attachment: ?NetworkInterfaceAttachment = null,
    description: ?[]const u8 = null,
    groups: []const GroupIdentifier = &.{},
    network_interface_id: []const u8,
    private_ip_address: ?[]const u8 = null,
    source_dest_check: ?bool = null,
    status: []const u8,
    subnet_id: ?[]const u8 = null,
    tag_set: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .groups = .{ .name = "groupSet", .item_name = "item" },
        .tag_set = .{ .item_name = "item" },
    };
};

pub const RouteTable = struct {
    associations: []const RouteTableAssociation = &.{},
    route_table_id: []const u8,
    routes: []const Route = &.{},
    tags: []const Tag = &.{},
    vpc_id: ?[]const u8 = null,
    owner_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .associations = .{ .name = "associationSet", .item_name = "item" },
        .routes = .{ .name = "routeSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Subnet = struct {
    owner_id: ?[]const u8 = null,
    assign_ipv6_address_on_creation: ?bool = null,
    ipv6_cidr_block_association_set: []const SubnetIpv6CidrBlockAssociation = &.{},
    tags: []const Tag = &.{},
    subnet_id: []const u8,
    state: []const u8,
    vpc_id: ?[]const u8 = null,
    cidr_block: ?[]const u8 = null,
    availability_zone: ?[]const u8 = null,
    default_for_az: ?bool = null,
    map_public_ip_on_launch: ?bool = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .ipv6_cidr_block_association_set = .{ .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Tag = struct {
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const Vpc = struct {
    owner_id: ?[]const u8 = null,
    ipv6_cidr_block_association_set: []const VpcIpv6CidrBlockAssociation = &.{},
    cidr_block_association_set: []const VpcCidrBlockAssociation = &.{},
    is_default: ?bool = null,
    tags: []const Tag = &.{},
    vpc_id: []const u8,
    state: []const u8,
    cidr_block: ?[]const u8 = null,
    dhcp_options_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .ipv6_cidr_block_association_set = .{ .item_name = "item" },
        .cidr_block_association_set = .{ .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const VpcEndpoint = struct {
    vpc_endpoint_id: []const u8,
    vpc_endpoint_type: ?[]const u8 = null,
    vpc_id: ?[]const u8 = null,
    service_name: ?[]const u8 = null,
    state: []const u8,
    route_table_ids: []const []const u8 = &.{},
    subnet_ids: []const []const u8 = &.{},
    groups: []const SecurityGroupIdentifier = &.{},
    private_dns_enabled: ?bool = null,
    tags: []const Tag = &.{},
    failure_reason: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .route_table_ids = .{ .name = "routeTableIdSet", .item_name = "item" },
        .subnet_ids = .{ .name = "subnetIdSet", .item_name = "item" },
        .groups = .{ .name = "groupSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Address = struct {
    allocation_id: []const u8,
    association_id: ?[]const u8 = null,
    network_interface_id: ?[]const u8 = null,
    tags: []const Tag = &.{},
    service_managed: ?[]const u8 = null,
    instance_id: ?[]const u8 = null,
    public_ip: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const AvailabilityZone = struct {
    opt_in_status: ?[]const u8 = null,
    zone_name: []const u8,
    zone_id: ?[]const u8 = null,
    zone_type: ?[]const u8 = null,
    state: []const u8,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .state = .{ .name = "zoneState" },
    };
};

pub const CustomerGateway = struct {
    device_name: ?[]const u8 = null,
    tags: []const Tag = &.{},
    bgp_asn_extended: ?[]const u8 = null,
    customer_gateway_id: []const u8,
    state: []const u8,
    ip_address: ?[]const u8 = null,
    bgp_asn: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const DhcpOptions = struct {
    tags: []const Tag = &.{},
    dhcp_options_id: []const u8,
    dhcp_configurations: []const DhcpConfiguration = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .dhcp_configurations = .{ .name = "dhcpConfigurationSet", .item_name = "item" },
    };
};

pub const EgressOnlyInternetGateway = struct {
    attachments: []const InternetGatewayAttachment = &.{},
    egress_only_internet_gateway_id: []const u8,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .attachments = .{ .name = "attachmentSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const FlowLog = struct {
    deliver_logs_permission_arn: ?[]const u8 = null,
    flow_log_id: []const u8,
    log_group_name: ?[]const u8 = null,
    resource_id: ?[]const u8 = null,
    traffic_type: ?[]const u8 = null,
    log_destination_type: ?[]const u8 = null,
    log_destination: ?[]const u8 = null,
    tags: []const Tag = &.{},
    max_aggregation_interval: ?i32 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Image = struct {
    name: ?[]const u8 = null,
    tags: []const Tag = &.{},
    imds_support: ?[]const u8 = null,
    image_id: []const u8,
    state: []const u8,
    architecture: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .state = .{ .name = "imageState" },
    };
};

pub const AttributeBooleanValue = struct {
    value: ?bool = null,

    pub const xml_name_style = .camel_case;
};

pub const AttributeValue = struct {
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const InstanceTypeOffering = struct {
    instance_type: []const u8,
    location: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const InstanceTypeInfo = struct {
    instance_type: []const u8,
    processor_info: ?ProcessorInfo = null,

    pub const xml_name_style = .camel_case;
};

pub const ManagedPrefixList = struct {
    prefix_list_id: []const u8,
    address_family: ?[]const u8 = null,
    state: []const u8,
    prefix_list_name: ?[]const u8 = null,
    max_entries: ?i32 = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const NetworkAcl = struct {
    associations: []const NetworkAclAssociation = &.{},
    entries: []const NetworkAclEntry = &.{},
    is_default: ?bool = null,
    network_acl_id: []const u8,
    tags: []const Tag = &.{},
    vpc_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .associations = .{ .name = "associationSet", .item_name = "item" },
        .entries = .{ .name = "entrySet", .item_name = "item" },
        .is_default = .{ .name = "default" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Region = struct {
    region_name: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const SecurityGroup = struct {
    group_id: []const u8,
    tags: []const Tag = &.{},
    vpc_id: ?[]const u8 = null,
    owner_id: ?[]const u8 = null,
    group_name: ?[]const u8 = null,
    description: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .description = .{ .name = "groupDescription" },
    };
};

pub const Snapshot = struct {
    tags: []const Tag = &.{},
    snapshot_id: []const u8,
    state: []const u8,
    description: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .state = .{ .name = "status" },
    };
};

pub const TagDescription = struct {
    resource_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayAttachment = struct {
    transit_gateway_attachment_id: []const u8,
    resource_id: ?[]const u8 = null,
    association: ?TransitGatewayAttachmentAssociation = null,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayRouteTable = struct {
    transit_gateway_route_table_id: []const u8,
    transit_gateway_id: ?[]const u8 = null,
    state: []const u8,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const TransitGatewayVpcAttachment = struct {
    transit_gateway_attachment_id: []const u8,
    transit_gateway_id: ?[]const u8 = null,
    vpc_id: ?[]const u8 = null,
    state: []const u8,
    subnet_ids: []const []const u8 = &.{},
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .subnet_ids = .{ .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const TransitGateway = struct {
    transit_gateway_id: []const u8,
    state: []const u8,
    description: ?[]const u8 = null,
    options: ?TransitGatewayOptions = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const ServiceConfiguration = struct {
    service_id: []const u8,
    service_name: ?[]const u8 = null,
    service_state: []const u8,
    acceptance_required: ?bool = null,
    network_load_balancer_arns: []const []const u8 = &.{},
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .network_load_balancer_arns = .{ .name = "networkLoadBalancerArnSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const AllowedPrincipal = struct {
    principal: []const u8,
    permission_type: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcPeeringConnection = struct {
    accepter_vpc_info: ?VpcPeeringConnectionVpcInfo = null,
    requester_vpc_info: ?VpcPeeringConnectionVpcInfo = null,
    status: VpcPeeringConnectionStateReason,
    tags: []const Tag = &.{},
    vpc_peering_connection_id: []const u8,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const VpnConnection = struct {
    transit_gateway_id: ?[]const u8 = null,
    vpn_concentrator_id: ?[]const u8 = null,
    core_network_arn: ?[]const u8 = null,
    options: ?VpnConnectionOptions = null,
    routes: []const VpnStaticRoute = &.{},
    tags: []const Tag = &.{},
    pre_shared_key_arn: ?[]const u8 = null,
    vpn_connection_id: []const u8,
    state: []const u8,
    customer_gateway_id: ?[]const u8 = null,
    vpn_gateway_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .routes = .{ .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const VpnGateway = struct {
    amazon_side_asn: ?i64 = null,
    tags: []const Tag = &.{},
    vpn_gateway_id: []const u8,
    state: []const u8,
    vpc_attachments: []const VpcAttachment = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .vpc_attachments = .{ .name = "attachments", .item_name = "item" },
    };
};

pub const PrefixListEntry = struct {
    cidr: []const u8,
    description: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayRouteTablePropagation = struct {
    transit_gateway_attachment_id: ?[]const u8 = null,
    resource_id: ?[]const u8 = null,
    state: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayRoute = struct {
    transit_gateway_attachments: []const TransitGatewayRouteAttachment = &.{},
    state: []const u8,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .transit_gateway_attachments = .{ .item_name = "item" },
    };
};

pub const Instance = struct {
    iam_instance_profile: ?IamInstanceProfile = null,
    network_interfaces: []const InstanceNetworkInterface = &.{},
    security_groups: []const GroupIdentifier = &.{},
    tags: []const Tag = &.{},
    metadata_options: ?InstanceMetadataOptionsResponse = null,
    instance_id: []const u8,
    image_id: ?[]const u8 = null,
    state: InstanceState,
    instance_type: ?[]const u8 = null,
    subnet_id: ?[]const u8 = null,
    vpc_id: ?[]const u8 = null,
    private_ip_address: ?[]const u8 = null,
    public_ip_address: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .network_interfaces = .{ .name = "networkInterfaceSet", .item_name = "item" },
        .security_groups = .{ .name = "groupSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .state = .{ .name = "instanceState" },
        .public_ip_address = .{ .name = "ipAddress" },
    };
};

pub const ReferencedSecurityGroup = struct {
    group_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const InternetGatewayAttachment = struct {
    state: ?[]const u8 = null,
    vpc_id: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const ValidationError = struct {
    code: ?[]const u8 = null,
    message: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const ResponseLaunchTemplateData = struct {
    iam_instance_profile: ?LaunchTemplateIamInstanceProfileSpecification = null,
    image_id: ?[]const u8 = null,
    instance_type: ?[]const u8 = null,
    user_data: ?[]const u8 = null,
    tag_specifications: []const LaunchTemplateTagSpecification = &.{},
    security_group_ids: []const []const u8 = &.{},
    metadata_options: ?LaunchTemplateInstanceMetadataOptions = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tag_specifications = .{ .name = "tagSpecificationSet", .item_name = "item" },
        .security_group_ids = .{ .name = "securityGroupIdSet", .item_name = "item" },
    };
};

pub const NatGatewayAddress = struct {
    allocation_id: ?[]const u8 = null,
    public_ip: ?[]const u8 = null,
    is_primary: ?bool = null,

    pub const xml_name_style = .camel_case;
};

pub const NetworkInterfaceAttachment = struct {
    attachment_id: []const u8,
    delete_on_termination: ?bool = null,
    device_index: ?i32 = null,
    instance_id: ?[]const u8 = null,
    status: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const GroupIdentifier = struct {
    group_id: ?[]const u8 = null,
    group_name: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const RouteTableAssociation = struct {
    main: ?bool = null,
    route_table_association_id: []const u8,
    subnet_id: ?[]const u8 = null,
    association_state: ?RouteTableAssociationState = null,

    pub const xml_name_style = .camel_case;
};

pub const Route = struct {
    destination_cidr_block: ?[]const u8 = null,
    destination_ipv6_cidr_block: ?[]const u8 = null,
    destination_prefix_list_id: ?[]const u8 = null,
    egress_only_internet_gateway_id: ?[]const u8 = null,
    gateway_id: ?[]const u8 = null,
    instance_id: ?[]const u8 = null,
    nat_gateway_id: ?[]const u8 = null,
    transit_gateway_id: ?[]const u8 = null,
    local_gateway_id: ?[]const u8 = null,
    carrier_gateway_id: ?[]const u8 = null,
    network_interface_id: ?[]const u8 = null,
    origin: ?[]const u8 = null,
    state: []const u8,
    vpc_peering_connection_id: ?[]const u8 = null,
    core_network_arn: ?[]const u8 = null,
    odb_network_arn: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const SubnetIpv6CidrBlockAssociation = struct {
    association_id: []const u8,
    ipv6_cidr_block: ?[]const u8 = null,
    ipv6_cidr_block_state: ?SubnetCidrBlockState = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcIpv6CidrBlockAssociation = struct {
    association_id: []const u8,
    ipv6_cidr_block: ?[]const u8 = null,
    ipv6_cidr_block_state: ?VpcCidrBlockState = null,
    ipv6_pool: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcCidrBlockAssociation = struct {
    association_id: []const u8,
    cidr_block: ?[]const u8 = null,
    cidr_block_state: ?VpcCidrBlockState = null,

    pub const xml_name_style = .camel_case;
};

pub const SecurityGroupIdentifier = struct {
    group_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const DhcpConfiguration = struct {
    key: []const u8,
    values: []const AttributeValue = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .values = .{ .name = "valueSet", .item_name = "item" },
    };
};

pub const ProcessorInfo = struct {
    supported_architectures: []const []const u8 = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .supported_architectures = .{ .item_name = "item" },
    };
};

pub const NetworkAclAssociation = struct {
    network_acl_association_id: []const u8,
    subnet_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const NetworkAclEntry = struct {
    cidr_block: ?[]const u8 = null,
    egress: bool,
    icmp_type_code: ?IcmpTypeCode = null,
    ipv6_cidr_block: ?[]const u8 = null,
    port_range: ?PortRange = null,
    protocol: []const u8,
    rule_action: []const u8,
    rule_number: i32,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayAttachmentAssociation = struct {
    transit_gateway_route_table_id: ?[]const u8 = null,
    state: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayOptions = struct {
    amazon_side_asn: ?i64 = null,
    default_route_table_association: ?[]const u8 = null,
    default_route_table_propagation: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcPeeringConnectionVpcInfo = struct {
    vpc_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcPeeringConnectionStateReason = struct {
    code: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const VpnConnectionOptions = struct {
    enable_acceleration: ?bool = null,
    static_routes_only: ?bool = null,
    local_ipv4_network_cidr: ?[]const u8 = null,
    remote_ipv4_network_cidr: ?[]const u8 = null,
    local_ipv6_network_cidr: ?[]const u8 = null,
    remote_ipv6_network_cidr: ?[]const u8 = null,
    outside_ip_address_type: ?[]const u8 = null,
    tunnel_inside_ip_version: ?[]const u8 = null,
    tunnel_options: []const TunnelOption = &.{},
    tunnel_bandwidth: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tunnel_options = .{ .name = "tunnelOptionSet", .item_name = "item" },
    };
};

pub const VpnStaticRoute = struct {
    destination_cidr_block: ?[]const u8 = null,
    state: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcAttachment = struct {
    vpc_id: []const u8,
    state: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const TransitGatewayRouteAttachment = struct {
    resource_id: ?[]const u8 = null,
    transit_gateway_attachment_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const IamInstanceProfile = struct {
    arn: ?[]const u8 = null,
    id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const InstanceNetworkInterface = struct {
    attachment: ?InstanceNetworkInterfaceAttachment = null,
    network_interface_id: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const InstanceMetadataOptionsResponse = struct {
    http_tokens: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const InstanceState = struct {
    name: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const LaunchTemplateIamInstanceProfileSpecification = struct {
    arn: ?[]const u8 = null,
    name: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const LaunchTemplateTagSpecification = struct {
    resource_type: ?[]const u8 = null,
    tags: []const Tag = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const LaunchTemplateInstanceMetadataOptions = struct {
    http_tokens: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const RouteTableAssociationState = struct {
    state: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const SubnetCidrBlockState = struct {
    state: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const VpcCidrBlockState = struct {
    state: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const IcmpTypeCode = struct {
    code: ?i32 = null,
    type: ?i32 = null,

    pub const xml_name_style = .camel_case;
};

pub const PortRange = struct {
    from: ?i32 = null,
    to: ?i32 = null,

    pub const xml_name_style = .camel_case;
};

pub const TunnelOption = struct {
    tunnel_inside_cidr: ?[]const u8 = null,
    tunnel_inside_ipv6_cidr: ?[]const u8 = null,
    phase1_lifetime_seconds: ?i32 = null,
    phase2_lifetime_seconds: ?i32 = null,
    rekey_margin_time_seconds: ?i32 = null,
    rekey_fuzz_percentage: ?i32 = null,
    replay_window_size: ?i32 = null,
    dpd_timeout_seconds: ?i32 = null,
    dpd_timeout_action: ?[]const u8 = null,
    phase1_encryption_algorithms: []const Phase1EncryptionAlgorithmsListValue = &.{},
    phase2_encryption_algorithms: []const Phase2EncryptionAlgorithmsListValue = &.{},
    phase1_integrity_algorithms: []const Phase1IntegrityAlgorithmsListValue = &.{},
    phase2_integrity_algorithms: []const Phase2IntegrityAlgorithmsListValue = &.{},
    phase1_dh_group_numbers: []const Phase1DHGroupNumbersListValue = &.{},
    phase2_dh_group_numbers: []const Phase2DHGroupNumbersListValue = &.{},
    ike_versions: []const IKEVersionsListValue = &.{},
    startup_action: ?[]const u8 = null,
    enable_tunnel_lifecycle_control: ?bool = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .phase1_encryption_algorithms = .{ .name = "phase1EncryptionAlgorithmSet", .item_name = "item" },
        .phase2_encryption_algorithms = .{ .name = "phase2EncryptionAlgorithmSet", .item_name = "item" },
        .phase1_integrity_algorithms = .{ .name = "phase1IntegrityAlgorithmSet", .item_name = "item" },
        .phase2_integrity_algorithms = .{ .name = "phase2IntegrityAlgorithmSet", .item_name = "item" },
        .phase1_dh_group_numbers = .{ .name = "phase1DHGroupNumberSet", .item_name = "item" },
        .phase2_dh_group_numbers = .{ .name = "phase2DHGroupNumberSet", .item_name = "item" },
        .ike_versions = .{ .name = "ikeVersionSet", .item_name = "item" },
    };
};

pub const InstanceNetworkInterfaceAttachment = struct {
    device_index: ?i32 = null,
    network_card_index: ?i32 = null,

    pub const xml_name_style = .camel_case;
};

pub const Phase1EncryptionAlgorithmsListValue = struct {
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const Phase2EncryptionAlgorithmsListValue = struct {
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const Phase1IntegrityAlgorithmsListValue = struct {
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const Phase2IntegrityAlgorithmsListValue = struct {
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const Phase1DHGroupNumbersListValue = struct {
    value: ?i32 = null,

    pub const xml_name_style = .camel_case;
};

pub const Phase2DHGroupNumbersListValue = struct {
    value: ?i32 = null,

    pub const xml_name_style = .camel_case;
};

pub const IKEVersionsListValue = struct {
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};
