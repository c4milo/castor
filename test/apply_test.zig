//! Creates resources at the fake EC2, and loses answers, refuses requests and stops on the way.
const std = @import("std");
const apply_support = @import("apply_support.zig");
const castor = @import("castor");
const ec2 = @import("aws").ec2;
const fake = @import("fake");
const support = @import("comparison_support.zig");

const Run = apply_support.Run;
const Status = castor.apply.Status;
const Test = support.Test;
const testing = std.testing;

const address = apply_support.address;
const attachment = apply_support.attachment;
const nat = apply_support.nat;
const network_source = apply_support.network_source;
const private = apply_support.private;
const public = apply_support.public;
const web = apply_support.web;

test "a second run has nothing to do after a first one that created all" {
    const run = try Run.start(network_source);
    defer run.end();
    try run.finish();
    try run.expect(&@as([7]Status, @splat(.created)));
    run.clear();
    run.self.comparison.clear();
    try run.begin();
    try run.expect(&@as([7]Status, @splat(.same)));
    try run.finish();
    try testing.expectEqual(0, run.self.comparison.undeclared.items.len);
}

test "castor finds the resource of a create that lost its answer" {
    for ([_][]const u8{ "CreateVpc", "CreateSubnet", "CreateInternetGateway", "AttachInternetGateway", "AllocateAddress", "CreateNatGateway" }) |action| {
        const run = try Run.start(network_source);
        defer run.end();
        run.client.lost_action = action;
        try run.finish();
        try run.expect(&@as([7]Status, @splat(.created)));
        try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
        try testing.expectEqual(2, run.self.client.virginia.service.count(.subnet));
        try testing.expectEqual(1, run.self.client.virginia.service.count(.@"internet-gateway"));
        try testing.expectEqual(1, run.self.client.virginia.service.count(.@"elastic-ip"));
        try testing.expectEqual(1, run.self.client.virginia.service.count(.natgateway));
    }
}

test "castor never sends a create again, and says that it does not know whether AWS made the resource" {
    const run = try Run.start(support.vpc_source);
    defer run.end();
    run.client.dropped_action = "CreateVpc";
    run.client.dropped_count = 2;
    try run.finish();
    try run.expect(&.{.failed});
    try testing.expectEqual(1, run.client.dropped_count);
    try testing.expect(run.apply.work_of(web).lost_answer != null);
    try testing.expect(run.now_ms >= 181_000 and run.now_ms < 300_000);
    // The searches worked, so the other requests in the region can work too.
    try testing.expect(!run.apply.work_of(web).failure.?.ends_region);
}

test "an earlier wait for a limit does not shorten the search for a lost resource" {
    const run = try Run.start(support.vpc_source);
    defer run.end();
    run.client.refused_action = "CreateVpc";
    run.client.is_throttled = true;
    while (run.now_ms < 150_000) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    run.client.refused_action = "";
    run.client.lost_action = "CreateVpc";
    while (run.apply.work_of(web).lost_answer == null) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    // The deadline of the throttled requests has passed when the first search fails.
    run.now_ms = 200_000;
    run.client.dropped_action = "DescribeVpcs";
    run.client.dropped_count = 1;
    try run.finish();
    try run.expect(&.{.created});
    try testing.expectEqual(0, run.client.dropped_count);
}

test "a request that fails for a short time does not shorten the wait for a NAT gateway" {
    const run = try Run.start(network_source);
    defer run.end();
    const actual = try create_gateway(run, "pending");
    run.client.dropped_action = "DescribeNatGateways";
    run.client.dropped_count = 3;
    while (run.now_ms < 800_000) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    try testing.expectEqual(0, run.client.dropped_count);
    actual.state = "available";
    try run.finish();
    try run.expect(&@as([7]Status, @splat(.created)));
}

test "castor waits when AWS gets too many requests" {
    for ([_][]const u8{ "CreateSubnet", "ModifySubnetAttribute", "DescribeNatGateways" }) |action| {
        const run = try Run.start(network_source);
        defer run.end();
        run.client.refused_action = action;
        run.client.is_throttled = true;
        while (run.now_ms < 60_000) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
        try testing.expectEqual(0, run.apply.counts().get(.failed));
        run.client.refused_action = "";
        try run.finish();
        try run.expect(&@as([7]Status, @splat(.created)));
    }
}

