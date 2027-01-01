//! Compares the endpoints of vpc_endpoint.zig, and the endpoint services of vpc_endpoint_service.zig, with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const Region = @import("grouped_reader.zig").Region;
const limits = @import("../../limits.zig");
const vpc_endpoint = @import("vpc_endpoint.zig");
const vpc_endpoint_service = @import("vpc_endpoint_service.zig");

const Comparison = comparison.Comparison;
const Differences = comparison.Differences;
const ec2 = aws.ec2;

/// Compares all but the route tables of the gateway endpoints. `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(VpcEndpointService);
    try compare_permissions(reader);
    try reader.compare_tagged(VpcEndpoint);
}

const VpcEndpointService = struct {
    pub const Declared = vpc_endpoint_service.VpcEndpointService;
    pub const Describe = ec2.DescribeVpcEndpointServiceConfigurations;
    pub const list = "service_configurations";
    pub const id = "service_id";
    pub const id_prefix = .@"vpce-svc";
    pub const failed_states: []const []const u8 = &.{"Failed"};

    pub fn state_of(actual: anytype) []const u8 {
        return actual.service_state;
    }

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_boolean("acceptance_required", declared.acceptance_required, actual.acceptance_required, .in_place);
        const arns = actual.network_load_balancer_arns;
        if (!has_same_balancers(reader, declared, arns)) try differences.add_ids("network_load_balancers", arns, .in_place);
    }

    /// castor does not compare load balancers yet, so it does not know their ARNs. The name of a load balancer is unique in an
    /// account and a region, and the ARN has all three.
    fn has_same_balancers(reader: anytype, declared: Declared, arns: []const []const u8) bool {
        if (declared.network_load_balancers.len != arns.len) return false;
        const region = reader.resources.get(reader.region_of(declared));
        const account = reader.resources.get(region.account);
        for (declared.network_load_balancers) |handle| {
            const name = reader.resources.get(handle).name;
            for (arns) |arn| {
                if (is_arn_of(arn, region.name, account.id, name)) break;
            } else return false;
        }
        return true;
    }
};

/// Whether the text is `arn:<partition>:elasticloadbalancing:<region>:<account>:loadbalancer/net/<name>/<id>`.
fn is_arn_of(arn: []const u8, region: []const u8, account: []const u8, name: []const u8) bool {
    var fields = std.mem.splitScalar(u8, arn, ':');
    for ([_]?[]const u8{ "arn", null, "elasticloadbalancing", region, account }) |wanted| {
        const field = fields.next() orelse return false;
        if (wanted) |text| if (!std.mem.eql(u8, field, text)) return false;
    }
    const path = std.mem.cutPrefix(u8, fields.rest(), "loadbalancer/net/") orelse return false;
    const actual_name, _ = std.mem.cutScalar(u8, path, '/') orelse return false;
    return std.mem.eql(u8, actual_name, name);
}

/// A service has one list of principals, without an ID and without tags.
fn compare_permissions(reader: anytype) !void {
    reader.set_missing(vpc_endpoint_service.VpcEndpointServicePermissions);
    for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
        const declared = entry.as(vpc_endpoint_service.VpcEndpointServicePermissions) orelse continue;
        const service_id = reader.id_of(declared.service) orelse continue;
        const results = reader.comparison;
        const start = results.ids.items.len;
        const texts_start = results.texts.items.len;
        try reader.each_page(reader.region_of(declared), ec2.DescribeVpcEndpointServicePermissions{ .service_id = service_id }, PrincipalPage{ .comparison = results });
        const principals = results.ids.items[start..];
        if (principals.len == 0) continue;
        const differences = results.new_differences();
        if (has_same_texts(declared.allowed_principals, principals)) {
            // No result uses these principals, so the next service can use their memory.
            results.ids.shrinkRetainingCapacity(start);
            results.texts.shrinkRetainingCapacity(texts_start);
        } else try differences.add("allowed_principals", .{ .ids = principals }, .in_place);
        state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
    }
}

/// Copies the principals of a page out of the answer.
const PrincipalPage = struct {
    comparison: *Comparison,

    pub fn take(page: PrincipalPage, output: ec2.DescribeVpcEndpointServicePermissions.Output) !void {
        for (output.allowed_principals) |allowed| {
            // The other type of permission is for the attachments of transit gateways.
            if (!std.mem.eql(u8, allowed.permission_type orelse "vpc-endpoint", "vpc-endpoint")) continue;
            page.comparison.ids.appendBounded(try page.comparison.copy(allowed.principal)) catch return error.TooManyResults;
        }
    }
};

/// Whether two lists have the same texts, in any order. Neither one has a text twice.
fn has_same_texts(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a) |text| {
        for (b) |other| {
            if (std.mem.eql(u8, text, other)) break;
        } else return false;
    }
    return true;
}

