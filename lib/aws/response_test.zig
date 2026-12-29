//! Answers in the form of the examples in the API reference of each service.
const std = @import("std");
const auto_scaling = @import("auto_scaling/auto_scaling.zig");
const ec2 = @import("ec2/ec2.zig");
const elastic_load_balancing_v2 = @import("elastic_load_balancing_v2/elastic_load_balancing_v2.zig");
const iam = @import("iam/iam.zig");
const Answer = @import("response.zig").Answer;
const Response = @import("response.zig").Response;

const testing = std.testing;

/// The memory of the last answer.
var storage: [4096]u8 = undefined;

fn read(comptime Operation: type, status: u16, body: []const u8) Response.Error!Answer(Operation) {
    return (Response{ .status = status, .body = body }).read(Operation, .detect(), &storage);
}

test "a role" {
    const role = (try read(iam.GetRole, 200,
        \\<GetRoleResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
        \\  <GetRoleResult>
        \\    <Role>
        \\      <Path>/application/</Path>
        \\      <Arn>arn:aws:iam::123456789012:role/application/web</Arn>
        \\      <RoleName>web</RoleName>
        \\      <AssumeRolePolicyDocument>%7B%22Version%22%3A%222012-10-17%22%7D</AssumeRolePolicyDocument>
        \\      <CreateDate>2026-12-29T12:00:00Z</CreateDate>
        \\      <RoleId>AIDADBQXKRY2EXAMPLE</RoleId>
        \\      <Tags><member><Key>team</Key><Value>api</Value></member><member><Key>stage</Key><Value/></member></Tags>
        \\    </Role>
        \\  </GetRoleResult>
        \\  <ResponseMetadata><RequestId>df37e965-9967-11e1-a4c3-270EXAMPLE04</RequestId></ResponseMetadata>
        \\</GetRoleResponse>
    )).output.role;
    try testing.expectEqualStrings("arn:aws:iam::123456789012:role/application/web", role.arn);
    try testing.expectEqualStrings("%7B%22Version%22%3A%222012-10-17%22%7D", role.assume_role_policy_document.?);
    try testing.expectEqual(2, role.tags.len);
    try testing.expectEqualStrings("api", role.tags[0].value);
    try testing.expectEqualStrings("", role.tags[1].value);
}

test "a load balancer" {
    const load_balancer = (try read(elastic_load_balancing_v2.DescribeLoadBalancers, 200,
        \\<DescribeLoadBalancersResponse xmlns="http://elasticloadbalancing.amazonaws.com/doc/2015-12-01/">
        \\  <DescribeLoadBalancersResult>
        \\    <LoadBalancers>
        \\      <member>
        \\        <LoadBalancerArn>arn:aws:elasticloadbalancing:us-east-1:123456789012:loadbalancer/net/web/50dc6c495c0c9188</LoadBalancerArn>
        \\        <Scheme>internet-facing</Scheme>
        \\        <DNSName>web-50dc6c495c0c9188.elb.us-east-1.amazonaws.com</DNSName>
        \\        <AvailabilityZones>
        \\          <member>
        \\            <SubnetId>subnet-1</SubnetId>
        \\            <ZoneName>us-east-1a</ZoneName>
        \\            <LoadBalancerAddresses><member><AllocationId>eipalloc-1</AllocationId></member></LoadBalancerAddresses>
        \\          </member>
        \\        </AvailabilityZones>
        \\        <State><Code>active</Code></State>
        \\      </member>
        \\    </LoadBalancers>
        \\  </DescribeLoadBalancersResult>
        \\</DescribeLoadBalancersResponse>
    )).output.load_balancers[0];
    try testing.expectEqualStrings("web-50dc6c495c0c9188.elb.us-east-1.amazonaws.com", load_balancer.dns_name.?);
    try testing.expectEqualStrings("active", load_balancer.state.code);
    try testing.expectEqualStrings("eipalloc-1", load_balancer.availability_zones[0].load_balancer_addresses[0].allocation_id.?);
}

