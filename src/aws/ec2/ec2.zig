//! Amazon EC2.
//!
//! A request with a `client_token` is idempotent: AWS answers a repeat with the resource that the first one made.
const blob = @import("../blob.zig");
const request_rate = @import("request_rate.zig");
const types = @import("types.zig");

pub const service = types.service_metadata;
pub const RequestRate = request_rate.RequestRate;
/// How many requests of an operation an account can send. Of the operations that write, it
/// takes only those in `request_rate.zig`.
pub const request_rate_of = request_rate.of;
pub const is_repeatable = request_rate.is_repeatable;

pub const Blob = blob.Blob;
pub const Filter = types.Filter;
pub const IpPermission = types.IpPermission;
pub const IpRange = types.IpRange;
pub const LaunchTemplateData = types.RequestLaunchTemplateData;
pub const ResourceType = types.ResourceType;
pub const Tag = types.Tag;
pub const TagSpecification = types.TagSpecification;
pub const UserIdGroupPair = types.UserIdGroupPair;
pub const VolumeType = types.VolumeType;

/// Not idempotent: two requests take two Elastic IP addresses.
pub const AllocateAddress = types.AllocateAddress;
/// Gives an instance or a network interface an Elastic IP address. With `allow_reassociation`, AWS takes the address from
/// the one that has it. AWS takes an `instance_id` only when the instance has exactly one network interface.
pub const AssociateAddress = types.AssociateAddress;
/// Not idempotent: AWS refuses it when the subnet has a route table of its own already.
pub const AssociateRouteTable = types.AssociateRouteTable;
pub const AttachInternetGateway = types.AttachInternetGateway;
/// Not idempotent: AWS refuses it when the interface is attached already. When AWS terminates the instance, it keeps an
/// interface that this request attached.
pub const AttachNetworkInterface = types.AttachNetworkInterface;
/// Not idempotent: AWS refuses it when the volume is attached already.
pub const AttachVolume = types.AttachVolume;
/// Not idempotent: AWS refuses a rule that the group has already. A new group has a rule that lets all traffic out.
pub const AuthorizeSecurityGroupEgress = types.AuthorizeSecurityGroupEgress;
/// Not idempotent: AWS refuses a rule that the group has already.
pub const AuthorizeSecurityGroupIngress = types.AuthorizeSecurityGroupIngress;
/// Not idempotent: two requests make two gateways.
pub const CreateInternetGateway = types.CreateInternetGateway;
pub const CreateLaunchTemplate = types.CreateLaunchTemplate;
/// Adds a version, and leaves the default version as it is.
pub const CreateLaunchTemplateVersion = types.CreateLaunchTemplateVersion;
/// A public NAT gateway in one zone.
pub const CreateNatGateway = types.CreateNatGateway;
pub const CreateNetworkInterface = types.CreateNetworkInterface;
/// Not idempotent: AWS refuses a second route to the same destination.
pub const CreateRoute = types.CreateRoute;
pub const CreateRouteTable = types.CreateRouteTable;
/// Not idempotent: AWS refuses a second group with the same name in the VPC.
pub const CreateSecurityGroup = types.CreateSecurityGroup;
/// Not idempotent: AWS refuses a second subnet with the same block, because the two overlap.
pub const CreateSubnet = types.CreateSubnet;
/// Gives each resource each tag. A tag replaces the one that has the same key.
pub const CreateTags = types.CreateTags;
pub const CreateVolume = types.CreateVolume;
/// Not idempotent: two requests make two VPCs.
pub const CreateVpc = types.CreateVpc;
/// A gateway endpoint, which leads from route tables to Amazon S3 or DynamoDB.
pub const CreateVpcEndpoint = types.CreateVpcEndpoint;
pub const DescribeAddresses = types.DescribeAddresses;
/// Lists the zones that the account has in the region.
pub const DescribeAvailabilityZones = types.DescribeAvailabilityZones;
pub const DescribeCustomerGateways = types.DescribeCustomerGateways;
pub const DescribeDhcpOptions = types.DescribeDhcpOptions;
pub const DescribeEgressOnlyInternetGateways = types.DescribeEgressOnlyInternetGateways;
pub const DescribeFlowLogs = types.DescribeFlowLogs;
pub const DescribeImages = types.DescribeImages;
/// Gives one attribute. `DescribeInstances` gives neither the user data nor the protection from termination.
pub const DescribeInstanceAttribute = types.DescribeInstanceAttribute;
/// Lists the instance types that a location has. The location is the region, unless `location_type` asks for zones.
pub const DescribeInstanceTypeOfferings = types.DescribeInstanceTypeOfferings;
/// Gives what each instance type has, such as its architecture.
pub const DescribeInstanceTypes = types.DescribeInstanceTypes;
pub const DescribeInstances = types.DescribeInstances;
pub const DescribeInternetGateways = types.DescribeInternetGateways;
/// Gives what a launch template says, with its user data in base64. `DescribeLaunchTemplates` gives none of it.
pub const DescribeLaunchTemplateVersions = types.DescribeLaunchTemplateVersions;
pub const DescribeLaunchTemplates = types.DescribeLaunchTemplates;
/// Lists the prefix lists of the account and those of AWS. No filter takes a tag.
pub const DescribeManagedPrefixLists = types.DescribeManagedPrefixLists;
pub const DescribeNatGateways = types.DescribeNatGateways;
pub const DescribeNetworkAcls = types.DescribeNetworkAcls;
pub const DescribeNetworkInterfaces = types.DescribeNetworkInterfaces;
/// Gives the regions that the account has enabled.
pub const DescribeRegions = types.DescribeRegions;
pub const DescribeRouteTables = types.DescribeRouteTables;
/// Gives each rule of a group with its ID.
pub const DescribeSecurityGroupRules = types.DescribeSecurityGroupRules;
pub const DescribeSecurityGroups = types.DescribeSecurityGroups;
/// Without an owner, AWS gives the public snapshots of all accounts too.
pub const DescribeSnapshots = types.DescribeSnapshots;
pub const DescribeSubnets = types.DescribeSubnets;
/// Lists the tags of the resources of every type. No filter is necessary, and one takes the key.
pub const DescribeTags = types.DescribeTags;
/// Lists the attachments of each type, such as those of VPN connections, with the route table of each one.
pub const DescribeTransitGatewayAttachments = types.DescribeTransitGatewayAttachments;
/// No filter takes a tag.
pub const DescribeTransitGatewayRouteTables = types.DescribeTransitGatewayRouteTables;
/// No filter takes a tag.
pub const DescribeTransitGatewayVpcAttachments = types.DescribeTransitGatewayVpcAttachments;
pub const DescribeTransitGateways = types.DescribeTransitGateways;
pub const DescribeVolumes = types.DescribeVolumes;
/// Gives one attribute. `DescribeVpcs` gives none of them.
pub const DescribeVpcAttribute = types.DescribeVpcAttribute;
/// Lists the endpoint services that the account offers.
pub const DescribeVpcEndpointServiceConfigurations = types.DescribeVpcEndpointServiceConfigurations;
pub const DescribeVpcEndpointServicePermissions = types.DescribeVpcEndpointServicePermissions;
pub const DescribeVpcEndpoints = types.DescribeVpcEndpoints;
pub const DescribeVpcPeeringConnections = types.DescribeVpcPeeringConnections;
pub const DescribeVpcs = types.DescribeVpcs;
/// The answer of AWS has the keys of the tunnels. The output leaves them out.
pub const DescribeVpnConnections = types.DescribeVpnConnections;
pub const DescribeVpnGateways = types.DescribeVpnGateways;
pub const GetManagedPrefixListEntries = types.GetManagedPrefixListEntries;
pub const GetTransitGatewayRouteTablePropagations = types.GetTransitGatewayRouteTablePropagations;
pub const ModifySubnetAttribute = types.ModifySubnetAttribute;
pub const ModifyVpcAttribute = types.ModifyVpcAttribute;
/// Makes an AMI from snapshots. Not idempotent, but AWS refuses a second AMI with the same name in the region.
pub const RegisterImage = types.RegisterImage;
pub const RunInstances = types.RunInstances;
/// Gives the routes of a table of a transit gateway. It needs a filter.
pub const SearchTransitGatewayRoutes = types.SearchTransitGatewayRoutes;
