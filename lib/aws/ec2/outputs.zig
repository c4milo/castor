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

pub const DescribeNatGatewaysResult = struct {
    nat_gateways: []const NatGateway = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .nat_gateways = .{ .name = "natGatewaySet", .item_name = "item" },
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

pub const DescribeSubnetsResult = struct {
    next_token: ?[]const u8 = null,
    subnets: []const Subnet = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .subnets = .{ .name = "subnetSet", .item_name = "item" },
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

pub const DescribeVpcEndpointsResult = struct {
    vpc_endpoints: []const VpcEndpoint = &.{},
    next_token: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .vpc_endpoints = .{ .name = "vpcEndpointSet", .item_name = "item" },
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

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .associations = .{ .name = "associationSet", .item_name = "item" },
        .routes = .{ .name = "routeSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Subnet = struct {
    tags: []const Tag = &.{},
    subnet_id: []const u8,
    state: []const u8,
    vpc_id: ?[]const u8 = null,
    cidr_block: ?[]const u8 = null,
    availability_zone: ?[]const u8 = null,
    map_public_ip_on_launch: ?bool = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Tag = struct {
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
};

pub const Vpc = struct {
    tags: []const Tag = &.{},
    vpc_id: []const u8,
    state: []const u8,
    cidr_block: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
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
    tags: []const Tag = &.{},
    failure_reason: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .route_table_ids = .{ .name = "routeTableIdSet", .item_name = "item" },
        .tags = .{ .name = "tagSet", .item_name = "item" },
    };
};

pub const Address = struct {
    allocation_id: []const u8,
    association_id: ?[]const u8 = null,
    network_interface_id: ?[]const u8 = null,
    tags: []const Tag = &.{},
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

pub const Image = struct {
    imds_support: ?[]const u8 = null,
    image_id: []const u8,
    state: []const u8,
    architecture: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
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

pub const SecurityGroup = struct {
    group_id: []const u8,
    tags: []const Tag = &.{},
    vpc_id: ?[]const u8 = null,
    group_name: ?[]const u8 = null,
    description: ?[]const u8 = null,

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .tags = .{ .name = "tagSet", .item_name = "item" },
        .description = .{ .name = "groupDescription" },
    };
};

pub const Instance = struct {
    iam_instance_profile: ?IamInstanceProfile = null,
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
    gateway_id: ?[]const u8 = null,
    nat_gateway_id: ?[]const u8 = null,
    origin: ?[]const u8 = null,
    state: []const u8,

    pub const xml_name_style = .camel_case;
};

pub const ProcessorInfo = struct {
    supported_architectures: []const []const u8 = &.{},

    pub const xml_name_style = .camel_case;
    pub const xml_fields: xml.Fields(@This()) = .{
        .supported_architectures = .{ .item_name = "item" },
    };
};

pub const IamInstanceProfile = struct {
    arn: ?[]const u8 = null,
    id: ?[]const u8 = null,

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
