//! The network of CoreWeave: `coreweave_networking_vpc`.
const std = @import("std");
const alondra = @import("alondra");
const block_checks = @import("block_checks.zig");
const checks = @import("../checks.zig");
const cidr = @import("../../builtin/cidr.zig");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const ip_block = @import("ip_block.zig");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const AvailabilityZone = @import("zone.zig").AvailabilityZone;

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

/// The addresses for carrier-grade NAT (RFC 6598). No VPC prefix can have one.
const refused_block = "100.64.0.0/10";

pub const HostPrefixType = enum { PRIMARY, ROUTED, ATTACHED };

/// Which address of a Node's prefix the gateway gets.
pub const GatewayAddressPolicy = enum { EUI64, FIRST_IP, LAST_IP };

/// How each Node gets its part of a host prefix.
pub const HostPrefixIpam = struct {
    /// The length of the prefix that each Node gets.
    prefix_length: u32,
    gateway_address_policy: ?GatewayAddressPolicy = null,

    pub const rules = .{ .prefix_length = Rule.custom };
};

/// Blocks from which the Nodes get their addresses.
pub const HostPrefix = struct {
    name: []const u8,
    type: HostPrefixType,
    prefixes: []const []const u8,
    ipam: ?HostPrefixIpam = null,

    pub const rules = .{ .name = rules_module.not_empty, .prefixes = Rule.custom };

    fn check(prefix: HostPrefix, scope: Scope) Error!void {
        if (prefix.prefixes.len == 0) return scope.refuse("prefixes", "the host prefix needs a block", .{});
        const first = try block_checks.check_block(scope, "prefixes", prefix.prefixes[0]);
        for (prefix.prefixes) |text| {
            const block = try block_checks.check_block(scope, "prefixes", text);
            if (block.first_address.family == .ipv6 and block.prefix_length > limits.host_prefix_length_ipv6_max) return scope.refuse("prefixes", "{s} is smaller than /{d}, the smallest IPv6 block of a host prefix", .{ text, limits.host_prefix_length_ipv6_max });
            if (prefix.type != .PRIMARY and block.first_address.family != first.first_address.family) return scope.refuse("prefixes", "a host prefix of the type {t} cannot have both IPv4 and IPv6", .{prefix.type});
        }
        if (prefix.ipam) |ipam| try prefix.check_ipam(scope, ipam);
    }

    fn check_ipam(prefix: HostPrefix, scope: Scope, ipam: HostPrefixIpam) Error!void {
        if (prefix.type == .PRIMARY) return scope.refuse("ipam", "a host prefix of the type PRIMARY takes none", .{});
        const inner = scope.at(.{ .list = "ipam" });
        for (prefix.prefixes) |text| {
            const block = ip_block.parse_any_address(text).?;
            if (ipam.prefix_length < block.prefix_length or ipam.prefix_length > block.first_address.family.address_bits()) return inner.refuse("prefix_length", "a Node cannot get a /{d} from {s}", .{ ipam.prefix_length, text });
            if (ipam.gateway_address_policy == .EUI64 and block.first_address.family == .ipv4) return inner.refuse("gateway_address_policy", "EUI64 is only for IPv6, and {s} is IPv4", .{text});
        }
        if (ipam.gateway_address_policy != null and prefix.type != .ATTACHED) return inner.refuse("gateway_address_policy", "only a host prefix of the type ATTACHED takes it", .{});
    }
};

/// What a prefix is for.
pub const VpcPrefixType = enum { PRIVATE_ACCESS, POD, SERVICE, LOAD_BALANCER };

/// A block for the workloads in the VPC. A cluster refers to it by its name.
pub const VpcPrefix = struct {
    name: []const u8,
    value: []const u8,
    type: ?VpcPrefixType = null,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.coreweave_name_characters_max } },
        .value = Rule.custom,
    };
};

/// What DHCP tells the Nodes about DNS.
pub const DhcpDns = struct {
    /// The addresses of the servers.
    servers: []const []const u8 = &.{},
    search_domains: []const []const u8 = &.{},

    pub const rules = .{
        .servers = Rule{ .format = .{ .is_valid = is_address, .description = "an IP address such as 10.0.0.2" } },
        .search_domains = Rule{ .format = .{ .is_valid = is_search_domain, .description = "a domain name such as corp.example.com, without a dot at its end" } },
    };

    fn check(dns: DhcpDns, scope: Scope) Error!void {
        if (dns.servers.len + dns.search_domains.len == 0) return scope.fail("it needs servers or search_domains", .{});
        try checks.check_count(scope, "search_domains", dns.search_domains.len, limits.dns_search_domains_max, "domains");
        try checks.refuse_repeated(scope, "servers", dns.servers);
        try checks.refuse_repeated(scope, "search_domains", dns.search_domains);
    }
};

pub const NetworkingVpc = struct {
    name: []const u8,
    zone: AvailabilityZone,
    /// Whether the internet cannot reach the public addresses that the Nodes announce.
    disable_public_services: bool,
    /// Whether the VPC cannot reach the internet.
    disable_public_access: bool,
    /// An empty list leaves the choice to CoreWeave, which has a default for each zone.
    host_prefixes: []const HostPrefix = &.{},
    vpc_prefixes: []const VpcPrefix = &.{},
    dns: ?DhcpDns = null,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.coreweave_name_characters_max } },
    };

    /// CoreWeave does not document whether two VPCs can have the same name. castor needs a difference to tell them apart.
    pub const key: Key = .{ .fields = &.{ "name", "zone" } };

    pub fn check(vpc: NetworkingVpc, scope: Scope) Error!void {
        try vpc.check_host_prefixes(scope);
        try vpc.check_vpc_prefixes(scope);
        if (vpc.dns) |dns| try dns.check(scope.at(.{ .list = "dns" }));
    }

    fn check_host_prefixes(vpc: NetworkingVpc, scope: Scope) Error!void {
        if (vpc.host_prefixes.len == 0) return;
        var primaries: usize = 0;
        for (vpc.host_prefixes, 0..) |prefix, index| {
            try prefix.check(scope.at(.{ .list = "host_prefixes", .index = index }));
            if (prefix.type == .PRIMARY) primaries += 1;
        }
        if (primaries != 1) return scope.refuse("host_prefixes", "{d} have the type PRIMARY, and a VPC has exactly one", .{primaries});
    }

    fn check_vpc_prefixes(vpc: NetworkingVpc, scope: Scope) Error!void {
        for (vpc.vpc_prefixes, 0..) |prefix, index| {
            const element = scope.at(.{ .list = "vpc_prefixes", .index = index });
            const block = try block_checks.check_block(element, "value", prefix.value);
            if (block.overlaps(ip_block.parse_any_address(refused_block).?)) return element.refuse("value", "{s} has addresses of {s}, which CoreWeave does not allow", .{ prefix.value, refused_block });
        }
        try checks.refuse_repeated_field(scope, "vpc_prefixes", vpc.vpc_prefixes, "name");
    }

    /// The prefix with this name in `vpc_prefixes`, or null when there is none.
    pub fn find_prefix(vpc: NetworkingVpc, name: []const u8) ?VpcPrefix {
        for (vpc.vpc_prefixes) |prefix| {
            if (std.mem.eql(u8, prefix.name, name)) return prefix;
        }
        return null;
    }
};

fn is_address(text: []const u8) bool {
    return cidr.Address.parse(text) != null;
}

/// Whether the text is a DNS name of RFC 1123, which has no underscore.
fn is_search_domain(text: []const u8) bool {
    return domain_name.is_domain_name(text) and std.mem.findScalar(u8, text, '_') == null;
}
