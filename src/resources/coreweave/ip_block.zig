//! What CoreWeave needs beside `cidr.Block`: for some blocks, it takes any address, and not only the first one.
const std = @import("std");
const cidr = @import("../../builtin/cidr.zig");
const dique = @import("dique");

const Block = cidr.Block;

/// Reads a block, such as `10.0.0.0/13` or `2001:db8::/48`, from any of its addresses. Null when the text is no block.
/// `check_network` in `block_checks.zig` refuses all but the first address, where CoreWeave does.
pub fn parse_any_address(text: []const u8) ?Block {
    return Block.parse(text) catch |err| switch (err) {
        error.InvalidBlock => null,
        error.HostBits => read_block_of_address(text),
    };
}

/// The block that has the address. Only its host bits are wrong, so both parts of the text are right.
fn read_block_of_address(text: []const u8) Block {
    const address, const length = std.mem.cutScalar(u8, text, '/').?;
    var block: Block = .{ .first_address = cidr.Address.parse(address).?, .prefix_length = @intCast(dique.text.parse_number(length, 128).?) };
    block.first_address.number &= ~block.last_index();
    return block;
}

/// Whether the block is IPv6 and has only addresses that stand for IPv4 ones. RFC 4291, section 2.5.5.2.
pub fn is_ipv4_mapped(block: Block) bool {
    return block.first_address.family == .ipv6 and block.first_address.number >> 32 == 0xffff;
}

/// The name of a family, for a message.
pub fn name_of(family: cidr.Family) []const u8 {
    return switch (family) {
        .ipv4 => "IPv4",
        .ipv6 => "IPv6",
    };
}

test "a block from any of its addresses" {
    for ([_][2][]const u8{
        .{ "10.0.0.0/13", "10.0.0.0/13" },
        .{ "10.7.0.1/13", "10.0.0.0/13" },
        .{ "10.0.0.1/0", "0.0.0.0/0" },
        .{ "10.0.0.1/32", "10.0.0.1/32" },
        .{ "2001:db8::1/64", "2001:db8::/64" },
        .{ "::1/0", "::/0" },
        .{ "::1/128", "::1/128" },
    }) |case| try std.testing.expectEqual(try Block.parse(case[1]), parse_any_address(case[0]).?);
    for ([_][]const u8{ "", "10.0.0.0", "10.0.0.1/33", "10.0.0/8", "10.0.0.1/08", "2001:db8::", "2001:db8::1/129", "x/8" }) |text| try std.testing.expectEqual(null, parse_any_address(text));
}

test "IPv6 blocks that stand for IPv4 ones" {
    for ([_][]const u8{ "::ffff:0:0/96", "::ffff:a00:1/128" }) |text| try std.testing.expect(is_ipv4_mapped(try .parse(text)));
    for ([_][]const u8{ "0.0.0.0/0", "::/0", "2001:db8::/32" }) |text| try std.testing.expect(!is_ipv4_mapped(try .parse(text)));
}
