//! Tests what the client knows after a create that failed.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const client_test = @import("aws_client_test.zig");

const Answer = client_test.Answer;
const Fixture = client_test.Fixture;
const testing = std.testing;

const own_identity = client_test.identity("222222222222", "assumed-role/ci/run-42");

/// Sends a create that no client can repeat, and returns why it failed.
fn create_vpc(fixture: *Fixture) !castor.creation.CallFailure {
    const operation: aws.ec2.CreateVpc = .{ .cidr_block = "10.0.0.0/16" };
    _ = fixture.client.call(client_test.no_role, "us-east-1", operation, &fixture.memory) catch |err| return fixture.client.explain_failure(err);
    return error.TestExpectedError;
}

fn ec2_error(status: std.http.Status, comptime code: []const u8, comptime message: []const u8) Answer {
    return .{ .status = status, .body = "<Response><Errors><Error><Code>" ++ code ++ "</Code><Message>" ++ message ++ "</Message></Error></Errors><RequestID>1</RequestID></Response>" };
}

test "castor knows after which failures AWS can have made the resource" {
    for ([_]struct { Answer, castor.creation.CallFailure }{
        .{ ec2_error(.bad_request, "VpcLimitExceeded", "too many"), .{ .code = "VpcLimitExceeded", .message = "too many" } },
        .{ ec2_error(.internal_server_error, "InternalError", "sorry"), .{ .message = "InternalError: sorry", .is_answer_lost = true, .can_pass = true } },
        .{ ec2_error(.internal_server_error, "InsufficientAddressCapacity", "none"), .{ .code = "InsufficientAddressCapacity", .message = "none" } },
        .{ ec2_error(.bad_request, "AuthFailure", "no"), .{ .message = "AuthFailure: no", .ends_region = true } },
        // castor cannot read it.
        .{ .{ .body = "hello" }, .{ .message = "", .is_answer_lost = true, .can_pass = true } },
    }) |case| {
        var fixture: Fixture = undefined;
        try fixture.init(client_test.first, &.{ own_identity, case[0] });
        defer fixture.deinit();
        const failure = try create_vpc(&fixture);
        try testing.expectEqualStrings(case[1].code, failure.code);
        if (case[1].message.len > 0) try testing.expectEqualStrings(case[1].message, failure.message);
        try testing.expectEqual(case[1].is_answer_lost, failure.is_answer_lost);
        try testing.expectEqual(case[1].can_pass, failure.can_pass);
        try testing.expectEqual(case[1].ends_region, failure.ends_region);
        // Only one create went out.
        try fixture.answered.await(testing.io);
    }
}

test "castor hides a text of AWS that has a credential" {
    var fixture: Fixture = undefined;
    try fixture.init(client_test.first, &.{ own_identity, client_test.vpcs });
    defer fixture.deinit();
    try testing.expectEqualStrings("with example-token", fixture.client.visible_text("with example-token"));
    try fixture.describe(client_test.no_role, "us-east-1");
    try testing.expectEqualStrings("the reason", fixture.client.visible_text("the reason"));
    try testing.expect(!std.mem.eql(u8, "with example-token", fixture.client.visible_text("with example-token")));
}

test "castor remembers that AWS can have made the gateway in an earlier attempt" {
    var fixture: Fixture = undefined;
    try fixture.init(client_test.first, &.{ own_identity, ec2_error(.internal_server_error, "InternalError", "sorry"), ec2_error(.bad_request, "NatGatewayLimitExceeded", "too many") });
    defer fixture.deinit();
    const operation: aws.ec2.CreateNatGateway = .{ .subnet_id = "subnet-1", .allocation_id = "eipalloc-1", .client_token = "token" };
    try testing.expectError(error.ServiceError, fixture.client.call(client_test.no_role, "us-east-1", operation, &fixture.memory));
    const failure = fixture.client.explain_failure(error.ServiceError);
    try testing.expectEqualStrings("NatGatewayLimitExceeded", failure.code);
    try testing.expect(failure.is_answer_lost);
}