test "a refusal stops what needs the resource, and nothing else" {
    const run = try Run.start(network_source);
    defer run.end();
    run.client.refused_action = "AllocateAddress";
    try run.finish();
    try run.expect(&.{ .created, .created, .created, .created, .created, .failed, .skipped });
    try testing.expectEqual(address, run.apply.items[nat].cause);
    try testing.expectEqualStrings("VpcLimitExceeded", run.apply.work_of(address).failure.?.code);
    try testing.expectEqualStrings("the account has too many", run.apply.work_of(address).failure.?.message);
}

test "what needs a skipped resource has the first failure as its cause" {
    const run = try Run.start(network_source);
    defer run.end();
    run.client.refused_action = "CreateVpc";
    try run.finish();
    try run.expect(&.{ .failed, .created, .skipped, .skipped, .skipped, .created, .skipped });
    for ([_]usize{ attachment, public, private, nat }) |index| try testing.expectEqual(web, run.apply.items[index].cause);
}

test "a failure that stops each request in a region does not stop the other regions" {
    const source = try std.mem.concat(testing.allocator, u8, &.{
        network_source,
        \\ireland = aws.region(account = production, name = "eu-west-1")
        \\aws.internet_gateway(name = "ireland", region = ireland)
        \\
    });
    defer testing.allocator.free(source);
    const run = try Run.start(source);
    defer run.end();
    run.client.refused_action = "CreateVpc";
    run.client.ends_region = true;
    try run.finish();
    try run.expect(&.{ .failed, .not_created, .skipped, .skipped, .skipped, .not_created, .skipped, .created });
    try testing.expectEqualStrings("Get new credentials", run.apply.work_of(web).failure.?.help);
}

test "the next run goes on after a stop at any step" {
    var steps: usize = 0;
    while (try stop_after(steps)) steps += 1;
    try testing.expect(steps > 7);
}

/// Returns whether the run had more to do after so many steps.
fn stop_after(steps: usize) !bool {
    const run = try Run.start(network_source);
    defer run.end();
    for (0..steps) |_| run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms) orelse return false);
    run.apply.stop();
    try run.finish();
    for (run.apply.items) |item| try testing.expect(item.status == .created or item.status == .stopped or item.status == .not_created);
    const created = run.apply.counts().get(.created);
    run.clear();
    run.self.comparison.clear();
    // It also checks that castor does not refuse the files.
    try run.begin();
    try testing.expect(run.apply.counts().get(.same) >= created);
    try run.finish();
    try testing.expectEqual(7, run.apply.counts().get(.same) + run.apply.counts().get(.created) + run.apply.counts().get(.ready));
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
    try testing.expectEqual(2, run.self.client.virginia.service.count(.subnet));
    try testing.expectEqual(1, run.self.client.virginia.service.count(.natgateway));
    return true;
}

test "castor makes no second resource when each answer takes long" {
    const run = try Run.start(network_source);
    defer run.end();
    for (0..10_000) |_| {
        _ = run.apply.poll(run.now_ms) orelse break;
        run.now_ms += 40_000;
    }
    try run.expect(&@as([7]Status, @splat(.created)));
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
    try testing.expectEqual(2, run.self.client.virginia.service.count(.subnet));
    try testing.expectEqual(1, run.self.client.virginia.service.count(.natgateway));
}

test "a new resource has the tags of the files and those of castor" {
    const run = try Run.start(support.vpc_source);
    defer run.end();
    try run.finish();
    const output = try run.self.client.virginia.call(ec2.DescribeVpcs{});
    const tags = output.vpcs[0].tags;
    try testing.expectEqual(5, tags.len);
    for ([_][2][]const u8{ .{ "team", "web" }, .{ "stage", "live" }, .{ "castor:project", "shop" }, .{ "castor:name", "web" } }, tags[0..4]) |expected, tag| {
        try testing.expectEqualStrings(expected[0], tag.key.?);
        try testing.expectEqualStrings(expected[1], tag.value.?);
    }
    try testing.expectEqualStrings("castor:source", tags[4].key.?);
    try testing.expectEqual(129, tags[4].value.?.len);
    try testing.expectEqual('/', tags[4].value.?[64]);
}

/// The NAT gateway, after castor has asked for it.
fn create_gateway(run: *Run, state: []const u8) !*fake.Resource {
    run.client.gateway_state = state;
    while (!run.apply.work_of(nat).is_created) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    return run.self.client.virginia.service.find(run.self.states()[nat].found.id.?).?;
}

