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

/// For an operation that only reads. An operation that writes needs its own number from the table of AWS, and a rule for another
/// attempt, because AWS may have done the work of the first one.
pub fn of(comptime Operation: type) RequestRate {
    comptime std.debug.assert(Operation.service == ec2.service);
    if (comptime !is_read(Operation.action)) @compileError(Operation.action ++ " writes, so it needs a rate and a rule for another attempt");
    // Only for a request that asks for pages, or for IDs.
    const is_paged = Operation == ec2.DescribeInstances or Operation == ec2.DescribeVolumes;
    return .{ .capacity = 100, .tokens_per_second = if (is_paged) 100 else 20 };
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
