//! Amazon EC2.
const types = @import("types.zig");

pub const service = types.service_metadata;

pub const Filter = types.Filter;
pub const ResourceType = types.ResourceType;
pub const Tag = types.Tag;
pub const TagSpecification = types.TagSpecification;

pub const AttachInternetGateway = types.AttachInternetGateway;
/// Not idempotent: two requests make two gateways.
pub const CreateInternetGateway = types.CreateInternetGateway;
/// Not idempotent: AWS refuses a second subnet with the same block, because the two overlap.
pub const CreateSubnet = types.CreateSubnet;
/// Gives each resource each tag. A tag replaces the one that has the same key.
pub const CreateTags = types.CreateTags;
/// Not idempotent: two requests make two VPCs.
pub const CreateVpc = types.CreateVpc;
/// Lists the zones that the account has in the region.
pub const DescribeAvailabilityZones = types.DescribeAvailabilityZones;
/// Lists the instance types that a location has. The location is the region, unless `location_type` asks for zones.
pub const DescribeInstanceTypeOfferings = types.DescribeInstanceTypeOfferings;
pub const DescribeInternetGateways = types.DescribeInternetGateways;
pub const DescribeSubnets = types.DescribeSubnets;
/// Gives one attribute. `DescribeVpcs` gives none of them.
pub const DescribeVpcAttribute = types.DescribeVpcAttribute;
pub const DescribeVpcs = types.DescribeVpcs;
pub const ModifySubnetAttribute = types.ModifySubnetAttribute;
pub const ModifyVpcAttribute = types.ModifyVpcAttribute;
