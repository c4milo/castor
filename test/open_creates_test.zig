//! What castor remembers about a create, so that the next run makes no second resource.
const std = @import("std");
const apply_support = @import("apply_support.zig");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const OpenCreates = castor.open_creates.OpenCreates;
const Run = apply_support.Run;
const State = apply_support.State;
const testing = std.testing;

const empty_state =
    \\{
    \\  "format": 1,
    \\  "open_creates": []
    \\}
    \\
;

const Loss = enum { request, answer };

/// Starts a run that sends the create of a VPC, and gets no answer. Then castor crashes, and starts again. AWS does not show the VPC of
/// a request that it got.
fn crash_after_create(state: *State, loss: Loss) !*Run {
    const run = try Run.start(support.vpc_source);
    errdefer run.end();
    run.state = state;
    switch (loss) {
        .request => {
            run.client.dropped_action = "CreateVpc";
            run.client.dropped_count = 1;
        },
        .answer => run.client.lost_action = "CreateVpc",
    }
    run.self.client.hides_vpcs = true;
    try run.restart();
    while (run.apply.work_of(0).lost_answer == null) try testing.expect(run.poll());
    try testing.expectEqual(@intFromBool(loss == .answer), run.self.client.virginia.service.count(.vpc));
    run.now_ms += 10_000;
    try run.restart();
    return run;
}

test "after a crash, castor looks for the resource for 3 minutes before it creates it again" {
    var state: State = .{};
    const run = try crash_after_create(&state, .request);
    defer run.end();
    const sent_ms = run.now_ms - 10_000;
    while (run.apply.work_of(0).earlier_create_s != null) {
        try testing.expectEqual(0, run.self.client.virginia.service.count(.vpc));
        try testing.expect(run.poll());
    }
    try testing.expect(run.now_ms >= sent_ms + 179_000 and run.now_ms < sent_ms + 240_000);
    run.self.client.hides_vpcs = false;
    try run.finish();
    try run.expect(&.{.created});
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
}

test "after a crash, castor takes the resource that AWS shows late" {
    var state: State = .{};
    const run = try crash_after_create(&state, .answer);
    defer run.end();
    for (0..4) |_| try testing.expect(run.poll());
    run.self.client.hides_vpcs = false;
    try run.finish();
    try run.expect(&.{.ready});
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
}

test "after a crash, castor does not take a resource that another file or other arguments made" {
    var state: State = .{};
    const run = try crash_after_create(&state, .request);
    defer run.end();
    run.self.client.hides_vpcs = false;
    for (0..4) |_| try testing.expect(run.poll());
    // It has no tag castor:source.
    _ = try support.make_vpc(run.self.client.virginia, "10.0.0.0/16");
    try run.finish();
    try run.expect(&.{.failed});
    try testing.expectEqualStrings("Another run created it from another file or with other arguments", run.apply.work_of(0).failure.?.message);
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
    try run.open_creates.save();
    try testing.expect(std.mem.find(u8, state.text(), "\"aws.vpc web\"") != null);
}

test "the create stays open when castor cannot read the new resource" {
    var state: State = .{};
    const run = try Run.start(support.vpc_source);
    defer run.end();
    run.state = &state;
    try run.restart();
    while (!run.apply.work_of(0).is_created) try testing.expect(run.poll());
    run.client.refused_action = "DescribeVpcs";
    run.client.ends_region = true;
    try run.finish();
    try run.expect(&.{.failed});
    try run.open_creates.save();
    run.client.refused_action = "";
    run.self.client.hides_vpcs = true;
    try run.restart();
    for (0..4) |_| try testing.expect(run.poll());
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
    run.self.client.hides_vpcs = false;
    try run.finish();
    try run.expect(&.{.ready});
    try testing.expectEqual(1, run.self.client.virginia.service.count(.vpc));
}

test "a create that AWS refused is not open" {
    var state: State = .{};
    const run = try Run.start(support.vpc_source);
    defer run.end();
    run.state = &state;
    run.client.refused_action = "CreateVpc";
    run.client.is_throttled = true;
    try run.restart();
    for (0..4) |_| try testing.expect(run.poll());
    try testing.expect(std.mem.find(u8, state.text(), "\"aws.vpc web\"") != null);
    run.apply.stop();
    try run.finish();
    try run.expect(&.{.not_created});
    try run.open_creates.save();
    try testing.expectEqualStrings(empty_state, state.text());
}

test "a stop during the search keeps the open create" {
    var state: State = .{};
    const run = try crash_after_create(&state, .request);
    defer run.end();
    for (0..4) |_| try testing.expect(run.poll());
    run.apply.stop();
    try run.finish();
    try run.expect(&.{.stopped});
    try run.open_creates.save();
    try testing.expect(std.mem.find(u8, state.text(), "\"aws.vpc web\"") != null);
}

