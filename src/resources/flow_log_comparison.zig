//! Compares the flow logs with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const flow_log = @import("flow_log.zig");

const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(FlowLog);
}

/// No request of EC2 changes a flow log.
const FlowLog = struct {
    pub const Declared = flow_log.FlowLog;
    pub const Describe = ec2.DescribeFlowLogs;
    pub const list = "flow_logs";
    pub const id = "flow_log_id";

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        inline for (flow_log.FlowLog.sources) |source| {
            if (@field(declared, source)) |handle| try differences.check_id(source, reader.id_of(handle), actual.resource_id, .replacement);
        }
        if (declared.traffic_type) |traffic_type| try differences.check_text("traffic_type", @tagName(traffic_type), actual.traffic_type, .replacement);
        try compare_destination(reader, differences, declared, actual);
        try differences.check_number("max_aggregation_interval", declared.max_aggregation_interval.?, actual.max_aggregation_interval, .replacement);
    }

    /// castor compares neither buckets nor roles yet, so it compares their names with the ARNs of the answer.
    fn compare_destination(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        if (declared.log_destination) |handle| {
            const has_same_name = std.mem.eql(u8, reader.resources.get(handle).name, bucket_of(actual.log_destination orelse ""));
            if (!has_same_name) try differences.check_optional_id("log_destination", null, actual.log_destination, .replacement);
            return;
        }
        if (actual.log_group_name) |name| try differences.check_text("log_group_name", declared.log_group_name.?, name, .replacement) else try differences.add("log_group_name", .none, .replacement);
        const role_arn = actual.deliver_logs_permission_arn;
        const has_same_role = std.ascii.eqlIgnoreCase(reader.resources.get(declared.deliver_logs_permission.?).name, role_of(role_arn orelse ""));
        if (!has_same_role) try differences.check_optional_id("deliver_logs_permission", null, role_arn, .replacement);
    }
};

/// The bucket in an ARN such as `arn:aws:s3:::web-logs`. castor declares no folder, so a folder in the ARN is a difference.
fn bucket_of(arn: []const u8) []const u8 {
    _, const name = std.mem.cut(u8, arn, ":s3:::") orelse return "";
    return std.mem.cutSuffix(u8, name, "/") orelse name;
}

/// The name at the end of an ARN such as `arn:aws:iam::111122223333:role/path/logs`.
fn role_of(arn: []const u8) []const u8 {
    _, const name = std.mem.cutScalarLast(u8, arn, '/') orelse return "";
    return name;
}
