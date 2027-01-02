//! What the tests of `castor apply` share: a run at the fake EC2, with a clock that the test moves.
const std = @import("std");
const castor = @import("castor");
const aws = @import("aws");
const ec2 = aws.ec2;
const stdx = @import("stdx");
const Test = @import("comparison_support.zig").Test;

const Creator = castor.creation.Creator(*Client);
const Status = castor.apply.Status;
const testing = std.testing;

/// A VPC with an internet gateway, two subnets and a NAT gateway.
pub const network_source =
    \\production = aws.account(name = "production", id = "111122223333")
    \\region = aws.region(account = production, name = "us-east-1")
    \\web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16", enable_dns_hostnames = True, tags = {"team": "web"})
    \\gateway = aws.internet_gateway(name = "web", region = region)
    \\attachment = aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
    \\public = aws.subnet(name = "public", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a", map_public_ip_on_launch = True)
    \\private = aws.subnet(name = "private", vpc = web, cidr_block = "10.0.1.0/24", availability_zone = "us-east-1a")
    \\address = aws.eip(name = "nat", region = region)
    \\nat = aws.nat_gateway(name = "nat", subnet = public, eip = address)
    \\
;

/// The client of the run. It can lose an answer or refuse a request.
const Client = struct {
    inner: *@FieldType(Test, "client"),
    /// The operation whose next answer gets lost, after the service did its work.
    lost_action: []const u8 = "",
    /// The operation whose next request does not reach the service.
    dropped_action: []const u8 = "",
    dropped_count: usize = 0,
    refused_action: []const u8 = "",
    is_lost: bool = false,
    ends_region: bool = false,
    is_throttled: bool = false,
    /// The code of the error for `refused_action`.
    refused_code: []const u8 = "VpcLimitExceeded",
    /// What the last call of the service answered with.
    last_code: ?[]const u8 = null,
    next_create: ?castor.open_creates.NextCreate = null,
    /// The state of a new NAT gateway.
    gateway_state: []const u8 = "available",

    pub fn call(client: *Client, account: anytype, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        const action = @TypeOf(operation).action;
        client.is_lost = false;
        client.last_code = null;
        if (client.next_create) |create| try create.write();
        if (std.mem.eql(u8, action, client.refused_action)) return error.ServiceError;
        if (client.dropped_count > 0 and std.mem.eql(u8, action, client.dropped_action)) {
            client.dropped_count -= 1;
            client.is_lost = true;
            return error.ConnectionFailed;
        }
        const output = client.inner.call(account, region, operation, answer) catch |err| {
            if (@TypeOf(operation).service == aws.ebs.service) client.last_code = "ValidationException";
            return err;
        };
        if (@TypeOf(operation) == ec2.CreateNatGateway) client.inner.virginia.service.find(output.nat_gateway.nat_gateway_id).?.state = client.gateway_state;
        if (!std.mem.eql(u8, action, client.lost_action)) return output;
        client.lost_action = "";
        client.is_lost = true;
        return error.ConnectionFailed;
    }

    pub fn explain_failure(client: *const Client, err: anyerror) castor.creation.CallFailure {
        if (err != error.ServiceError) return .{ .message = "no answer", .is_answer_lost = client.is_lost, .can_pass = client.is_lost, .ends_region = true };
        if (client.is_throttled) return .{ .message = "too many requests", .can_pass = true, .is_throttled = true };
        return .{ .code = client.last_code orelse client.refused_code, .message = "the account has too many", .help = if (client.ends_region) "Get new credentials" else "", .ends_region = client.ends_region };
    }

    pub fn write_before_send(client: *Client, next_create: ?castor.open_creates.NextCreate) void {
        client.next_create = next_create;
    }

    pub fn visible_text(_: *const Client, text: []const u8) []const u8 {
        return text;
    }
};

/// The state of a project, in memory.
pub const State = struct {
    buffer: [16 << 10]u8 = undefined,
    len: usize = 0,
    is_full: bool = false,
    now_s: u64 = 0,

    pub fn text(state: *const State) []const u8 {
        return state.buffer[0..state.len];
    }

    pub fn store(state: *State) castor.open_creates.Store {
        return .{ .context = state, .write = write, .now_s = read_clock };
    }

    fn write(context: *anyopaque, new: []const u8) error{StateNotWritten}!void {
        const state: *State = @ptrCast(@alignCast(context));
        if (state.is_full or new.len > state.buffer.len) return error.StateNotWritten;
        @memcpy(state.buffer[0..new.len], new);
        state.len = new.len;
    }

    fn read_clock(context: *anyopaque) u64 {
        const state: *const State = @ptrCast(@alignCast(context));
        return state.now_s;
    }
};

/// A comparison, and the run that follows it.
pub const Run = struct {
    self: *Test,
    client: Client,
    work_list: castor.creation.WorkList,
    creator: Creator,
    apply: castor.apply.Apply,
    now_ms: u64 = 1_000,
    disks: ?castor.DiskSource = null,
    /// Each run has an ID of its own.
    runs: u8 = 7,
    /// Null for a project without a state.
    state: ?*State = null,
    open_creates: castor.open_creates.OpenCreates = undefined,

    pub fn start(source: []const u8) !*Run {
        return start_with(source, .{}, null);
    }

    /// As `start`, for a file with disk images.
    pub fn start_with(source: []const u8, options: castor.Configuration.Options, disks: ?castor.DiskSource) !*Run {
        const run = try testing.allocator.create(Run);
        errdefer testing.allocator.destroy(run);
        const self = try Test.start_with(source, options);
        errdefer self.end();
        run.* = .{ .self = self, .client = .{ .inner = &self.client }, .work_list = undefined, .creator = undefined, .apply = undefined, .disks = disks };
        try run.begin();
        return run;
    }

    pub fn begin(run: *Run) !void {
        const crypto = stdx.crypto.init(.detect(), undefined);
        run.self.comparison.source_path = .init(crypto, "a.star");
        try run.self.compare();
        try testing.expectEqual(null, castor.apply.find_refusal(&run.self.configuration.resources, &run.self.comparison));
        const resources = &run.self.configuration.resources;
        run.work_list = try .init(testing.allocator, resources, @splat(run.runs));
        run.runs += 1;
        run.work_list.disks = run.disks;
        if (run.state) |state| {
            state.now_s = run.now_ms / 1000;
            run.open_creates = try .init(testing.allocator, resources, state.store(), state.text(), state.now_s);
            run.work_list.open_creates = &run.open_creates;
        }
        run.creator = .{ .reader = .{ .comparison = &run.self.comparison, .resources = resources, .client = &run.client }, .crypto = crypto, .work_list = &run.work_list };
        try run.apply.init(testing.allocator, &run.creator);
    }

    pub fn clear(run: *Run) void {
        run.apply.deinit(testing.allocator);
        if (run.work_list.open_creates) |creates| creates.deinit(testing.allocator);
        run.work_list.deinit(testing.allocator);
    }

    /// Starts again after a crash or an end, with what the state has.
    pub fn restart(run: *Run) !void {
        run.clear();
        run.self.comparison.clear();
        try run.begin();
    }

    /// Returns false at the end of the run.
    pub fn poll(run: *Run) bool {
        if (run.state) |state| state.now_s = run.now_ms / 1000;
        run.now_ms = @max(run.now_ms, run.apply.poll(run.now_ms) orelse return false);
        return true;
    }

    pub fn end(run: *Run) void {
        run.clear();
        run.self.end();
        testing.allocator.destroy(run);
    }

    pub fn finish(run: *Run) !void {
        for (0..100_000) |_| if (!run.poll()) return;
        return error.TestNoEnd;
    }

    pub fn expect(run: *const Run, statuses: []const Status) !void {
        try testing.expectEqual(statuses.len, run.apply.items.len);
        for (statuses, run.apply.items) |status, item| try testing.expectEqual(status, item.status);
    }
};

/// The position of each resource of `network_source`.
pub const web = 0;
pub const gateway = 1;
pub const attachment = 2;
pub const public = 3;
pub const private = 4;
pub const address = 5;
pub const nat = 6;