test "castor sends no create that it cannot write down" {
    var state: State = .{};
    const run = try Run.start(support.vpc_source);
    defer run.end();
    run.state = &state;
    try run.restart();
    state.is_full = true;
    try run.finish();
    try run.expect(&.{.failed});
    try testing.expectEqual(0, run.self.client.virginia.service.count(.vpc));
    try testing.expectEqualStrings("castor could not write its state, so it did not send the create", run.apply.work_of(0).failure.?.message);
}

test "the creates of a run that worked stay open until AWS has had the time to show them" {
    var state: State = .{};
    const run = try Run.start(apply_support.network_source);
    defer run.end();
    run.state = &state;
    try run.restart();
    try run.finish();
    try run.open_creates.save();
    try testing.expectEqual(7, std.mem.count(u8, state.text(), "sent_at"));
    // The comparison finds the resources, so the next run waits for nothing.
    try run.restart();
    try run.finish();
    try run.expect(&@as([7]castor.apply.Status, @splat(.same)));
    run.now_ms += 180_000;
    try run.restart();
    try run.open_creates.save();
    try testing.expectEqualStrings(empty_state, state.text());
}

test "castor keeps an open create that the files do not declare, until it is over" {
    var state: State = .{};
    const run = try Run.start(support.vpc_source);
    defer run.end();
    const text =
        \\{"format": 1, "open_creates": [
        \\  {"resource": "aws.vpc old", "account": "111122223333", "region": "us-east-1", "sent_at": 1000},
        \\  {"resource": "aws.vpc web", "account": "111122223333", "region": "eu-west-1", "sent_at": 9000}]}
    ;
    const resources = &run.self.configuration.resources;
    var creates: OpenCreates = try .init(testing.allocator, resources, state.store(), text, 1100);
    defer creates.deinit(testing.allocator);
    // The VPC is in another region than that of the file. Its time is in the future, so the clock went back.
    try testing.expectEqual(null, creates.sent_at[0]);
    try testing.expectEqual(1100, creates.others[1].sent_at);
    state.now_s = 1179;
    try creates.save();
    try testing.expect(std.mem.find(u8, state.text(), "aws.vpc old") != null);
    state.now_s = 1180;
    try creates.save();
    try testing.expect(std.mem.find(u8, state.text(), "aws.vpc old") == null);
    try testing.expect(std.mem.find(u8, state.text(), "eu-west-1") != null);
}

test "the text is an older one only after a change that castor has not written" {
    var state: State = .{};
    const run = try Run.start(support.vpc_source);
    defer run.end();
    var creates: OpenCreates = try .init(testing.allocator, &run.self.configuration.resources, state.store(), "", 1000);
    defer creates.deinit(testing.allocator);
    creates.close(0);
    try testing.expect(!creates.is_changed);
    try creates.open(0);
    try testing.expect(!creates.is_changed);
    creates.close(0);
    try testing.expect(creates.is_changed);
    try creates.save();
    try testing.expect(!creates.is_changed);
}

test "castor refuses a state that it cannot read" {
    var state: State = .{};
    const run = try Run.start(support.vpc_source);
    defer run.end();
    const resources = &run.self.configuration.resources;
    for ([_]struct { []const u8, OpenCreates.InitError }{
        .{ "{", error.InvalidState },
        .{ "{\"format\": 1}", error.InvalidState },
        .{ "{\"format\": 2, \"creates\": {}}", error.NewerState },
    }) |case| try testing.expectError(case[1], OpenCreates.init(testing.allocator, resources, state.store(), case[0], 1000));
}

/// A store whose writes take some time.
const SlowStore = struct {
    time_s: u64 = 1_000,
    /// For each write. After the last one, a write takes no time.
    delays_s: []const u64,
    writes: usize = 0,

    fn store(slow: *SlowStore) castor.open_creates.Store {
        return .{ .context = slow, .write = write, .now_s = now_s, .help = help };
    }

    fn write(context: *anyopaque, _: []const u8) error{StateNotWritten}!void {
        const slow: *SlowStore = @ptrCast(@alignCast(context));
        if (slow.writes < slow.delays_s.len) slow.time_s += slow.delays_s[slow.writes];
        slow.writes += 1;
    }

    fn now_s(context: *anyopaque) u64 {
        const slow: *const SlowStore = @ptrCast(@alignCast(context));
        return slow.time_s;
    }

    fn help(_: *anyopaque) []const u8 {
        return "";
    }
};

test "a create goes out soon after the time in the state" {
    const run = try Run.start(support.vpc_source);
    defer run.end();
    const resources = &run.self.configuration.resources;
    for ([_]struct { []const u64, ?u64 }{ .{ &.{10}, 1_000 }, .{ &.{ 150, 2 }, 1_150 }, .{ &.{ 150, 150 }, null } }) |case| {
        var slow: SlowStore = .{ .delays_s = case[0] };
        var creates: OpenCreates = try .init(testing.allocator, resources, slow.store(), "", slow.time_s);
        defer creates.deinit(testing.allocator);
        if (case[1]) |sent_at| {
            try creates.open(0);
            try testing.expectEqual(sent_at, creates.sent_at[0]);
        } else try testing.expectError(error.StateNotWritten, creates.open(0));
    }
}
