//! The resources of AWS that a file can declare. Each one is a Zig struct, whose fields are the named arguments of a
//! function in Starlark. The function has the name of its field in `Resource`.
//!
//! The names are those of AWS CloudFormation. A function has the name of the resource type: `AWS::EC2::VPCEndpoint` is
//! `aws_vpc_endpoint`. The functions of S3, IAM, Route 53 and Secrets Manager have the service in their names
//! too, such as `aws_s3_bucket`. An argument has the name of the property: `CidrBlock` is `cidr_block`. A property with the ID or the
//! ARN of another resource takes the resource itself: `VpcId` is `vpc`. These names differ:
//!
//! - `region` and `account` are castor's own. They say where the resource belongs.
//! - `name` is `RoleName`, `BucketName`, `GroupName` and so on, where AWS puts the type in the name of the property. Where
//!   AWS has no name for the resource, it becomes the tags `Name` and `castor:name`.
//! - EC2: `description` of a security group is `GroupDescription`, and `ingress` and `egress` are `SecurityGroupIngress`
//!   and `SecurityGroupEgress`. castor adds `self`. `internet_gateway` and `vpn_gateway` of a route are
//!   `GatewayId`, and `eip` is `AllocationId`. `security_groups` of a network interface is `GroupSet`. `tags` of a launch
//!   template is `TagSpecifications`.
//!   `service` of an endpoint is `ServiceName`, for a service of the files. `name` of a prefix list is `PrefixListName`, and
//!   its entries are `PrefixListEntry`, the name in the API of EC2.
//!   `ipv6_cidr_block_index` of a subnet is castor's own, for `Ipv6CidrBlock`: AWS chooses the block of the VPC, so no
//!   file can name a part of it.
//!   `bgp_asn` of a customer gateway is `BgpAsn`, or `BgpAsnExtended` for a number above 2,147,483,647.
//!   `vpn_connection` of a transit gateway route, an association and a propagation is castor's own, for
//!   `TransitGatewayAttachmentId`: AWS makes the attachment of a VPN connection, and no property has its ID.
//!   `from_port` and `to_port` of an entry in a network ACL are `PortRange`, or the type and the code in `Icmp`. `vpc`,
//!   `subnet` and so on of a flow log are `ResourceId`, and its `log_destination` is a bucket.
//!   CloudFormation has no resource type for an AMI, so `aws_image` has the name in the API of EC2, as in `RegisterImage`
//!   and `DescribeImages`. `uefi_data` is `UefiData` there, and `disk_image` is castor's own. `image` of an instance and of
//!   a launch template is `ImageId`, for an AMI of the files.
//! - Route 53: an element of `vpcs` of a hosted zone is both `VPCId` and `VPCRegion`.
//! - Auto scaling: `subnets` of a group is `VPCZoneIdentifier`.
//! - Load balancing: `target_group`, `redirect_config` and `fixed_response_config` of a listener or a rule are the one action
//!   in `DefaultActions` or in `Actions`. `certificate_arn` is the one certificate in `Certificates`. `values` and
//!   `http_header_name` of a condition are in the property for its field, such as `HostHeaderConfig`. `matcher` is `HttpCode`
//!   or `GrpcCode` in `Matcher`.
//! - S3: `versioning` is `Status` in `VersioningConfiguration`. `bucket_encryption` is the one rule in it, with
//!   `ServerSideEncryptionByDefault`. `object_ownership` is that of the one rule in `OwnershipControls`. `lifecycle_rules`,
//!   `cors_rules` and `replication_rules` are the `Rules` or `CorsRules` in `LifecycleConfiguration`, `CorsConfiguration` and
//!   `ReplicationConfiguration`, and `replication_role` is the `Role` in the last one. `tag_filters` is a dict.
//!   `default_retention` is in the `Rule` of `ObjectLockConfiguration`. `delete_marker_replication` is its `Status`.
//!   `replica_kms_key_id` is in `EncryptionConfiguration`, and also enables `SseKmsEncryptedObjects`. `statements` of a bucket policy is `PolicyDocument`.
//! - IAM: `statements` is `PolicyDocument`, and `assume_role_policy` is `AssumeRolePolicyDocument`. `policies` is a dict
//!   from `PolicyName` to `PolicyDocument`. `managed_policies` holds policies of the files, whose ARNs are a part of
//!   `ManagedPolicyArns`. `permissions_boundary` holds a policy of the files, and `permissions_boundary_arn` the ARN of
//!   another one. `role` of an instance profile is the one role in `Roles`. In a statement, `actions` is `Action`,
//!   `not_actions` is `NotAction`, `resources` is `Resource`, `not_resources` is `NotResource`, `conditions` is `Condition`,
//!   and `principals` is `Principal`. `principal_service` is `Service` in `Principal`. In a principal, `account`, `role` and
//!   `aws` are `AWS`, and `oidc_provider`, `saml_provider` and `federated` are `Federated`.
//! - Route 53: `load_balancer` of an alias target is its `DNSName` and its `HostedZoneId`. `tags` of a hosted zone is
//!   `HostedZoneTags`.
//! - RDS: `name` of a database is `DBInstanceIdentifier`, and `description` of a subnet group is `DBSubnetGroupDescription`. castor always sets `ManageMasterUserPassword`.
const alondra = @import("alondra");
const auto_scaling = @import("auto_scaling.zig");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const database = @import("database.zig");
const dhcp_options = @import("dhcp_options.zig");
const ec2_image = @import("ec2_image.zig");
const ec2_instance = @import("ec2_instance.zig");
const flow_log = @import("flow_log.zig");
const iam = @import("iam.zig");
const iam_provider = @import("iam_provider.zig");
const listener = @import("listener.zig");
const listener_action = @import("listener_action.zig");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const network_acl = @import("network_acl.zig");
const network_interface = @import("network_interface.zig");
const prefix_list = @import("prefix_list.zig");
const resource = @import("../resource.zig");
const resource_list = @import("../resource_list.zig");
const route = @import("route.zig");
const route53 = @import("route53.zig");
const rule_condition = @import("rule_condition.zig");
const s3_bucket = @import("s3_bucket.zig");
const s3_bucket_policy = @import("s3_bucket_policy.zig");
const s3_cors = @import("s3_cors.zig");
const s3_encryption = @import("s3_encryption.zig");
const s3_lifecycle = @import("s3_lifecycle.zig");
const s3_object_filter = @import("s3_object_filter.zig");
const s3_replication = @import("s3_replication.zig");
const secrets_manager = @import("secrets_manager.zig");
const security_group = @import("security_group.zig");
const statement = @import("statement.zig");
const transit_gateway = @import("transit_gateway.zig");
const transit_gateway_route_table = @import("transit_gateway_route_table.zig");
const volume = @import("volume.zig");
const vpc_cidr_block = @import("vpc_cidr_block.zig");
const vpc_endpoint = @import("vpc_endpoint.zig");
const vpc_endpoint_service = @import("vpc_endpoint_service.zig");
const vpc_peering_connection = @import("vpc_peering_connection.zig");
const vpn = @import("vpn.zig");
const vpn_tunnel_options = @import("vpn_tunnel_options.zig");

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const ResourceList = resource_list.ResourceList;

