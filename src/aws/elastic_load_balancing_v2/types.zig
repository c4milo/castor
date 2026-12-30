//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
//! and not this file.
const outputs = @import("outputs.zig");

pub const service_metadata = struct {
    /// The first part of the host. It is also the name of the service in a signature.
    pub const endpoint_prefix = "elasticloadbalancing";
    pub const api_version = "2015-12-01";
    /// The word before the number of a list element, as in `Tags.member.1.Key`.
    pub const list_member_name: ?[]const u8 = "member";
};

pub const CreateListener = struct {
    load_balancer_arn: []const u8,
    protocol: ProtocolEnum,
    port: i32,
    ssl_policy: ?[]const u8 = null,
    certificates: []const Certificate = &.{},
    default_actions: []const Action,
    alpn_policy: []const []const u8 = &.{},
    tags: []const Tag = &.{},
    mutual_authentication: ?MutualAuthenticationAttributes = null,

    pub const constraints = .{
        .port = .{ .min = 1, .max = 65535 },
        .tags = .{ .min = 1 },
    };

    pub const service = service_metadata;
    pub const action = "CreateListener";
    pub const Output = outputs.CreateListenerOutput;
};

pub const CreateLoadBalancer = struct {
    name: []const u8,
    subnets: []const []const u8 = &.{},
    subnet_mappings: []const SubnetMapping = &.{},
    security_groups: []const []const u8 = &.{},
    scheme: ?LoadBalancerSchemeEnum = null,
    tags: []const Tag = &.{},
    type: ?LoadBalancerTypeEnum = null,
    ip_address_type: ?IpAddressType = null,
    customer_owned_ipv4_pool: ?[]const u8 = null,
    enable_prefix_for_ipv6_source_nat: ?EnablePrefixForIpv6SourceNatEnum = null,
    ipam_pools: ?IpamPools = null,

    pub const constraints = .{
        .tags = .{ .min = 1 },
        .customer_owned_ipv4_pool = .{ .min = 0, .max = 256 },
    };

    pub const service = service_metadata;
    pub const action = "CreateLoadBalancer";
    pub const Output = outputs.CreateLoadBalancerOutput;
};

pub const CreateTargetGroup = struct {
    name: []const u8,
    protocol: ?ProtocolEnum = null,
    protocol_version: ?[]const u8 = null,
    port: ?i32 = null,
    vpc_id: ?[]const u8 = null,
    health_check_protocol: ?ProtocolEnum = null,
    health_check_port: ?[]const u8 = null,
    health_check_enabled: ?bool = null,
    health_check_path: ?[]const u8 = null,
    health_check_interval_seconds: ?i32 = null,
    health_check_timeout_seconds: ?i32 = null,
    healthy_threshold_count: ?i32 = null,
    unhealthy_threshold_count: ?i32 = null,
    matcher: ?Matcher = null,
    target_type: ?TargetTypeEnum = null,
    tags: []const Tag = &.{},
    ip_address_type: ?TargetGroupIpAddressTypeEnum = null,
    target_control_port: ?i32 = null,
    quic_cid_encryption_enabled: ?bool = null,

    pub const constraints = .{
        .port = .{ .min = 1, .max = 65535 },
        .health_check_path = .{ .min = 1, .max = 1024 },
        .health_check_interval_seconds = .{ .min = 5, .max = 300 },
        .health_check_timeout_seconds = .{ .min = 2, .max = 120 },
        .healthy_threshold_count = .{ .min = 2, .max = 10 },
        .unhealthy_threshold_count = .{ .min = 2, .max = 10 },
        .tags = .{ .min = 1 },
        .target_control_port = .{ .min = 1, .max = 65535 },
    };

    pub const service = service_metadata;
    pub const action = "CreateTargetGroup";
    pub const Output = outputs.CreateTargetGroupOutput;
};

