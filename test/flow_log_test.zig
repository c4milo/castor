//! Mistakes with flow logs.
const support = @import("mistake_support.zig");

const expect_failures = support.expect_failures;
const expect_success = support.expect_success;

const names =
    \\logs = aws_s3_bucket(name = "logs", region = virginia)
    \\hub = aws_transit_gateway(name = "hub", region = virginia)
    \\link = aws_transit_gateway_attachment(name = "a", transit_gateway = hub, vpc = vpc, subnets = [subnet])
    \\port = aws_network_interface(name = "a", subnet = subnet, security_groups = [group])
    \\
;

inline fn log(comptime arguments: []const u8) []const u8 {
    return names ++ "aws_flow_log(name = 'a', " ++ arguments ++ ")\n";
}

const to_bucket = ", log_destination = logs";
const one_source = "aws_flow_log: the flow log needs exactly one of vpc, subnet, network_interface, transit_gateway and transit_gateway_attachment";
const one_destination = "aws_flow_log: the flow log needs exactly one of log_destination and log_group_name";

test "what a flow log is about" {
    try expect_failures(&.{
        .{ log("traffic_type = 'ALL'" ++ to_bucket), one_source },
        .{ log("vpc = vpc, subnet = subnet, traffic_type = 'ALL'" ++ to_bucket), one_source },
        .{ log("vpc = vpc" ++ to_bucket), "aws_flow_log: missing argument for traffic_type" },
        .{ log("vpc = vpc, traffic_type = 'all'" ++ to_bucket), "\"all\" is not a TrafficType (did you mean \"ALL\"?)" },
        .{ log("transit_gateway = hub, traffic_type = 'ALL'" ++ to_bucket), "aws_flow_log: for parameter traffic_type: a flow log of a transit gateway takes none" },
    });
    inline for (.{ "vpc = vpc", "subnet = subnet", "network_interface = port" }) |source| try expect_success(log(source ++ ", traffic_type = 'REJECT'" ++ to_bucket));
    inline for (.{ "transit_gateway = hub", "transit_gateway_attachment = link" }) |source| try expect_success(log(source ++ to_bucket));
}

test "the interval" {
    const all = "vpc = vpc, traffic_type = 'ALL'" ++ to_bucket;
    try expect_failures(&.{
        .{ log(all ++ ", max_aggregation_interval = 61"), "aws_flow_log: for parameter max_aggregation_interval: 61 is not 60 or 600" },
        .{ log("transit_gateway_attachment = link, max_aggregation_interval = 600" ++ to_bucket), "aws_flow_log: for parameter max_aggregation_interval: a flow log of a transit gateway takes only 60" },
    });
    try expect_success(log(all ++ ", max_aggregation_interval = 60"));
    try expect_success(log(all ++ ", max_aggregation_interval = 600"));
    try expect_success(log("transit_gateway = hub, max_aggregation_interval = 60" ++ to_bucket));
}

test "where the records go" {
    const all = "vpc = vpc, traffic_type = 'ALL'";
    try expect_failures(&.{
        .{ log(all), one_destination },
        .{ log(all ++ to_bucket ++ ", log_group_name = 'a', deliver_logs_permission = role"), one_destination },
        .{ log(all ++ ", log_group_name = 'a'"), "aws_flow_log: missing argument for deliver_logs_permission, which log_group_name needs" },
        .{ log(all ++ to_bucket ++ ", deliver_logs_permission = role"), "aws_flow_log: for parameter deliver_logs_permission: it needs log_group_name" },
        .{ log(all ++ ", log_group_name = 'a', deliver_logs_permission = test_role"), "aws_flow_log: for parameter deliver_logs_permission: a is in another account" },
        .{ log(all ++ ", log_group_name = 'a b', deliver_logs_permission = role"), "aws_flow_log: for parameter log_group_name: \"a b\" can have only ASCII letters, digits and these characters: .-_/#" },
        .{ log(all ++ ", log_group_name = '" ++ "a" ** 513 ++ "', deliver_logs_permission = role"), "aws_flow_log: for parameter log_group_name: the text has 513 characters, and the limit is 512" },
    });
    try expect_success(log(all ++ ", log_group_name = '" ++ "a" ** 512 ++ "', deliver_logs_permission = role"));
    try expect_success(log(all ++ ", log_group_name = '/aws/vpc.flow-logs_#1', deliver_logs_permission = role"));
}
