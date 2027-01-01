//! Records of the traffic of a network: `aws.flow_log`.
const alondra = @import("alondra");
const checks = @import("checks.zig");
const dique = @import("dique");
const iam = @import("iam.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const network_interface = @import("network_interface.zig");
const s3_bucket = @import("s3_bucket.zig");
const s3_bucket_policy = @import("s3_bucket_policy.zig");
const scope_module = @import("../scope.zig");
const transit_gateway = @import("transit_gateway.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

pub const TrafficType = enum { ACCEPT, REJECT, ALL };

/// The seconds of `max_aggregation_interval`. AWS takes no other number.
const short_interval: u16 = 60;
const long_interval: u16 = 600;

/// AWS::EC2::FlowLog. It has exactly one of the fields of `parents`. Nobody can change a flow log: AWS needs a new one.
pub const FlowLog = struct {
    name: []const u8,
    vpc: ?Handle(network.Vpc) = null,
    subnet: ?Handle(network.Subnet) = null,
    network_interface: ?Handle(network_interface.NetworkInterface) = null,
    transit_gateway: ?Handle(transit_gateway.TransitGateway) = null,
    transit_gateway_attachment: ?Handle(transit_gateway.TransitGatewayAttachment) = null,
    /// A transit gateway records all traffic, and takes none.
    traffic_type: ?TrafficType = null,
    /// The bucket that gets the records.
    log_destination: ?Handle(s3_bucket.S3Bucket) = null,
    /// The group of CloudWatch Logs that gets the records. AWS makes it when it does not exist.
    log_group_name: ?[]const u8 = null,
    /// The role with which AWS writes to the group.
    deliver_logs_permission: ?Handle(iam.IamRole) = null,
    /// The most seconds that one record is about. Null means 60 for a transit gateway, and otherwise 600.
    max_aggregation_interval: ?u16 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .log_group_name = Rule{ .text = .{ .characters_max = limits.log_group_name_characters_max, .other_characters = ".-_/#" } },
        .max_aggregation_interval = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    /// In a shared VPC, AWS lets only the owner make one for these. Each account can have one for its own network interface.
    pub const owner_parameters = .{ "vpc", "subnet" };
    /// The fields that say whose traffic it is.
    pub const parents = .{ "vpc", "subnet", "network_interface", "transit_gateway", "transit_gateway_attachment" };

    pub fn with_defaults(log: FlowLog) FlowLog {
        var complete = log;
        complete.max_aggregation_interval = log.max_aggregation_interval orelse if (log.is_for_transit_gateway()) short_interval else long_interval;
        return complete;
    }

    pub fn check(log: FlowLog, scope: Scope) Error!void {
        if (scope_module.count_given(log, parents) != 1) return scope.fail("the flow log needs exactly one of vpc, subnet, network_interface, transit_gateway and transit_gateway_attachment", .{});
        try log.check_traffic(scope);
        try log.check_destination(scope);
        // AWS refuses the flow log when the bucket is in another account and has no policy for it yet.
        if (log.log_destination) |bucket| scope.depend_on_all(s3_bucket_policy.S3BucketPolicy, "bucket", bucket);
    }

    fn check_traffic(log: FlowLog, scope: Scope) Error!void {
        const interval = log.max_aggregation_interval.?;
        if (interval != short_interval and interval != long_interval) return scope.refuse("max_aggregation_interval", "{d} is not {d} or {d}", .{ interval, short_interval, long_interval });
        if (log.is_for_transit_gateway()) {
            if (log.traffic_type != null) return scope.refuse("traffic_type", "a flow log of a transit gateway takes none", .{});
            if (interval != short_interval) return scope.refuse("max_aggregation_interval", "a flow log of a transit gateway takes only {d}", .{short_interval});
        } else if (log.traffic_type == null) return scope.fail("missing argument for traffic_type", .{});
    }

    fn check_destination(log: FlowLog, scope: Scope) Error!void {
        if ((log.log_destination == null) == (log.log_group_name == null)) return scope.fail("the flow log needs exactly one of log_destination and log_group_name", .{});
        const handle = log.deliver_logs_permission orelse {
            if (log.log_group_name != null) return scope.fail("missing argument for deliver_logs_permission, which log_group_name needs", .{});
            return;
        };
        if (log.log_group_name == null) return scope.refuse("deliver_logs_permission", "it needs log_group_name", .{});
        const role = scope.resources.get(handle);
        if (role.account.index != location.of(scope.resources, log).account.index) return scope.refuse("deliver_logs_permission", "{s} is in another account", .{role.name});
    }

    fn is_for_transit_gateway(log: FlowLog) bool {
        return log.transit_gateway != null or log.transit_gateway_attachment != null;
    }
};
