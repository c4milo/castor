//! The checks of the CIDR blocks that several resources of CoreWeave share.
const std = @import("std");
const alondra = @import("alondra");
const cidr = @import("../../builtin/cidr.zig");
const checks = @import("../checks.zig");
const scope_module = @import("../scope.zig");
const ip_block = @import("ip_block.zig");

const Error = alondra.Error;
const Block = cidr.Block;
const Scope = scope_module.Scope;

pub fn check_block(scope: Scope, field: []const u8, text: []const u8) Error!Block {
    return ip_block.parse_any_address(text) orelse scope.refuse(field, "\"{s}\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/48", .{text});
}

/// Checks a block of a list for which CoreWeave refuses an address that is not the first of its block.
pub fn check_network(scope: Scope, field: []const u8, text: []const u8) Error!Block {
    return Block.parse(text) catch |err| switch (err) {
        error.InvalidBlock => check_block(scope, field, text),
        error.HostBits => scope.refuse(field, "{s} does not start at the first address of its block", .{text}),
    };
}

/// Eight groups of four digits with a colon after each but the last, and then `/128`.
const canonical_characters_max = 8 * 5 - 1 + 4;

/// As `check_network`, where CoreWeave also takes only one spelling of a block, and no IPv4 block in the form of IPv6.
pub fn check_canonical_network(scope: Scope, field: []const u8, text: []const u8) Error!Block {
    const block = try check_network(scope, field, text);
    if (ip_block.is_ipv4_mapped(block)) return scope.refuse(field, "write {s} as an IPv4 block", .{text});
    var buffer: [canonical_characters_max]u8 = undefined;
    const canonical = std.fmt.bufPrint(&buffer, "{f}", .{block}) catch unreachable; // The buffer has room for eight whole groups.
    if (!std.mem.eql(u8, text, canonical)) return scope.refuse(field, "write {s} as {s}", .{ text, canonical });
    return block;
}

/// Checks each block of a list, and refuses the same text twice.
pub fn check_blocks(scope: Scope, field: []const u8, texts: []const []const u8, comptime check_one: fn (Scope, []const u8, []const u8) Error!Block) Error!void {
    for (texts) |text| _ = try check_one(scope, field, text);
    try checks.refuse_repeated(scope, field, texts);
}
