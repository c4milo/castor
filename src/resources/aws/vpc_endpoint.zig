//! VPC endpoints: `aws.vpc_endpoint`.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const route = @import("route.zig");
const scope_module = @import("../scope.zig");
const security_group = @import("security_group.zig");
const vpc_endpoint_service = @import("vpc_endpoint_service.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

pub const VpcEndpointType = enum { Gateway, Interface, GatewayLoadBalancer };

/// AWS::EC2::VPCEndpoint. A gateway endpoint adds routes to `route_tables`. The other two types put network interfaces in
/// `subnets`.
pub const VpcEndpoint = struct {
    name: []const u8,
    vpc: Handle(network.Vpc),
    /// Null means `Gateway`.
    vpc_endpoint_type: ?VpcEndpointType = null,
    /// The service, when no file declares it: one of AWS, or one of another company.
    service_name: ?[]const u8 = null,
    /// The service, when a file declares it. AWS chooses its name.
    service: ?Handle(vpc_endpoint_service.VpcEndpointService) = null,
    route_tables: []const Handle(route.RouteTable) = &.{},
    subnets: []const Handle(network.Subnet) = &.{},
    security_groups: []const Handle(security_group.SecurityGroup) = &.{},
    /// Whether the default DNS name of the service leads to the endpoint inside the VPC. Null means `False`.
    private_dns_enabled: ?bool = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .service_name = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "vpc";
    /// In a shared VPC, AWS lets only the owner make it.
    pub const owner_parameters = .{"vpc"};

    pub fn type_of(endpoint: VpcEndpoint) VpcEndpointType {
        return endpoint.vpc_endpoint_type orelse .Gateway;
    }

    pub fn check(endpoint: VpcEndpoint, scope: Scope) Error!void {
        if ((endpoint.service_name == null) == (endpoint.service == null)) return scope.fail("the endpoint needs exactly one of service_name and service", .{});
        if (endpoint.service != null and endpoint.type_of() != .Interface) return scope.refuse("service", "it needs vpc_endpoint_type = \"Interface\"", .{});
        switch (endpoint.type_of()) {
            .Gateway => try endpoint.check_gateway(scope),
            .Interface => try endpoint.check_interface(scope),
            .GatewayLoadBalancer => try endpoint.check_gateway_load_balancer(scope),
        }
    }

    fn check_gateway(endpoint: VpcEndpoint, scope: Scope) Error!void {
        if (endpoint.subnets.len > 0) return scope.refuse("subnets", "a gateway endpoint has route_tables, and no subnets. Subnets need vpc_endpoint_type = \"Interface\" or \"GatewayLoadBalancer\"", .{});
        if (endpoint.route_tables.len == 0) return scope.refuse("route_tables", "the endpoint needs a route table", .{});
        try endpoint.refuse_interface_arguments(scope);
        const region = location.region_name_of(scope, endpoint);
        const service_name = endpoint.service_name.?;
        if (!is_gateway_service(service_name, region)) {
            return scope.refuse("service_name", "\"{s}\" is not com.amazonaws.{s}.s3, com.amazonaws.{s}.s3express or com.amazonaws.{s}.dynamodb", .{ service_name, region, region, region });
        }
        try checks.check_list_in_vpc(scope, endpoint, "route_tables", endpoint.route_tables);
        for (endpoint.route_tables, 0..) |handle, index| {
            const table = scope.resources.get(handle);
            var endpoints = scope.resources.all(VpcEndpoint);
            while (endpoints.next()) |other| {
                if (other.leads_to(service_name, handle)) return scope.at(.{ .list = "route_tables", .index = index }).fail("{s} leads to {s} already, through {s}", .{ table.name, service_name, other.name });
            }
        }
    }

    fn check_interface(endpoint: VpcEndpoint, scope: Scope) Error!void {
        // AWS would use the default group of the VPC, which no file shows.
        if (endpoint.security_groups.len == 0) return scope.refuse("security_groups", "an interface endpoint needs a security group", .{});
        try endpoint.check_subnets(scope);
        try checks.check_list_in_vpc(scope, endpoint, "security_groups", endpoint.security_groups);
        if (endpoint.private_dns_enabled orelse false) try endpoint.check_private_dns(scope);
        if (endpoint.service) |handle| try endpoint.check_declared_service(scope, handle);
    }

    fn check_private_dns(endpoint: VpcEndpoint, scope: Scope) Error!void {
        const name = endpoint.service_name orelse return scope.refuse("private_dns_enabled", "a service that a file declares has no private DNS name", .{});
        const vpc = scope.resources.get(endpoint.vpc);
        if (!try network.has_dns(scope, "private_dns_enabled", endpoint.vpc)) return scope.refuse("private_dns_enabled", "the VPC {s} needs enable_dns_support and enable_dns_hostnames", .{vpc.name});
        const region = location.region_name_of(scope, endpoint);
        // For S3, AWS gives the DNS name to the gateway endpoint inside the VPC, and refuses the call without one.
        if (is_service(name, region, "s3")) {
            try data_source.need_in_vpc(scope, endpoint.vpc, "vpc_endpoint", find_gateway_endpoint(scope, endpoint.vpc, name), "private_dns_enabled", "for S3, the VPC {s} needs an earlier call of aws.vpc_endpoint with the type \"Gateway\" and the same service_name", .{vpc.name});
        }
    }

    /// The gateway endpoint of the VPC for the service, or null when no earlier call makes it.
    fn find_gateway_endpoint(scope: Scope, vpc: Handle(network.Vpc), service_name: []const u8) ?Handle(VpcEndpoint) {
        var endpoints = scope.resources.all(VpcEndpoint);
        while (endpoints.next()) |other| {
            if (other.type_of() == .Gateway and other.vpc.index == vpc.index and std.mem.eql(u8, other.service_name.?, service_name)) return endpoints.handle();
        }
        return null;
    }

    fn check_gateway_load_balancer(endpoint: VpcEndpoint, scope: Scope) Error!void {
        try endpoint.refuse_interface_arguments(scope);
        try endpoint.check_subnets(scope);
        if (endpoint.subnets.len > 1) return scope.refuse("subnets", "an endpoint for a Gateway Load Balancer has exactly one subnet", .{});
    }

    fn refuse_interface_arguments(endpoint: VpcEndpoint, scope: Scope) Error!void {
        if (endpoint.security_groups.len > 0) return scope.refuse("security_groups", "it needs vpc_endpoint_type = \"Interface\"", .{});
        if (endpoint.private_dns_enabled != null) return scope.refuse("private_dns_enabled", "it needs vpc_endpoint_type = \"Interface\"", .{});
    }

    /// Checks what the two types with network interfaces share.
    fn check_subnets(endpoint: VpcEndpoint, scope: Scope) Error!void {
        if (endpoint.route_tables.len > 0) return scope.refuse_with_headline("route_tables", "Only a gateway endpoint has route_tables", "only a gateway endpoint has them", .{});
        if (endpoint.subnets.len == 0) return scope.refuse("subnets", "the endpoint needs a subnet", .{});
        if (endpoint.service_name) |name| try check_service_name(scope, name, location.region_name_of(scope, endpoint));
        try checks.check_list_in_vpc(scope, endpoint, "subnets", endpoint.subnets);
        try network.check_one_subnet_per_zone(scope, "subnets", endpoint.subnets);
    }

    fn check_declared_service(endpoint: VpcEndpoint, scope: Scope, handle: Handle(vpc_endpoint_service.VpcEndpointService)) Error!void {
        const service = scope.resources.get(handle);
        const region = location.region_name_of(scope, endpoint);
        const service_region = location.region_name_of(scope, service);
        if (!std.mem.eql(u8, region, service_region)) return scope.refuse("service", "{s} is in {s}, and the VPC is in {s}", .{ service.name, service_region, region });
        // AWS refuses an endpoint from an account that the service does not allow yet.
        scope.depend_on_all(vpc_endpoint_service.VpcEndpointServicePermissions, "service", handle);
        // The same name of a zone can stand for two places in two accounts.
        if (location.of(scope.resources, endpoint).account.index != location.of(scope.resources, service).account.index) return;
        for (endpoint.subnets, 0..) |subnet_handle, index| {
            const element = scope.at(.{ .list = "subnets", .index = index });
            const zone = try data_source.value_of(element, null, subnet_handle, "availability_zone") orelse continue;
            if (!try service.has_zone(scope, "service", zone)) return element.fail("the subnet {s} is in {s}, where the service {s} has no load balancer", .{ scope.resources.get(subnet_handle).name, zone, service.name });
        }
    }

    fn leads_to(endpoint: VpcEndpoint, service_name: []const u8, table: Handle(route.RouteTable)) bool {
        if (!std.mem.eql(u8, endpoint.service_name orelse return false, service_name)) return false;
        for (endpoint.route_tables) |known| {
            if (known.index == table.index) return true;
        }
        return false;
    }
};

fn is_gateway_service(name: []const u8, region: []const u8) bool {
    for ([_][]const u8{ "s3", "s3express", "dynamodb" }) |service| {
        if (is_service(name, region, service)) return true;
    }
    return false;
}

/// Whether the name is `com.amazonaws.<region>.<service>`.
fn is_service(name: []const u8, region: []const u8, service: []const u8) bool {
    const after_domain = std.mem.cutPrefix(u8, name, "com.amazonaws.") orelse return false;
    const after_region = std.mem.cutPrefix(u8, after_domain, region) orelse return false;
    const after_dot = std.mem.cutPrefix(u8, after_region, ".") orelse return false;
    return std.mem.eql(u8, after_dot, service);
}

/// Checks a name such as `com.amazonaws.us-east-1.ec2`. castor does not know the services, because AWS adds new ones.
fn check_service_name(scope: Scope, name: []const u8, region: []const u8) Error!void {
    try dique.check_name(scope, "service_name", name, limits.vpc_endpoint_service_name_characters_max, "-_.");
    var parts = std.mem.splitScalar(u8, name, '.');
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (part.len == 0) break;
        // An endpoint for a service of another region needs a setting that castor does not have.
        if (aws_region.find(part) != null and !std.mem.eql(u8, part, region)) return scope.refuse("service_name", "\"{s}\" is a service in {s}, and the VPC is in {s}", .{ name, part, region });
    } else if (count >= 3) return;
    return scope.refuse("service_name", "\"{s}\" is not the name of a service such as com.amazonaws.{s}.ec2", .{ name, region });
}
