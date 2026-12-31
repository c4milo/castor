//! The options of the two tunnels of a VPN connection.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const cidr = @import("../../builtin/cidr.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

pub const IkeVersion = enum { ikev1, ikev2 };
pub const EncryptionAlgorithm = enum { AES128, AES256, @"AES128-GCM-16", @"AES256-GCM-16" };
pub const IntegrityAlgorithm = enum { SHA1, @"SHA2-256", @"SHA2-384", @"SHA2-512" };
pub const DpdTimeoutAction = enum { clear, none, restart };
pub const StartupAction = enum { add, start };

/// The Diffie-Hellman groups of each phase.
const phase1_groups = [_]u16{ 2, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 35 };
const phase2_groups = [_]u16{ 2, 5, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 35, 36, 37 };

/// The link-local addresses. The inside addresses of a tunnel are a part of them.
const link_local_block = "169.254.0.0/16";
const inside_prefix_length = 30;
/// The blocks that AWS keeps for itself.
const reserved_blocks = [_][]const u8{ "169.254.0.0/30", "169.254.1.0/30", "169.254.2.0/30", "169.254.3.0/30", "169.254.4.0/30", "169.254.5.0/30", "169.254.169.252/30" };
/// The unique local addresses that AWS takes for the inside of a tunnel.
const unique_local_block = cidr.Block.parse_ipv6("fd00::/8") catch unreachable;
const inside_ipv6_prefix_length = 126;

/// VpnTunnelOptionsSpecification of AWS::EC2::VPNConnection, without `PreSharedKey`: castor holds no secrets, and AWS makes
/// the key. A field without a value has the default of AWS.
pub const VpnTunnelOptionsSpecification = struct {
    /// A /30 block inside 169.254.0.0/16.
    tunnel_inside_cidr: ?[]const u8 = null,
    /// A /126 block inside fd00::/8.
    tunnel_inside_ipv6_cidr: ?[]const u8 = null,
    ike_versions: []const IkeVersion = &.{},
    phase1_dh_group_numbers: []const u16 = &.{},
    phase1_encryption_algorithms: []const EncryptionAlgorithm = &.{},
    phase1_integrity_algorithms: []const IntegrityAlgorithm = &.{},
    phase1_lifetime_seconds: ?u32 = null,
    phase2_dh_group_numbers: []const u16 = &.{},
    phase2_encryption_algorithms: []const EncryptionAlgorithm = &.{},
    phase2_integrity_algorithms: []const IntegrityAlgorithm = &.{},
    phase2_lifetime_seconds: ?u32 = null,
    rekey_margin_time_seconds: ?u32 = null,
    rekey_fuzz_percentage: ?u32 = null,
    replay_window_size: ?u32 = null,
    dpd_timeout_action: ?DpdTimeoutAction = null,
    dpd_timeout_seconds: ?u32 = null,
    startup_action: ?StartupAction = null,
    enable_tunnel_lifecycle_control: ?bool = null,

    pub const rules = .{
        .tunnel_inside_cidr = Rule.custom,
        .tunnel_inside_ipv6_cidr = Rule.custom,
        .phase1_dh_group_numbers = Rule.custom,
        .phase1_lifetime_seconds = Rule{ .range = limits.vpn_phase1_lifetime_seconds },
        .phase2_dh_group_numbers = Rule.custom,
        .phase2_lifetime_seconds = Rule{ .range = limits.vpn_phase2_lifetime_seconds },
        .rekey_margin_time_seconds = Rule.custom,
        .rekey_fuzz_percentage = Rule{ .range = limits.vpn_rekey_fuzz_percentage },
        .replay_window_size = Rule{ .range = limits.vpn_replay_window_size },
        .dpd_timeout_seconds = Rule{ .range = limits.vpn_dpd_timeout_seconds },
    };

    /// Checks one element of the list `vpn_tunnel_options_specifications`.
    pub fn check(tunnel: VpnTunnelOptionsSpecification, scope: Scope) Error!void {
        if (tunnel.tunnel_inside_cidr) |text| try check_inside_block(scope, text);
        if (tunnel.tunnel_inside_ipv6_cidr) |text| try check_inside_ipv6_block(scope, text);
        try check_groups(scope, "phase1_dh_group_numbers", tunnel.phase1_dh_group_numbers, &phase1_groups);
        try check_groups(scope, "phase2_dh_group_numbers", tunnel.phase2_dh_group_numbers, &phase2_groups);
        inline for (set_fields) |field| try scope.check_unique(field, @field(tunnel, field));
        try tunnel.check_times(scope);
        const is_only_ikev1 = tunnel.ike_versions.len == 1 and tunnel.ike_versions[0] == .ikev1;
        if (tunnel.startup_action == .start and is_only_ikev1) return scope.refuse("startup_action", "AWS starts a tunnel only with ikev2, which ike_versions does not have", .{});
    }

    /// Phase 2 is shorter than phase 1, and its new keys come in its second half.
    fn check_times(tunnel: VpnTunnelOptionsSpecification, scope: Scope) Error!void {
        const phase1 = tunnel.phase1_lifetime_seconds orelse defaults.phase1_lifetime_seconds;
        const phase2 = tunnel.phase2_lifetime_seconds orelse defaults.phase2_lifetime_seconds;
        if (phase2 >= phase1) {
            if (tunnel.phase2_lifetime_seconds == null) return scope.refuse("phase2_lifetime_seconds", "it needs a value less than {d}, the phase1_lifetime_seconds, because the default of AWS is {d}", .{ phase1, phase2 });
            return scope.refuse("phase2_lifetime_seconds", "{d} is not less than {d}, the phase1_lifetime_seconds", .{ phase2, phase1 });
        }
        const margin = tunnel.rekey_margin_time_seconds orelse defaults.rekey_margin_time_seconds;
        if (margin >= limits.vpn_rekey_margin_time_seconds_min and margin <= phase2 / 2) return;
        return scope.refuse("rekey_margin_time_seconds", "{d} is not between {d} and {d}, half of the seconds of phase 2", .{ margin, limits.vpn_rekey_margin_time_seconds_min, phase2 / 2 });
    }
};

