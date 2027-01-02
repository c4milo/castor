//! What castor sends to EC2 to create the networks of network.zig, an elastic IP and a NAT gateway.
//!
//! Each type declares:
//!
//! - `Kind`: how comparison.zig finds the type at AWS. An attachment has none, and has `find` in its place.
//! - `refusal(declared)`, if there are resources of the type that castor cannot create yet: why not.
//! - `create(creator, declared, new)`: sends the request, and returns the ID. `creator` is the `Creator` of creation.zig.
//! - `is_slow`, if AWS needs minutes to make it. castor does not wait for it after Ctrl-C. The next run waits, but cannot change the
//!   resource. So a type with `set_attributes` must not be slow.
//! - `upload(creator, declared, id, work)`, if castor sends contents after the create: sends one request, and returns whether it was the
//!   last one. The next run sends all of them again when AWS does not have the whole contents.
//! - `set_attributes(creator, declared, id)`, if the create cannot set each argument. castor can send these requests again.
//!   `needs_attributes(declared)` then says whether there is something to send.
const std = @import("std");
const aws = @import("aws");
const ec2_instance = @import("ec2_instance.zig");
const eip_comparison = @import("eip_comparison.zig");
const network = @import("network.zig");
const network_comparison = @import("network_comparison.zig");
const New = @import("creation.zig").New;
const route = @import("route.zig");
const route_comparison = @import("route_comparison.zig");

const ec2 = aws.ec2;

pub const Vpc = struct {
    pub const Declared = network.Vpc;
    pub const Kind = network_comparison.Vpc;

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const output = try creator.send(declared, ec2.CreateVpc{ .cidr_block = declared.cidr_block, .tag_specifications = &.{new.tags_for(.vpc)} });
        return output.vpc.vpc_id;
    }

    pub fn needs_attributes(declared: Declared) bool {
        return !declared.enable_dns_support or declared.enable_dns_hostnames;
    }

    /// A new VPC has DNS support, and gives no DNS names. One request changes one attribute.
    pub fn set_attributes(creator: anytype, declared: Declared, id: []const u8) !void {
        if (!declared.enable_dns_support) try creator.send(declared, ec2.ModifyVpcAttribute{ .vpc_id = id, .attribute = .{ .enable_dns_support = .{ .value = false } } });
        if (declared.enable_dns_hostnames) try creator.send(declared, ec2.ModifyVpcAttribute{ .vpc_id = id, .attribute = .{ .enable_dns_hostnames = .{ .value = true } } });
    }
};

pub const Subnet = struct {
    pub const Declared = network.Subnet;
    pub const Kind = network_comparison.Subnet;

    pub fn refusal(declared: Declared) ?[]const u8 {
        return if (declared.ipv6_cidr_block_index != null) "with ipv6_cidr_block_index" else null;
    }

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const output = try creator.send(declared, ec2.CreateSubnet{
            .vpc_id = creator.id_of(declared.vpc),
            .cidr_block = declared.cidr_block,
            .availability_zone = declared.availability_zone,
            .tag_specifications = &.{new.tags_for(.subnet)},
        });
        return output.subnet.subnet_id;
    }

    pub fn needs_attributes(declared: Declared) bool {
        return declared.map_public_ip_on_launch;
    }

    pub fn set_attributes(creator: anytype, declared: Declared, id: []const u8) !void {
        if (declared.map_public_ip_on_launch) try creator.send(declared, ec2.ModifySubnetAttribute{ .subnet_id = id, .attribute = .{ .map_public_ip_on_launch = .{ .value = true } } });
    }
};

pub const InternetGateway = struct {
    pub const Declared = network.InternetGateway;
    pub const Kind = network_comparison.InternetGateway;

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const output = try creator.send(declared, ec2.CreateInternetGateway{ .tag_specifications = &.{new.tags_for(.@"internet-gateway")} });
        return output.internet_gateway.internet_gateway_id;
    }
};

/// It has no ID and no tags. The VPC and the gateway identify it.
pub const VpcGatewayAttachment = struct {
    pub const Declared = network.VpcGatewayAttachment;

    pub fn refusal(declared: Declared) ?[]const u8 {
        return if (declared.vpn_gateway != null) "with vpn_gateway" else null;
    }

    pub fn create(creator: anytype, declared: Declared, _: *const New) !void {
        try creator.send(declared, ec2.AttachInternetGateway{ .internet_gateway_id = creator.id_of(declared.internet_gateway.?), .vpc_id = creator.id_of(declared.vpc) });
    }

    /// Whether the gateway is attached to the VPC.
    pub fn find(creator: anytype, declared: Declared) !bool {
        const gateway_id = creator.id_of(declared.internet_gateway.?);
        const Page = struct {
            gateway_id: []const u8,
            vpc_id: []const u8,
            is_found: *bool,

            pub fn take(page: @This(), output: ec2.DescribeInternetGateways.Output) !void {
                for (output.internet_gateways) |actual| {
                    if (!std.mem.eql(u8, actual.internet_gateway_id, page.gateway_id)) continue;
                    const vpc_id = network_comparison.attached_vpc_id(actual.attachments) orelse continue;
                    if (std.mem.eql(u8, vpc_id, page.vpc_id)) page.is_found.* = true;
                }
            }
        };
        var is_found = false;
        const page: Page = .{ .gateway_id = gateway_id, .vpc_id = creator.id_of(declared.vpc), .is_found = &is_found };
        try creator.reader.each_page(creator.reader.region_of(declared), ec2.DescribeInternetGateways{ .filters = &.{.{ .name = "internet-gateway-id", .values = &.{gateway_id} }} }, page);
        return is_found;
    }
};

pub const Eip = struct {
    pub const Declared = ec2_instance.Eip;
    pub const Kind = eip_comparison.Eip;

    pub fn refusal(declared: Declared) ?[]const u8 {
        return if (declared.instance != null) "with instance" else null;
    }

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const output = try creator.send(declared, ec2.AllocateAddress{ .tag_specifications = &.{new.tags_for(.@"elastic-ip")} });
        return output.allocation_id;
    }
};

pub const NatGateway = struct {
    pub const Declared = route.NatGateway;
    pub const Kind = route_comparison.NatGateway;
    pub const is_slow = {};

    pub fn create(creator: anytype, declared: Declared, new: *const New) ![]const u8 {
        const output = try creator.send(declared, ec2.CreateNatGateway{
            .subnet_id = creator.id_of(declared.subnet),
            .allocation_id = creator.id_of(declared.eip),
            .client_token = new.client_token,
            .tag_specifications = &.{new.tags_for(.natgateway)},
        });
        return output.nat_gateway.nat_gateway_id;
    }
};