pub const Account = location.Account;
pub const Region = location.Region;

/// One declared resource of AWS. The name of the field is the name of the function.
pub const Resource = union(enum) {
    aws_vpc: network.Vpc,
    aws_vpc_cidr_block: vpc_cidr_block.VpcCidrBlock,
    aws_subnet: network.Subnet,
    aws_internet_gateway: network.InternetGateway,
    aws_egress_only_internet_gateway: network.EgressOnlyInternetGateway,
    aws_vpc_gateway_attachment: network.VpcGatewayAttachment,
    aws_nat_gateway: route.NatGateway,
    aws_route_table: route.RouteTable,
    aws_route: route.Route,
    aws_subnet_route_table_association: route.SubnetRouteTableAssociation,
    aws_network_acl: network_acl.NetworkAcl,
    aws_network_acl_entry: network_acl.NetworkAclEntry,
    aws_subnet_network_acl_association: network_acl.SubnetNetworkAclAssociation,
    aws_dhcp_options: dhcp_options.DhcpOptions,
    aws_vpc_dhcp_options_association: dhcp_options.VpcDhcpOptionsAssociation,
    aws_flow_log: flow_log.FlowLog,
    aws_vpc_peering_connection: vpc_peering_connection.VpcPeeringConnection,
    aws_transit_gateway: transit_gateway.TransitGateway,
    aws_transit_gateway_attachment: transit_gateway.TransitGatewayAttachment,
    aws_customer_gateway: vpn.CustomerGateway,
    aws_vpn_gateway: vpn.VpnGateway,
    aws_vpn_connection: vpn.VpnConnection,
    aws_vpn_connection_route: vpn.VpnConnectionRoute,
    aws_transit_gateway_route_table: transit_gateway_route_table.TransitGatewayRouteTable,
    aws_transit_gateway_route_table_association: transit_gateway_route_table.TransitGatewayRouteTableAssociation,
    aws_transit_gateway_route_table_propagation: transit_gateway_route_table.TransitGatewayRouteTablePropagation,
    aws_transit_gateway_route: transit_gateway_route_table.TransitGatewayRoute,
    aws_vpc_endpoint: vpc_endpoint.VpcEndpoint,
    aws_vpc_endpoint_service: vpc_endpoint_service.VpcEndpointService,
    aws_vpc_endpoint_service_permissions: vpc_endpoint_service.VpcEndpointServicePermissions,
    aws_prefix_list: prefix_list.PrefixList,
    aws_security_group: security_group.SecurityGroup,
    aws_image: ec2_image.Image,
    aws_instance: ec2_instance.Instance,
    aws_eip: ec2_instance.Eip,
    aws_network_interface: network_interface.NetworkInterface,
    aws_network_interface_attachment: network_interface.NetworkInterfaceAttachment,
    aws_eip_association: network_interface.EipAssociation,
    aws_launch_template: auto_scaling.LaunchTemplate,
    aws_auto_scaling_group: auto_scaling.AutoScalingGroup,
    aws_load_balancer: load_balancer.LoadBalancer,
    aws_target_group: load_balancer.TargetGroup,
    aws_listener: listener.Listener,
    aws_listener_rule: listener.ListenerRule,
    aws_volume: volume.Volume,
    aws_volume_attachment: volume.VolumeAttachment,
    aws_db_subnet_group: database.DbSubnetGroup,
    aws_db_parameter_group: database.DbParameterGroup,
    aws_db_instance: database.DbInstance,
    aws_s3_bucket: s3_bucket.S3Bucket,
    aws_s3_bucket_policy: s3_bucket_policy.S3BucketPolicy,
    aws_secrets_manager_secret: secrets_manager.SecretsManagerSecret,
    aws_iam_managed_policy: iam.IamManagedPolicy,
    aws_iam_role: iam.IamRole,
    aws_iam_instance_profile: iam.IamInstanceProfile,
    aws_iam_oidc_provider: iam_provider.IamOidcProvider,
    aws_iam_saml_provider: iam_provider.IamSamlProvider,
    aws_route53_hosted_zone: route53.Route53HostedZone,
    aws_route53_record_set: route53.Route53RecordSet,
};

