//! Customer-managed prefix lists: `aws_prefix_list`, a named list of blocks that routes and the rules of security groups can use.
const checks = @import("checks.zig");
const cidr = @import("../../builtin/cidr.zig");
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// The rule for the ID of a list that no file declares.
pub const id_rule: Rule = .{ .format = .{ .is_valid = is_id, .description = "an ID such as pl-0123456789abcdef0" } };

pub const AddressFamily = enum { IPv4, IPv6 };

/// `Entry` in CloudFormation.
pub const PrefixListEntry = struct {
    cidr: []const u8,
    description: ?[]const u8 = null,

    pub const rules = .{
        .cidr = Rule.custom,
        .description = Rule{ .text = .{ .characters_max = limits.prefix_list_characters_max } },
    };
};

/// AWS::EC2::PrefixList
pub const PrefixList = struct {
    name: []const u8,
    region: Handle(location.Region),
    address_family: AddressFamily,
    /// AWS counts a rule that names the list as this many rules, also when the list has fewer entries.
    max_entries: u32,
    entries: []const PrefixListEntry,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.prefix_list_characters_max } },
        .max_entries = Rule{ .range = limits.prefix_list_max_entries },
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(list: PrefixList, scope: Scope) Error!void {
        if (std.mem.startsWith(u8, list.name, "com.amazonaws")) return scope.refuse("name", "AWS keeps the names that start with com.amazonaws", .{});
        if (list.entries.len > list.max_entries) return scope.refuse("entries", "{d} entries are more than max_entries, {d}", .{ list.entries.len, list.max_entries });
        for (list.entries, 0..) |entry, index| {
            const element = scope.at(.{ .list = "entries", .index = index });
            switch (list.address_family) {
                .IPv4 => _ = try checks.check_block(element, "cidr", entry.cidr),
                .IPv6 => _ = try checks.check_ipv6_block(element, "cidr", entry.cidr),
            }
            for (list.entries[0..index], 0..) |other, other_index| {
                if (list.is_same_block(entry.cidr, other.cidr)) return element.refuse("cidr", "entries[{d}] has the same block", .{other_index});
            }
        }
    }

    pub fn is_same_block(list: PrefixList, a: []const u8, b: []const u8) bool {
        return switch (list.address_family) {
            .IPv4 => std.mem.eql(u8, a, b),
            .IPv6 => cidr.is_same_ipv6(a, b),
        };
    }
};

fn is_id(text: []const u8) bool {
    return checks.is_id(text, "pl-");
}