/// AWS's defaults. `dpd_timeout_seconds` is not here, because one document of AWS says 30 and another one 40. Half of the
/// shortest phase 2 is longer than this margin.
pub const defaults = .{
    .phase1_lifetime_seconds = limits.vpn_phase1_lifetime_seconds.max,
    .phase2_lifetime_seconds = limits.vpn_phase2_lifetime_seconds.max,
    .rekey_margin_time_seconds = 270,
    .rekey_fuzz_percentage = 100,
    .replay_window_size = 1024,
    .dpd_timeout_action = "clear",
    .startup_action = "add",
};

/// The fields that AWS takes in any order.
pub const set_fields = .{
    "ike_versions",
    "phase1_dh_group_numbers",
    "phase1_encryption_algorithms",
    "phase1_integrity_algorithms",
    "phase2_dh_group_numbers",
    "phase2_encryption_algorithms",
    "phase2_integrity_algorithms",
};

fn check_groups(scope: Scope, list: []const u8, groups: []const u16, allowed: []const u16) Error!void {
    for (groups, 0..) |group, index| {
        if (std.mem.findScalar(u16, allowed, group) == null) return scope.at(.{ .list = list, .index = index }).fail("AWS does not take the Diffie-Hellman group {d} in this phase. It takes {any}", .{ group, allowed });
    }
}

fn check_inside_block(scope: Scope, text: []const u8) Error!void {
    const parameter = "tunnel_inside_cidr";
    const block = try checks.check_block(scope, parameter, text);
    if (block.prefix_length != inside_prefix_length or !network.parse_checked(link_local_block).contains(block)) return scope.refuse(parameter, "{s} is not a /{d} block inside {s}", .{ text, inside_prefix_length, link_local_block });
    for (reserved_blocks) |reserved| {
        if (std.mem.eql(u8, reserved, text)) return scope.refuse(parameter, "AWS keeps {s} for itself", .{text});
    }
}

fn check_inside_ipv6_block(scope: Scope, text: []const u8) Error!void {
    const parameter = "tunnel_inside_ipv6_cidr";
    const block = try checks.check_ipv6_block(scope, parameter, text);
    if (block.prefix_length != inside_ipv6_prefix_length or !unique_local_block.contains(block)) return scope.refuse(parameter, "{s} is not a /{d} block inside {f}", .{ text, inside_ipv6_prefix_length, unique_local_block });
}
