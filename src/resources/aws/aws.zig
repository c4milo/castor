//! The resources of AWS that a file can declare. Each one is a Zig struct, whose fields are the named arguments of a
//! function in the module `aws`. The function has the name of its field in `Resource`.
//!
//! The names are those of AWS CloudFormation. A function has the name of the resource type: `AWS::EC2::VPCEndpoint` is
//! `aws.vpc_endpoint`. The functions of S3, IAM, ECR, Route 53 and Secrets Manager have the service in their
//! names too, such as `aws.s3_bucket`. An argument has the name of the property: `CidrBlock` is `cidr_block`. A property with the ID or the
//! ARN of another resource takes the resource itself: `VpcId` is `vpc`. These names differ:
//!
//! - `region` and `account` are castor's own. They say where the resource belongs.
//! - `StateBucket` is castor's own. It says where castor keeps the state of a project, and is not a resource.
//! - `name` is `RoleName`, `BucketName`, `GroupName` and so on, where AWS puts the type in the name of the property. Where
//!   AWS has no name for the resource, it becomes the tag `castor:name`.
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
//!   CloudFormation has no resource type for an AMI, so `aws.image` has the name in the API of EC2, as in `RegisterImage`
//!   and `DescribeImages`. `uefi_data` is `UefiData` there, and `snapshot` is `SnapshotId` of the root volume. `image` of an
//!   instance and of a launch template is `ImageId`, for an AMI of the files. CloudFormation has no resource type for a
//!   snapshot either. The API of EC2 calls it `Snapshot`. `aws.ebs_snapshot` has the service in its name, because RDS has
//!   snapshots too. Its `disk_image` is castor's own.
//! - ECR: `name` of a repository is `RepositoryName`. CloudFormation has no resource type for an image, so `aws.ecr_image`
//!   has the name in the API of ECR, as in `PutImage`. Its `oci_image` is castor's own.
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
//!   `s3_object` is an `Object` in the API of S3, because CloudFormation has no such type. Its `prefix` is the start of its `Key`, and `iso_image`
//!   is castor's own.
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
const ebs_snapshot = @import("ebs_snapshot.zig");
const ec2_image = @import("ec2_image.zig");
const ec2_instance = @import("ec2_instance.zig");
const ecr = @import("ecr.zig");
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
const s3_object = @import("s3_object.zig");
const s3_object_filter = @import("s3_object_filter.zig");
const s3_replication = @import("s3_replication.zig");
const s3_website = @import("s3_website.zig");
const secrets_manager = @import("secrets_manager.zig");
const security_group = @import("security_group.zig");
const state_bucket = @import("state_bucket.zig");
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

/// One declared resource of AWS. The name of the field is the name of the function in the module `aws`.
pub const Resource = union(enum) {
    vpc: network.Vpc,
    vpc_cidr_block: vpc_cidr_block.VpcCidrBlock,
    subnet: network.Subnet,
    internet_gateway: network.InternetGateway,
    egress_only_internet_gateway: network.EgressOnlyInternetGateway,
    vpc_gateway_attachment: network.VpcGatewayAttachment,
    nat_gateway: route.NatGateway,
    route_table: route.RouteTable,
    route: route.Route,
    subnet_route_table_association: route.SubnetRouteTableAssociation,
    network_acl: network_acl.NetworkAcl,
    network_acl_entry: network_acl.NetworkAclEntry,
    subnet_network_acl_association: network_acl.SubnetNetworkAclAssociation,
    dhcp_options: dhcp_options.DhcpOptions,
    vpc_dhcp_options_association: dhcp_options.VpcDhcpOptionsAssociation,
    flow_log: flow_log.FlowLog,
    vpc_peering_connection: vpc_peering_connection.VpcPeeringConnection,
    transit_gateway: transit_gateway.TransitGateway,
    transit_gateway_attachment: transit_gateway.TransitGatewayAttachment,
    customer_gateway: vpn.CustomerGateway,
    vpn_gateway: vpn.VpnGateway,
    vpn_connection: vpn.VpnConnection,
    vpn_connection_route: vpn.VpnConnectionRoute,
    transit_gateway_route_table: transit_gateway_route_table.TransitGatewayRouteTable,
    transit_gateway_route_table_association: transit_gateway_route_table.TransitGatewayRouteTableAssociation,
    transit_gateway_route_table_propagation: transit_gateway_route_table.TransitGatewayRouteTablePropagation,
    transit_gateway_route: transit_gateway_route_table.TransitGatewayRoute,
    vpc_endpoint: vpc_endpoint.VpcEndpoint,
    vpc_endpoint_service: vpc_endpoint_service.VpcEndpointService,
    vpc_endpoint_service_permissions: vpc_endpoint_service.VpcEndpointServicePermissions,
    prefix_list: prefix_list.PrefixList,
    security_group: security_group.SecurityGroup,
    ebs_snapshot: ebs_snapshot.EbsSnapshot,
    image: ec2_image.Image,
    instance: ec2_instance.Instance,
    eip: ec2_instance.Eip,
    network_interface: network_interface.NetworkInterface,
    network_interface_attachment: network_interface.NetworkInterfaceAttachment,
    eip_association: network_interface.EipAssociation,
    launch_template: auto_scaling.LaunchTemplate,
    auto_scaling_group: auto_scaling.AutoScalingGroup,
    load_balancer: load_balancer.LoadBalancer,
    target_group: load_balancer.TargetGroup,
    listener: listener.Listener,
    listener_rule: listener.ListenerRule,
    volume: volume.Volume,
    volume_attachment: volume.VolumeAttachment,
    db_subnet_group: database.DbSubnetGroup,
    db_parameter_group: database.DbParameterGroup,
    db_instance: database.DbInstance,
    ecr_repository: ecr.EcrRepository,
    ecr_image: ecr.EcrImage,
    s3_bucket: s3_bucket.S3Bucket,
    s3_bucket_policy: s3_bucket_policy.S3BucketPolicy,
    s3_object: s3_object.S3Object,
    secrets_manager_secret: secrets_manager.SecretsManagerSecret,
    iam_managed_policy: iam.IamManagedPolicy,
    iam_role: iam.IamRole,
    iam_instance_profile: iam.IamInstanceProfile,
    iam_oidc_provider: iam_provider.IamOidcProvider,
    iam_saml_provider: iam_provider.IamSamlProvider,
    route53_hosted_zone: route53.Route53HostedZone,
    route53_record_set: route53.Route53RecordSet,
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
    s3_website.WebsiteConfiguration,
    statement.Effect,
    statement.Principal,
    statement.Statement,
    route53.RecordType,
    route53.AliasTarget,
};

/// The members of the module `aws`.
const functions: resource.WithDeclarations(.{
    .account = location.declare_account,
    .region = location.declare_region,
    .data = data_source.functions,
    .StateBucket = state_bucket.declare,
}, .aws, checks.check_tags) = .{};

/// Gives the files every function and type of AWS. The functions add to `resources`, which must not move.
pub fn define(evaluator: *Evaluator, resources: *ResourceList) Error!void {
    inline for (value_types) |Type| try evaluator.define_type(Type);
    try evaluator.define_type(Handle(Account));
    try evaluator.define_type(Handle(Region));
    try resource.define_types(evaluator, Resource);
    try evaluator.define("aws", try alondra.create_module(evaluator, "aws", resources, functions));
}