test "castor waits for a NAT gateway until it is available" {
    const run = try Run.start(network_source);
    defer run.end();
    const actual = try create_gateway(run, "pending");
    while (run.now_ms < 300_000) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    try testing.expectEqual(.running, run.apply.items[nat].status);
    try testing.expectEqual(.wait_until_ready, run.apply.work_of(nat).step);
    actual.state = "available";
    try run.finish();
    try run.expect(&@as([7]Status, @splat(.created)));
}

test "castor waits longer each time before it asks for a NAT gateway again" {
    const run = try Run.start(network_source);
    defer run.end();
    _ = try create_gateway(run, "pending");
    while (run.apply.counts().get(.created) < 6) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    var pauses: [14]u64 = undefined;
    for (&pauses) |*pause| {
        var next_ms = run.now_ms;
        while (next_ms == run.now_ms) next_ms = run.apply.poll(run.now_ms).?;
        pause.* = next_ms - run.now_ms;
        run.now_ms = next_ms;
    }
    const last = std.mem.trimStart(u64, &pauses, &.{ 50, 100, 200, 400, 800, 1_600, 3_200, 6_400, 12_800, 25_600 });
    try testing.expect(last.len >= 4 and last.len < pauses.len);
    for (last) |pause| try testing.expectEqual(30_000, pause);
    for (pauses[0 .. pauses.len - last.len - 1], pauses[1 .. pauses.len - last.len]) |pause, next| try testing.expectEqual(2 * pause, next);
}

test "castor stops waiting for a NAT gateway after the limit" {
    const run = try Run.start(network_source);
    defer run.end();
    _ = try create_gateway(run, "pending");
    try run.finish();
    try testing.expectEqual(.failed, run.apply.items[nat].status);
    try testing.expectEqualStrings("AWS did not make it available in 15 minutes", run.apply.work_of(nat).failure.?.message);
    try testing.expect(run.now_ms >= 900_000 and run.now_ms < 960_000);
}

test "a NAT gateway that AWS cannot make" {
    const run = try Run.start(network_source);
    defer run.end();
    _ = try create_gateway(run, "failed");
    try run.finish();
    try testing.expectEqual(.failed, run.apply.items[nat].status);
    try testing.expect(run.apply.work_of(nat).is_gone);
}

test "castor refuses what it cannot create or change, before the first request" {
    const Reason = std.meta.Tag(@FieldType(castor.apply.Refusal, "reason"));
    for ([_]struct { []const u8, usize, Reason }{
        .{ "table = aws.route_table(name = \"private\", vpc = web)", 1, .create },
        .{ "address = aws.eip(name = \"web\", region = region)", 0, .change },
    }) |case| {
        const source = try std.mem.concat(testing.allocator, u8, &.{ support.vpc_source, case[0] });
        defer testing.allocator.free(source);
        const self = try Test.start(source);
        defer self.end();
        if (case[2] == .change) try self.client.virginia.call(ec2.CreateTags{ .resources = &.{try support.make_vpc(self.client.virginia, "10.0.0.0/16")}, .tags = &.{.{ .key = "team", .value = "other" }} });
        try self.compare();
        const refusal = castor.apply.find_refusal(&self.configuration.resources, &self.comparison).?;
        try testing.expectEqual(case[1], refusal.index);
        try testing.expectEqual(case[2], std.meta.activeTag(refusal.reason));
    }
}

test "castor says that a NAT gateway is there when the stop comes after the answer of AWS" {
    const run = try Run.start(network_source);
    defer run.end();
    while (run.apply.work_of(nat).step != .set_attributes) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    try testing.expectEqual(.running, run.apply.items[nat].status);
    run.apply.stop();
    try run.finish();
    try testing.expectEqual(.created, run.apply.items[nat].status);
}

test "the next run waits for a NAT gateway that AWS still makes" {
    const run = try Run.start(network_source);
    defer run.end();
    const actual = try create_gateway(run, "pending");
    while (run.apply.counts().get(.created) < 6) run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    run.apply.stop();
    try run.finish();
    try testing.expectEqual(.stopped, run.apply.items[nat].status);
    run.clear();
    run.self.comparison.clear();
    try run.begin();
    try testing.expectEqual(1, run.apply.counts().get(.waiting));
    for (0..50) |_| run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms).?);
    try testing.expectEqual(.running, run.apply.items[nat].status);
    actual.state = "available";
    try run.finish();
    try testing.expectEqual(.ready, run.apply.items[nat].status);
    try testing.expectEqual(1, run.self.client.virginia.service.count(.natgateway));
}