pub const DescribeListeners = struct {
    load_balancer_arn: ?[]const u8 = null,
    listener_arns: []const []const u8 = &.{},
    marker: ?[]const u8 = null,
    page_size: ?i32 = null,

    pub const constraints = .{
        .page_size = .{ .min = 1, .max = 400 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeListeners";
    pub const Output = outputs.DescribeListenersOutput;
};

pub const DescribeLoadBalancerAttributes = struct {
    load_balancer_arn: []const u8,

    pub const service = service_metadata;
    pub const action = "DescribeLoadBalancerAttributes";
    pub const Output = outputs.DescribeLoadBalancerAttributesOutput;
};

pub const DescribeLoadBalancers = struct {
    load_balancer_arns: []const []const u8 = &.{},
    names: []const []const u8 = &.{},
    marker: ?[]const u8 = null,
    page_size: ?i32 = null,

    pub const constraints = .{
        .page_size = .{ .min = 1, .max = 400 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeLoadBalancers";
    pub const Output = outputs.DescribeLoadBalancersOutput;
};

pub const DescribeTags = struct {
    resource_arns: []const []const u8,

    pub const service = service_metadata;
    pub const action = "DescribeTags";
    pub const Output = outputs.DescribeTagsOutput;
};

pub const DescribeTargetGroupAttributes = struct {
    target_group_arn: []const u8,

    pub const service = service_metadata;
    pub const action = "DescribeTargetGroupAttributes";
    pub const Output = outputs.DescribeTargetGroupAttributesOutput;
};

pub const DescribeTargetGroups = struct {
    load_balancer_arn: ?[]const u8 = null,
    target_group_arns: []const []const u8 = &.{},
    names: []const []const u8 = &.{},
    marker: ?[]const u8 = null,
    page_size: ?i32 = null,

    pub const constraints = .{
        .page_size = .{ .min = 1, .max = 400 },
    };

    pub const service = service_metadata;
    pub const action = "DescribeTargetGroups";
    pub const Output = outputs.DescribeTargetGroupsOutput;
};

pub const DescribeTargetHealth = struct {
    target_group_arn: []const u8,
    targets: []const TargetDescription = &.{},
    include: []const DescribeTargetHealthInputIncludeEnum = &.{},

    pub const service = service_metadata;
    pub const action = "DescribeTargetHealth";
    pub const Output = outputs.DescribeTargetHealthOutput;
};

pub const ModifyLoadBalancerAttributes = struct {
    load_balancer_arn: []const u8,
    attributes: []const LoadBalancerAttribute,

    pub const constraints = .{
        .attributes = .{ .min = 0, .max = 20 },
    };

    pub const service = service_metadata;
    pub const action = "ModifyLoadBalancerAttributes";
    pub const Output = outputs.ModifyLoadBalancerAttributesOutput;
};

pub const ModifyTargetGroupAttributes = struct {
    target_group_arn: []const u8,
    attributes: []const TargetGroupAttribute,

    pub const service = service_metadata;
    pub const action = "ModifyTargetGroupAttributes";
    pub const Output = outputs.ModifyTargetGroupAttributesOutput;
};

pub const RegisterTargets = struct {
    target_group_arn: []const u8,
    targets: []const TargetDescription,

    pub const service = service_metadata;
    pub const action = "RegisterTargets";
    pub const Output = void;
};

pub const ProtocolEnum = enum {
    HTTP,
    HTTPS,
    TCP,
    TLS,
    UDP,
    TCP_UDP,
    GENEVE,
    QUIC,
    TCP_QUIC,
};

pub const Certificate = struct {
    certificate_arn: ?[]const u8 = null,
    is_default: ?bool = null,
};

pub const Action = struct {
    type: ActionTypeEnum,
    target_group_arn: ?[]const u8 = null,
    order: ?i32 = null,
    forward_config: ?ForwardActionConfig = null,

    pub const constraints = .{
        .order = .{ .min = 1, .max = 50000 },
    };
};

pub const Tag = struct {
    key: []const u8,
    value: ?[]const u8 = null,

    pub const constraints = .{
        .key = .{ .min = 1, .max = 128 },
        .value = .{ .min = 0, .max = 256 },
    };
};

pub const MutualAuthenticationAttributes = struct {
    mode: ?[]const u8 = null,
    trust_store_arn: ?[]const u8 = null,
    ignore_client_certificate_expiry: ?bool = null,
    trust_store_association_status: ?TrustStoreAssociationStatusEnum = null,
    advertise_trust_store_ca_names: ?AdvertiseTrustStoreCaNamesEnum = null,
    client_certificate_identity_filters: []const ClientCertificateIdentityFilter = &.{},

    pub const constraints = .{
        .client_certificate_identity_filters = .{ .min = 0, .max = 100 },
    };
};

pub const SubnetMapping = struct {
    subnet_id: ?[]const u8 = null,
    allocation_id: ?[]const u8 = null,
    private_ipv4_address: ?[]const u8 = null,
    ipv6_address: ?[]const u8 = null,
    source_nat_ipv6_prefix: ?[]const u8 = null,

    pub const query_names = .{
        .private_ipv4_address = "PrivateIPv4Address",
        .ipv6_address = "IPv6Address",
    };
};

pub const LoadBalancerSchemeEnum = enum {
    @"internet-facing",
    internal,
};

pub const LoadBalancerTypeEnum = enum {
    application,
    network,
    gateway,
};

pub const IpAddressType = enum {
    ipv4,
    dualstack,
    @"dualstack-without-public-ipv4",
};

pub const EnablePrefixForIpv6SourceNatEnum = enum {
    on,
    off,
};

pub const IpamPools = struct {
    ipv4_ipam_pool_id: ?[]const u8 = null,

    pub const constraints = .{
        .ipv4_ipam_pool_id = .{ .min = 0, .max = 1000 },
    };
};

pub const Matcher = struct {
    http_code: ?[]const u8 = null,
    grpc_code: ?[]const u8 = null,
};

pub const TargetTypeEnum = enum {
    instance,
    ip,
    lambda,
    alb,
};

pub const TargetGroupIpAddressTypeEnum = enum {
    ipv4,
    ipv6,
};

pub const TargetDescription = struct {
    id: []const u8,
    port: ?i32 = null,
    availability_zone: ?[]const u8 = null,
    quic_server_id: ?[]const u8 = null,

    pub const constraints = .{
        .port = .{ .min = 1, .max = 65535 },
        .quic_server_id = .{ .min = 1, .max = 256 },
    };
};

pub const DescribeTargetHealthInputIncludeEnum = enum {
    AnomalyDetection,
    All,
};

pub const LoadBalancerAttribute = struct {
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,

    pub const constraints = .{
        .key = .{ .min = 0, .max = 256 },
        .value = .{ .min = 0, .max = 1024 },
    };
};

pub const TargetGroupAttribute = struct {
    key: ?[]const u8 = null,
    value: ?[]const u8 = null,

    pub const constraints = .{
        .key = .{ .min = 0, .max = 256 },
    };
};

pub const ActionTypeEnum = enum {
    forward,
    @"authenticate-oidc",
    @"authenticate-cognito",
    redirect,
    @"fixed-response",
    @"jwt-validation",
};

pub const ForwardActionConfig = struct {
    target_groups: []const TargetGroupTuple = &.{},
    target_group_stickiness_config: ?TargetGroupStickinessConfig = null,
};

pub const TrustStoreAssociationStatusEnum = enum {
    active,
    removed,
};

pub const AdvertiseTrustStoreCaNamesEnum = enum {
    on,
    off,
};

pub const ClientCertificateIdentityFilter = struct {
    field: ClientCertificateIdentityFilterField,
    action: ClientCertificateIdentityFilterAction,
    match_type: ClientCertificateIdentityFilterMatchType,
    value: []const u8,

    pub const constraints = .{
        .value = .{ .min = 1, .max = 256 },
    };
};

pub const TargetGroupTuple = struct {
    target_group_arn: ?[]const u8 = null,
    weight: ?i32 = null,
};

pub const TargetGroupStickinessConfig = struct {
    enabled: ?bool = null,
    duration_seconds: ?i32 = null,
};

pub const ClientCertificateIdentityFilterField = enum {
    @"subject-cn",
    @"subject-ou",
    @"san-dns",
    @"san-uri",
};

pub const ClientCertificateIdentityFilterAction = enum {
    accept,
};

pub const ClientCertificateIdentityFilterMatchType = enum {
    exact,
    prefix,
};