test "an auto scaling group" {
    const group = (try read(auto_scaling.DescribeAutoScalingGroups, 200,
        \\<DescribeAutoScalingGroupsResponse xmlns="http://autoscaling.amazonaws.com/doc/2011-01-01/">
        \\  <DescribeAutoScalingGroupsResult>
        \\    <AutoScalingGroups>
        \\      <member>
        \\        <AutoScalingGroupName>web</AutoScalingGroupName>
        \\        <TargetGroupARNs><member>arn:aws:elasticloadbalancing:us-east-1:123456789012:targetgroup/web/1</member></TargetGroupARNs>
        \\        <VPCZoneIdentifier>subnet-1,subnet-2</VPCZoneIdentifier>
        \\        <HealthCheckType>EC2</HealthCheckType>
        \\        <MinSize>1</MinSize>
        \\        <MaxSize>3</MaxSize>
        \\        <DesiredCapacity>2</DesiredCapacity>
        \\        <Instances><member><InstanceId>i-1</InstanceId><LifecycleState>InService</LifecycleState><HealthStatus>Healthy</HealthStatus></member></Instances>
        \\      </member>
        \\    </AutoScalingGroups>
        \\  </DescribeAutoScalingGroupsResult>
        \\</DescribeAutoScalingGroupsResponse>
    )).output.auto_scaling_groups[0];
    try testing.expectEqualStrings("subnet-1,subnet-2", group.vpc_zone_identifier.?);
    try testing.expectEqual(1, group.target_group_arns.len);
    try testing.expectEqual(2, group.desired_capacity);
    try testing.expectEqualStrings("InService", group.instances[0].lifecycle_state);
}

test "instances" {
    const instance = (try read(ec2.RunInstances, 200,
        \\<RunInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
        \\  <requestId>59dbff89-35bd-4eac-99ed-be587EXAMPLE</requestId>
        \\  <reservationId>r-1</reservationId>
        \\  <instancesSet>
        \\    <item>
        \\      <instanceId>i-1</instanceId>
        \\      <instanceState><code>0</code><name>pending</name></instanceState>
        \\      <instanceType>a.type-that-the-model-does-not-know</instanceType>
        \\      <groupSet><item><groupId>sg-1</groupId><groupName>web</groupName></item></groupSet>
        \\      <metadataOptions><state>pending</state><httpTokens>required</httpTokens></metadataOptions>
        \\    </item>
        \\  </instancesSet>
        \\</RunInstancesResponse>
    )).output.instances[0];
    try testing.expectEqualStrings("i-1", instance.instance_id);
    try testing.expectEqualStrings("pending", instance.state.name);
    try testing.expectEqualStrings("a.type-that-the-model-does-not-know", instance.instance_type.?);
    try testing.expectEqualStrings("sg-1", instance.security_groups[0].group_id.?);
    try testing.expectEqualStrings("required", instance.metadata_options.?.http_tokens.?);
}

test "an answer that gives nothing back" {
    _ = (try read(iam.AttachRolePolicy, 200, "<AttachRolePolicyResponse xmlns=\"https://iam.amazonaws.com/doc/2010-05-08/\"><ResponseMetadata><RequestId>1</RequestId></ResponseMetadata></AttachRolePolicyResponse>")).output;
    _ = (try read(elastic_load_balancing_v2.RegisterTargets, 200, "<RegisterTargetsResponse><RegisterTargetsResult/></RegisterTargetsResponse>")).output;
    try testing.expectError(error.UnexpectedRootElement, read(iam.AttachRolePolicy, 200, "<html/>"));
}

