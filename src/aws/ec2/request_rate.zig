//! How many requests EC2 takes from an account in a region, for each operation.
//!
//! The numbers come from "Request throttling for the Amazon EC2 API" in the Amazon EC2 API Reference. AWS can give an account
//! other ones.
const std = @import("std");
const ec2 = @import("ec2.zig");

/// The bucket of tokens of one operation. Each request takes a token.
pub const RequestRate = struct {
    capacity: u32,
    /// The tokens that the bucket gets each second.
    tokens_per_second: u32,
};

/// The rate of an operation. Of those that write, only the ones in `writes` have one.
pub fn of(comptime Operation: type) RequestRate {
    comptime std.debug.assert(Operation.service == ec2.service);
    if (comptime !is_read(Operation.action)) return comptime write_of(Operation).rate;
    // Only for a request that asks for pages, or for IDs.
    const is_paged = Operation == ec2.DescribeInstances or Operation == ec2.DescribeVolumes;
    return .{ .capacity = 100, .tokens_per_second = if (is_paged) 100 else 20 };
}

/// Whether a client can send the operation again when it does not know if AWS did the work of the first attempt. If not, a
/// second attempt could make a second resource, so the client must look for the first one before.
pub fn is_repeatable(comptime Operation: type) bool {
    return comptime is_read(Operation.action) or write_of(Operation).is_repeatable;
}

const Write = struct {
    Operation: type,
    rate: RequestRate = .{ .capacity = 50, .tokens_per_second = 5 },
    is_repeatable: bool,
};

/// The default rate is the one of AWS for an operation that changes something and has no line of its own in the table.
const writes = [_]Write{
    .{ .Operation = ec2.AllocateAddress, .is_repeatable = false },
    // The second attempt gets an error, although the first one attached the gateway.
    .{ .Operation = ec2.AttachInternetGateway, .is_repeatable = false },
    .{ .Operation = ec2.CreateInternetGateway, .is_repeatable = false },
    // It has a client token.
    .{ .Operation = ec2.CreateNatGateway, .rate = .{ .capacity = 10, .tokens_per_second = 1 }, .is_repeatable = true },
    .{ .Operation = ec2.CreateSubnet, .is_repeatable = false },
    .{ .Operation = ec2.CreateVpc, .is_repeatable = false },
    .{ .Operation = ec2.ModifySubnetAttribute, .is_repeatable = true },
    .{ .Operation = ec2.ModifyVpcAttribute, .is_repeatable = true },
    .{ .Operation = ec2.RegisterImage, .is_repeatable = false },
};

fn write_of(comptime Operation: type) Write {
    for (writes) |write| {
        if (write.Operation == Operation) return write;
    }
    @compileError(Operation.action ++ " writes, so it needs a rate and a rule for another attempt");
}

fn is_read(action: []const u8) bool {
    for ([_][]const u8{ "Describe", "Get", "Search" }) |verb| {
        if (std.mem.startsWith(u8, action, verb)) return true;
    }
    return false;
}

test "a list of instances has a larger rate than their attributes" {
    try std.testing.expectEqual(RequestRate{ .capacity = 100, .tokens_per_second = 100 }, of(ec2.DescribeInstances));
    try std.testing.expectEqual(RequestRate{ .capacity = 100, .tokens_per_second = 20 }, of(ec2.DescribeInstanceAttribute));
    try std.testing.expectEqual(RequestRate{ .capacity = 100, .tokens_per_second = 20 }, of(ec2.SearchTransitGatewayRoutes));
}

test "an operation that writes is not a read" {
    for ([_][]const u8{ "CreateVpc", "RunInstances", "ModifyVpcAttribute" }) |action| try std.testing.expect(!is_read(action));
}

test "a write has the rate of AWS, and only some can go out again" {
    try std.testing.expectEqual(RequestRate{ .capacity = 50, .tokens_per_second = 5 }, of(ec2.CreateVpc));
    try std.testing.expectEqual(RequestRate{ .capacity = 10, .tokens_per_second = 1 }, of(ec2.CreateNatGateway));
    try std.testing.expect(!is_repeatable(ec2.CreateVpc));
    try std.testing.expect(is_repeatable(ec2.CreateNatGateway));
    try std.testing.expect(is_repeatable(ec2.DescribeVpcs));
}

test "a create that AWS can repeat has a client token" {
    inline for (writes) |write| {
        if (comptime !std.mem.startsWith(u8, write.Operation.action, "Create")) continue;
        try std.testing.expectEqual(@hasField(write.Operation, "client_token"), write.is_repeatable);
    }
}