/// The types that a file makes values of, or names in an annotation, besides the resources.
const value_types = .{
    vpc_endpoint.VpcEndpointType,
    transit_gateway.DefaultRouteTableValue,
    vpn.OutsideIpAddressType,
    vpn.TunnelInsideIpVersion,
    vpn.TunnelBandwidth,
    vpn.PreSharedKeyStorage,
    vpn_tunnel_options.IkeVersion,
    vpn_tunnel_options.EncryptionAlgorithm,
    vpn_tunnel_options.IntegrityAlgorithm,
    vpn_tunnel_options.DpdTimeoutAction,
    vpn_tunnel_options.StartupAction,
    vpn_tunnel_options.VpnTunnelOptionsSpecification,
    prefix_list.AddressFamily,
    prefix_list.PrefixListEntry,
    network_acl.RuleAction,
    flow_log.TrafficType,
    security_group.IpProtocol,
    security_group.Ingress,
    security_group.Egress,
    auto_scaling.HealthCheckType,
    load_balancer.LoadBalancerType,
    load_balancer.Scheme,
    load_balancer.SubnetMapping,
    load_balancer.Protocol,
    load_balancer.ProtocolVersion,
    load_balancer.HealthCheckProtocol,
    listener_action.RedirectConfig,
    listener_action.FixedResponseConfig,
    rule_condition.RuleCondition,
    volume.VolumeType,
    database.Engine,
    database.StorageType,
    s3_bucket.Versioning,
    s3_bucket.ObjectOwnership,
    s3_bucket.PublicAccessBlockConfiguration,
    s3_bucket.LoggingConfiguration,
    s3_bucket.RetentionMode,
    s3_bucket.DefaultRetention,
    s3_bucket.ObjectLockConfiguration,
    s3_encryption.SseAlgorithm,
    s3_encryption.BucketEncryption,
    s3_object_filter.RuleStatus,
    s3_lifecycle.TransitionStorageClass,
    s3_lifecycle.Transition,
    s3_lifecycle.NoncurrentVersionTransition,
    s3_lifecycle.NoncurrentVersionExpiration,
    s3_lifecycle.AbortIncompleteMultipartUpload,
    s3_lifecycle.LifecycleRule,
    s3_cors.CorsMethod,
    s3_cors.CorsRule,
    s3_replication.StorageClass,
    s3_replication.ReplicationDestination,
    s3_replication.ReplicationRule,
    statement.Effect,
    statement.Principal,
    statement.Statement,
    route53.RecordType,
    route53.AliasTarget,
};

/// Gives the files every function and type of AWS. The functions add to `resources`, which must not move.
pub fn define(evaluator: *Evaluator, resources: *ResourceList) Error!void {
    inline for (value_types) |Type| try evaluator.define_type(Type);
    try evaluator.define_type(Handle(Account));
    try evaluator.define_type(Handle(Region));
    try evaluator.define_function("aws_account", resources, location.declare_account);
    try evaluator.define_function("aws_region", resources, location.declare_region);
    try evaluator.define("aws", try alondra.create_module(evaluator, "aws", resources, .{ .data = data_source.functions }));
    try resource.define(evaluator, resources, Resource, checks.check_tags);
}