test "an answer without what castor needs" {
    try testing.expectError(error.MissingField, read(ec2.CreateVpc, 200, "<CreateVpcResponse/>"));
    try testing.expectError(error.MissingField, read(ec2.CreateVpc, 200, "<CreateVpcResponse><vpc><vpcId>vpc-1</vpcId></vpc></CreateVpcResponse>"));
    try testing.expectError(error.MissingField, read(iam.GetRole, 200, "<GetRoleResponse/>"));
    // stdx reads a list that is not there as an empty one.
    try testing.expectError(error.MissingField, read(ec2.RunInstances, 200, "<RunInstancesResponse/>"));
    try testing.expectError(error.MissingField, read(ec2.AuthorizeSecurityGroupEgress, 200, "<AuthorizeSecurityGroupEgressResponse/>"));
    try testing.expectError(error.MissingField, read(ec2.AuthorizeSecurityGroupIngress, 200, "<AuthorizeSecurityGroupIngressResponse/>"));
    const elb = elastic_load_balancing_v2;
    try testing.expectError(error.MissingField, read(elb.CreateLoadBalancer, 200, "<CreateLoadBalancerResponse><CreateLoadBalancerResult/></CreateLoadBalancerResponse>"));
    try testing.expectError(error.MissingField, read(elb.CreateListener, 200, "<CreateListenerResponse><CreateListenerResult/></CreateListenerResponse>"));
    try testing.expectError(error.MissingField, read(elb.CreateTargetGroup, 200, "<CreateTargetGroupResponse><CreateTargetGroupResult/></CreateTargetGroupResponse>"));
    try testing.expectEqual(0, (try read(ec2.DescribeInstances, 200, "<DescribeInstancesResponse/>")).output.reservations.len);
    try testing.expectError(error.Truncated, read(ec2.CreateVpc, 200, "<CreateVpcResponse>"));
    try testing.expectError(error.DoctypeNotAllowed, read(ec2.CreateVpc, 200, "<!DOCTYPE CreateVpcResponse><CreateVpcResponse/>"));
}

test "errors" {
    const refused = (try read(iam.GetRole, 404,
        \\<ErrorResponse xmlns="https://iam.amazonaws.com/doc/2010-05-08/">
        \\  <Error><Type>Sender</Type><Code>NoSuchEntity</Code><Message>The role with name web cannot be found.</Message></Error>
        \\  <RequestId>4d3fd3d8-0eb4-11e9-9f1e-EXAMPLE11111</RequestId>
        \\</ErrorResponse>
    )).service_error;
    try testing.expectEqual(404, refused.status);
    try testing.expectEqualStrings("NoSuchEntity", refused.code);
    try testing.expectEqualStrings("The role with name web cannot be found.", refused.message);
    try testing.expectEqualStrings("4d3fd3d8-0eb4-11e9-9f1e-EXAMPLE11111", refused.request_id);

    const throttled = (try read(ec2.CreateVpc, 503, "<Response><Errors><Error><Code>RequestLimitExceeded</Code><Message>Request limit exceeded.</Message></Error></Errors><RequestID>1</RequestID></Response>")).service_error;
    try testing.expectEqual(.throttling, throttled.kind());

    for ([_][]const u8{ "", "<html><body>Bad Gateway</body></html>", "<Response><Errors/></Response>" }) |body| {
        const unknown = (try read(ec2.CreateVpc, 502, body)).service_error;
        try testing.expectEqualStrings("", unknown.code);
        try testing.expectEqual(.transient, unknown.kind());
    }
}

test "an answer that is too long for its memory" {
    var short: [8]u8 = undefined;
    const response: Response = .{ .status = 503, .body = "<Response><Errors><Error><Code>RequestLimitExceeded</Code></Error></Errors></Response>" };
    try testing.expectError(error.NoSpaceLeft, response.read(ec2.CreateVpc, .detect(), &short));
}

test "each operation has an answer that compiles" {
    inline for (.{ auto_scaling, ec2, elastic_load_balancing_v2, iam }) |service| {
        @setEvalBranchQuota(10_000);
        inline for (@typeInfo(service).@"struct".decls) |declaration| {
            const value = @field(service, declaration.name);
            if (@TypeOf(value) != type) continue;
            if (@typeInfo(value) != .@"struct" or !@hasDecl(value, "Output")) continue;
            // A page of a proxy is the answer of no operation.
            try testing.expectError(error.UnexpectedRootElement, read(value, 200, "<html/>"));
        }
    }
}
