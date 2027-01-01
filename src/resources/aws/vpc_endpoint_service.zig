//! The provider's side of AWS PrivateLink: `aws_vpc_endpoint_service`, and `aws_vpc_endpoint_service_permissions`.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS::EC2::VPCEndpointService. It offers what is behind the load balancers to the interface endpoints of other VPCs.
pub const VpcEndpointService = struct {
    name: []const u8,
    network_load_balancers: []const Handle(load_balancer.LoadBalancer),
    /// Whether a person must accept each endpoint before it works.
    acceptance_required: bool = true,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .network_load_balancers = Rule{ .non_empty = "the service needs a load balancer" },
    };

    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "network_load_balancers";

    pub fn check(service: VpcEndpointService, scope: Scope) Error!void {
        const list = "network_load_balancers";
        try scope.check_unique(list, service.network_load_balancers);
        for (service.network_load_balancers, 0..) |handle, index| {
            const element = scope.at(.{ .list = list, .index = index });
            try checks.check_same_location(element, service, null, handle);
            const balancer = scope.resources.get(handle);
            if (balancer.type != .network) return element.fail("{s} is {s}, and an endpoint service takes only network load balancers", .{ balancer.name, balancer.type.description() });
            var services = scope.resources.all(VpcEndpointService);
            while (services.next()) |other| {
                if (other.has_load_balancer(handle)) return element.fail("{s} belongs to the endpoint service {s} already", .{ balancer.name, other.name });
            }
        }
    }

    fn has_load_balancer(service: VpcEndpointService, balancer: Handle(load_balancer.LoadBalancer)) bool {
        for (service.network_load_balancers) |known| {
            if (known.index == balancer.index) return true;
        }
        return false;
    }

    /// Whether a load balancer of the service has a subnet in the zone. This is true when castor does not know it, and the
    /// check of `parameter` waits.
    pub fn has_zone(service: VpcEndpointService, scope: Scope, parameter: []const u8, zone: []const u8) Error!bool {
        var is_known = true;
        for (service.network_load_balancers) |balancer| {
            for (scope.resources.get(balancer).subnet_mappings) |mapping| {
                const other = try data_source.value_of(scope, parameter, mapping.subnet, "availability_zone");
                if (other) |known| {
                    if (std.mem.eql(u8, known, zone)) return true;
                } else is_known = false;
            }
        }
        return !is_known;
    }
};

/// AWS::EC2::VPCEndpointServicePermissions. Without it, nobody can make an endpoint for the service.
pub const VpcEndpointServicePermissions = struct {
    service: Handle(VpcEndpointService),
    /// `*` is for everyone. When the service also accepts each endpoint by itself, it is then public.
    allowed_principals: []const []const u8,

    pub const rules = .{
        .allowed_principals = Rule{ .format = .{ .is_valid = is_principal, .description = "\"*\" or the ARN of an account, a role or a user, such as arn:aws:iam::111122223333:root" } },
    };

    pub const key: Key = .{ .fields = &.{"service"} };
    pub const parent = "service";

    pub fn check(permissions: VpcEndpointServicePermissions, scope: Scope) Error!void {
        if (permissions.allowed_principals.len == 0) return scope.refuse("allowed_principals", "the list needs a principal", .{});
        try scope.check_unique("allowed_principals", permissions.allowed_principals);
    }
};

fn is_principal(text: []const u8) bool {
    if (std.mem.eql(u8, text, "*")) return true;
    const partition, const rest = std.mem.cut(u8, text, ":iam::") orelse return false;
    const partition_name = std.mem.cutPrefix(u8, partition, "arn:") orelse return false;
    if (std.meta.stringToEnum(aws_region.Partition, partition_name) == null) return false;
    const account, const principal = std.mem.cut(u8, rest, ":") orelse return false;
    if (!location.is_account_id(account)) return false;
    if (std.mem.eql(u8, principal, "root")) return true;
    const kind, const name = std.mem.cut(u8, principal, "/") orelse return false;
    const is_kind = std.mem.eql(u8, kind, "role") or std.mem.eql(u8, kind, "user");
    // AWS does not support a path before the name here, such as `teams/`.
    return is_kind and name.len > 0 and dique.text.has_only(name, std.ascii.isAlphanumeric, "+=,.@_-");
}

test "a principal is everyone, an account, a role or a user" {
    for ([_][]const u8{ "*", "arn:aws:iam::111122223333:root", "arn:aws-us-gov:iam::111122223333:role/web", "arn:aws:iam::111122223333:user/ana@example.com" }) |text| try std.testing.expect(is_principal(text));
    for ([_][]const u8{ "", "**", "111122223333", "arn:aws:iam::1111:root", "arn:other:iam::111122223333:root", "arn:aws:iam::111122223333:rooted", "arn:aws:iam::111122223333:role/", "arn:aws:iam::111122223333:role/a/", "arn:aws:iam::111122223333:role/teams/web", "arn:aws:iam::111122223333:role/*", "arn:aws:iam::111122223333:group/a", "arn:aws:s3:::files" }) |text| try std.testing.expect(!is_principal(text));
}
