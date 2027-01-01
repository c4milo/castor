//! DNS: `aws.route53_hosted_zone` and `aws.route53_record_set`.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const limits = @import("../../limits.zig");
const load_balancer = @import("load_balancer.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const record_value = @import("record_value.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

pub const RecordType = record_value.RecordType;

/// AWS::Route53::HostedZone. It is private when it has VPCs, and public when it has none.
pub const Route53HostedZone = struct {
    /// The domain, such as `example.com`.
    name: []const u8,
    account: Handle(location.Account),
    /// The VPCs whose resources get the answers of the zone. They can be in any region.
    vpcs: []const Handle(network.Vpc) = &.{},
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule.custom,
    };

    /// A public zone and private zones can have one name. The check refuses two private ones that share a VPC.
    pub const key: Key = .{ .fields = &.{ "name", "vpcs" } };
    /// What castor writes after the name of a zone in a reference to it.
    pub const reference_list = "vpcs";

    /// Route 53 needs an authorization for the VPC of another account, which castor does not have.
    pub const owner_parameters = .{"vpcs"};

    pub fn check(zone: Route53HostedZone, scope: Scope) Error!void {
        try check_domain_name(scope, zone.name, zone.name);
        // A private zone can have one label, such as `tutorial`.
        if (zone.vpcs.len == 0 and std.mem.findScalar(u8, zone.name, '.') == null) return scope.refuse("name", "{s} is a top-level domain, which cannot be a zone at AWS", .{zone.name});
        try dique.check_count(scope, "vpcs", zone.vpcs.len, limits.hosted_zone_vpcs_max);
        for (zone.vpcs, 0..) |handle, index| try zone.check_vpc(scope.at(.{ .list = "vpcs", .index = index }), handle);
        try scope.check_unique("vpcs", zone.vpcs);
    }

    fn check_vpc(zone: Route53HostedZone, scope: Scope, handle: Handle(network.Vpc)) Error!void {
        const vpc = scope.resources.get(handle);
        if (location.of(scope.resources, vpc).account.index != zone.account.index) return scope.fail("the VPC {s} is in another account. AWS needs an authorization for it, which castor does not have", .{vpc.name});
        // Without both, the resources of the VPC get no answer from the zone.
        if (!try network.has_dns(scope, null, handle)) return scope.fail("the VPC {s} needs enable_dns_support = True and enable_dns_hostnames = True for a private zone", .{vpc.name});
        var zones = scope.resources.all(Route53HostedZone);
        while (zones.next()) |other| {
            if (!std.mem.eql(u8, other.name, zone.name)) continue;
            for (other.vpcs) |other_vpc| {
                if (other_vpc.index == handle.index) return scope.fail("the VPC {s} has a private zone with the name {s} already", .{ vpc.name, zone.name });
            }
        }
    }
};

/// Answers with the addresses of a load balancer, also when AWS changes them.
pub const AliasTarget = struct {
    load_balancer: Handle(load_balancer.LoadBalancer),
    /// Whether AWS treats the record as unhealthy while the load balancer is unhealthy.
    evaluate_target_health: bool = false,
};

/// AWS::Route53::RecordSet. It has either `ttl` and `resource_records`, or `alias_target`.
pub const Route53RecordSet = struct {
    hosted_zone: Handle(Route53HostedZone),
    /// The whole name, such as `www.example.com`.
    name: []const u8,
    type: RecordType,
    /// The seconds that a resolver can keep the answer.
    ttl: ?u32 = null,
    /// The values in the notation of a zone file, such as `10 mail.example.com` for `MX`.
    resource_records: []const []const u8 = &.{},
    alias_target: ?AliasTarget = null,

    pub const rules = .{
        .name = Rule.custom,
        .ttl = Rule{ .range = limits.record_ttl_seconds },
        .resource_records = Rule{ .text = .{ .characters_max = limits.record_characters_max } },
    };

    pub const key: Key = .{ .fields = &.{ "hosted_zone", "name", "type" } };
    pub const parent = "hosted_zone";

    pub fn check(record: Route53RecordSet, scope: Scope) Error!void {
        try record.check_record_name(scope);
        try record.check_beside_others(scope);
        if ((record.resource_records.len > 0) == (record.alias_target != null)) return scope.fail("the record needs exactly one of resource_records and alias_target", .{});
        if (record.alias_target != null) {
            if (record.ttl != null) return scope.refuse_with_headline("ttl", "A record with alias_target takes no ttl", "a record with alias_target takes none", .{});
            if (record.type != .A) return scope.refuse("type", "a record with alias_target has the type A", .{});
            return;
        }
        if (record.ttl == null) return scope.fail("missing argument for ttl, which resource_records needs", .{});
        if (record.type == .CNAME and record.resource_records.len > 1) return scope.refuse("resource_records", "a CNAME has one value", .{});
        for (record.resource_records, 0..) |value, index| try record.check_value(scope, value, index);
    }

    fn check_record_name(record: Route53RecordSet, scope: Scope) Error!void {
        const zone = scope.resources.get(record.hosted_zone);
        const without_wildcard = std.mem.cutPrefix(u8, record.name, "*.");
        try check_domain_name(scope, record.name, without_wildcard orelse record.name);
        if (without_wildcard != null and record.type == .NS) return scope.refuse("name", "AWS allows no wildcard for NS", .{});
        if (std.mem.eql(u8, record.name, zone.name)) {
            // AWS makes the NS records of the zone itself, and DNS allows no CNAME beside them.
            if (record.type == .NS or record.type == .CNAME) return scope.refuse("type", "the zone {s} itself cannot have a record of the type {t}", .{ zone.name, record.type });
            return;
        }
        const before_zone = std.mem.cutSuffix(u8, record.name, zone.name);
        if (before_zone == null or !std.mem.endsWith(u8, before_zone.?, ".")) return scope.refuse("name", "{s} is outside the zone {s}", .{ record.name, zone.name });
    }

    /// Two records of one name can stand side by side, unless one of them is a CNAME. RFC 1034, section 3.6.2.
    fn check_beside_others(record: Route53RecordSet, scope: Scope) Error!void {
        var records = scope.resources.all(Route53RecordSet);
        while (records.next()) |other| {
            if (other.hosted_zone.index != record.hosted_zone.index or !std.mem.eql(u8, other.name, record.name)) continue;
            if (other.type == record.type or (other.type != .CNAME and record.type != .CNAME)) continue;
            return scope.refuse("type", "{s} has a record of the type {t} already, and a CNAME allows no other", .{ record.name, other.type });
        }
    }

    fn check_value(record: Route53RecordSet, scope: Scope, value: []const u8, index: usize) Error!void {
        const element = scope.at(.{ .list = "resource_records", .index = index });
        const example = record_value.example(record.type);
        if (!record_value.is_valid(record.type, value)) return element.fail("'{s}' is not a value of {t}, such as '{s}'", .{ value, record.type, example });
        for (record.resource_records[0..index]) |earlier| {
            if (record_value.is_equivalent(record.type, earlier, value)) return element.fail_as_repeated();
        }
    }
};

/// Checks `name`, which is `whole` without its wildcard. The letters are lowercase, because AWS answers with lowercase letters.
fn check_domain_name(scope: Scope, whole: []const u8, name: []const u8) Error!void {
    const has_capital = std.mem.findAny(u8, whole, std.ascii.uppercase) != null;
    if (whole.len > limits.domain_name_characters_max or has_capital or !domain_name.is_domain_name(name)) return scope.refuse("name", "\"{s}\" is not a domain name in lowercase letters, such as example.com", .{whole});
}
