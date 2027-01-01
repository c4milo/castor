//! What a VPC tells its instances about names and time: `aws.dhcp_options` and `aws.vpc_dhcp_options_association`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source = @import("data_source.zig");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// AWS's word for its own DNS server.
const amazon_dns = "AmazonProvidedDNS";

/// AWS::EC2::DHCPOptions. Nobody can change a set: AWS needs a new one.
pub const DhcpOptions = struct {
    name: []const u8,
    region: Handle(location.Region),
    /// Addresses, or only `AmazonProvidedDNS`. AWS does not need them, but without them the instances can have no DNS.
    domain_name_servers: []const []const u8,
    /// What an instance adds to a name without dots.
    domain_name: ?[]const u8 = null,
    ntp_servers: []const []const u8 = &.{},
    netbios_name_servers: []const []const u8 = &.{},
    netbios_node_type: ?u16 = null,
    /// In seconds.
    ipv6_address_preferred_lease_time: ?u32 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = checks.tag_name_rule,
        .domain_name = Rule{ .format = .{ .is_valid = domain_name.is_domain_name, .description = "a domain name such as example.com" } },
        .domain_name_servers = Rule.custom,
        .ntp_servers = address_rule,
        .netbios_name_servers = address_rule,
        .netbios_node_type = Rule.custom,
        .ipv6_address_preferred_lease_time = Rule{ .range = limits.dhcp_ipv6_lease_seconds },
    };
    const address_rule: Rule = .{ .format = .{ .is_valid = ipv4_block.is_address, .description = "an IPv4 address such as 10.0.0.2" } };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(options: DhcpOptions, scope: Scope) Error!void {
        try options.check_name_servers(scope);
        inline for (.{ "domain_name_servers", "ntp_servers", "netbios_name_servers" }) |list| {
            const servers = @field(options, list);
            if (servers.len > limits.dhcp_servers_max) return scope.refuse(list, "{d} servers are more than {d}", .{ servers.len, limits.dhcp_servers_max });
            try scope.check_unique(list, servers);
        }
        if (options.netbios_node_type) |node_type| {
            if (std.mem.findScalar(u16, &.{ 1, 2, 4, 8 }, node_type) == null) return scope.refuse("netbios_node_type", "{d} is not 1, 2, 4 or 8", .{node_type});
        }
        if (options.netbios_name_servers.len > 0 and options.netbios_node_type == null) return scope.fail("missing argument for netbios_node_type, which netbios_name_servers needs", .{});
    }

    fn check_name_servers(options: DhcpOptions, scope: Scope) Error!void {
        if (options.domain_name_servers.len == 0) return scope.refuse("domain_name_servers", "the set needs a server, such as " ++ amazon_dns, .{});
        for (options.domain_name_servers, 0..) |server, index| {
            const element = scope.at(.{ .list = "domain_name_servers", .index = index });
            if (std.mem.eql(u8, server, amazon_dns)) {
                if (options.domain_name_servers.len > 1) return element.fail(amazon_dns ++ " cannot be beside another server", .{});
            } else if (!ipv4_block.is_address(server)) return element.fail("\"{s}\" is not an IPv4 address such as 10.0.0.2, or " ++ amazon_dns, .{server});
        }
    }
};

/// AWS::EC2::VPCDHCPOptionsAssociation. A VPC has one set, and a set can have several VPCs.
pub const VpcDhcpOptionsAssociation = struct {
    vpc: Handle(network.Vpc),
    dhcp_options: Handle(DhcpOptions),

    pub const key: Key = .{ .fields = &.{"vpc"} };
    pub const parent = "vpc";

    pub fn check(association: VpcDhcpOptionsAssociation, scope: Scope) Error!void {
        try data_source.refuse_change(scope, "vpc", association.vpc);
        try checks.check_same_location(scope, association, "dhcp_options", association.dhcp_options);
    }
};