const VpcEndpoint = struct {
    pub const Declared = vpc_endpoint.VpcEndpoint;
    pub const Describe = ec2.DescribeVpcEndpoints;
    pub const list = "vpc_endpoints";
    pub const id = "vpc_endpoint_id";
    pub const id_prefix = .vpce;
    pub const failed_states: []const []const u8 = &.{ "failed", "rejected", "expired" };

    pub fn compare(reader: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_id("vpc", reader.id_of(declared.vpc), actual.vpc_id, .replacement);
        try compare_service(reader, differences, declared, actual.service_name orelse return error.IncompleteAnswer);
        const declared_type = @tagName(declared.type_of());
        const actual_type = actual.vpc_endpoint_type orelse return error.IncompleteAnswer;
        try differences.check_text("vpc_endpoint_type", declared_type, actual_type, .replacement);
        // Endpoints of two types have other parameters.
        if (!std.mem.eql(u8, declared_type, actual_type)) return;
        switch (declared.type_of()) {
            .Gateway => {},
            .GatewayLoadBalancer => try differences.check_ids(reader, "subnets", declared.subnets, actual.subnet_ids, .replacement),
            .Interface => {
                try differences.check_ids(reader, "subnets", declared.subnets, actual.subnet_ids, .in_place);
                try differences.check_ids(reader, "security_groups", declared.security_groups, actual.groups, .in_place);
                try differences.check_boolean("private_dns_enabled", declared.private_dns_enabled orelse false, actual.private_dns_enabled, .in_place);
            },
        }
    }

    fn compare_service(reader: anytype, differences: Differences, declared: Declared, actual: []const u8) !void {
        const service = declared.service orelse return differences.check_text("service_name", declared.service_name.?, actual, .replacement);
        // The name is `com.amazonaws.vpce.<region>.<ID of the service>`.
        if (reader.id_of(service)) |service_id| {
            if (std.mem.endsWith(u8, actual, service_id)) return;
        }
        try differences.add("service", .{ .id = try differences.comparison.copy(actual) }, .replacement);
    }
};

/// Compares the route tables of the gateway endpoints. A route can lead to an endpoint, so castor compares the endpoints
/// before the route tables, and does not know the IDs of the tables then.
pub fn compare_route_tables(reader: anytype) !void {
    for (0..reader.resources.providers.aws.regions.items.len) |index| {
        const region: Region = .{ .index = @intCast(index) };
        var missing: usize = 0;
        for (reader.resources.entries.items, reader.comparison.states.items) |*entry, state| {
            const declared = entry.as(vpc_endpoint.VpcEndpoint) orelse continue;
            missing += @intFromBool(is_gateway(declared, state) and reader.region_of(declared).index == region.index);
        }
        if (missing == 0) continue;
        try reader.each_page(region, ec2.DescribeVpcEndpoints{
            .filters = &.{.{ .name = "vpc-endpoint-type", .values = &.{"Gateway"} }},
        }, GatewayEndpointPage(@TypeOf(reader)){ .reader = reader, .region = region, .missing = &missing });
        // castor must not say that the route tables of an endpoint are the same when it did not see them.
        if (missing > 0) return error.IncompleteAnswer;
    }
}

/// Whether castor found a declared gateway endpoint, and it is one at AWS too.
fn is_gateway(declared: vpc_endpoint.VpcEndpoint, state: comparison.State) bool {
    if (declared.type_of() != .Gateway or state != .found) return false;
    for (state.found.differences) |difference| {
        if (std.mem.eql(u8, difference.field, "vpc_endpoint_type")) return false;
    }
    return true;
}

fn GatewayEndpointPage(comptime Reader: type) type {
    return struct {
        reader: Reader,
        region: Region,
        /// How many of the found endpoints no page had yet.
        missing: *usize,

        pub fn take(page: @This(), output: ec2.DescribeVpcEndpoints.Output) !void {
            const reader = page.reader;
            for (reader.resources.entries.items, reader.comparison.states.items) |*entry, *state| {
                const declared = entry.as(vpc_endpoint.VpcEndpoint) orelse continue;
                if (!is_gateway(declared, state.*) or reader.region_of(declared).index != page.region.index) continue;
                for (output.vpc_endpoints) |actual| {
                    if (!std.mem.eql(u8, actual.vpc_endpoint_id, state.found.id.?)) continue;
                    const differences = try reader.comparison.continue_differences(state.found);
                    try differences.check_ids(reader, "route_tables", declared.route_tables, actual.route_table_ids, .in_place);
                    state.found.differences = differences.all();
                    page.missing.* -= 1;
                }
            }
        }
    };
}

test "the ARN of a load balancer has its name" {
    const arn = "arn:aws:elasticloadbalancing:us-east-1:111122223333:loadbalancer/net/web/50dc6c495c0c9188";
    try std.testing.expect(is_arn_of(arn, "us-east-1", "111122223333", "web"));
    try std.testing.expect(!is_arn_of(arn, "eu-west-1", "111122223333", "web"));
    try std.testing.expect(!is_arn_of(arn, "us-east-1", "222222222222", "web"));
    for ([_][]const u8{ "we", "web/50dc6c495c0c9188", "" }) |name| try std.testing.expect(!is_arn_of(arn, "us-east-1", "111122223333", name));
    for ([_][]const u8{ "", "arn:aws", "arn:aws:elasticloadbalancing:us-east-1:111122223333:loadbalancer/gwy/web/1", "arn:aws:elasticloadbalancing:us-east-1:111122223333:loadbalancer/net/web", "arn:aws:s3:us-east-1:111122223333:loadbalancer/net/web/1" }) |other| try std.testing.expect(!is_arn_of(other, "us-east-1", "111122223333", "web"));
}
