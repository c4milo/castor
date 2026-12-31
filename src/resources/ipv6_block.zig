//! A block of IPv6 addresses, written as `2001:db8::/32` (RFC 4291 §2.3).
const std = @import("std");
const dique = @import("dique");

const text_module = dique.text;

/// An address has eight groups of 16 bits.
const groups_max = 8;

pub const Ipv6Block = struct {
    /// The first address of the block.
    address: u128,
    /// How many bits, from the left, are the same in every address of the block.
    prefix_length: u8,

    /// `HostBits` says that the address is not the first one of its block, as in `2001:db8::1/32`.
    pub const Error = error{ InvalidBlock, HostBits };

    pub fn parse(text: []const u8) Error!Ipv6Block {
        const slash = std.mem.findScalar(u8, text, '/') orelse return error.InvalidBlock;
        const prefix_length = text_module.parse_number(text[slash + 1 ..], 128) orelse return error.InvalidBlock;
        const block: Ipv6Block = .{ .address = parse_address(text[0..slash]) orelse return error.InvalidBlock, .prefix_length = @intCast(prefix_length) };
        if (block.address & ~block.mask() != 0) return error.HostBits;
        return block;
    }

    /// Whether two texts are the same block. One block has many spellings, such as `2001:DB8::/32` and `2001:db8:0::/32`.
    pub fn is_same(a: []const u8, b: []const u8) bool {
        return std.meta.eql(parse(a) catch return false, parse(b) catch return false);
    }

    fn mask(block: Ipv6Block) u128 {
        std.debug.assert(block.prefix_length <= 128);
        if (block.prefix_length == 0) return 0;
        return @as(u128, std.math.maxInt(u128)) << @intCast(128 - block.prefix_length);
    }
};

/// Reads one address, such as `2001:db8::1`. It takes no IPv4 address at the end, as in `::ffff:192.0.2.1`.
fn parse_address(text: []const u8) ?u128 {
    const before, const after = std.mem.cut(u8, text, "::") orelse {
        const groups = parse_groups(text) orelse return null;
        return if (groups.len == groups_max) groups.bits else null;
    };
    const head = parse_groups(before) orelse return null;
    const tail = parse_groups(after) orelse return null;
    // The two colons stand for one group of zeros or more.
    if (head.len + tail.len >= groups_max) return null;
    if (head.len == 0) return tail.bits;
    return head.bits << @intCast(16 * (groups_max - head.len)) | tail.bits;
}

const Groups = struct { bits: u128 = 0, len: usize = 0 };

/// Reads groups such as `2001:db8`. An empty text has none.
fn parse_groups(text: []const u8) ?Groups {
    var groups: Groups = .{};
    if (text.len == 0) return groups;
    var parts = std.mem.splitScalar(u8, text, ':');
    while (parts.next()) |part| {
        const is_group = part.len >= 1 and part.len <= 4 and text_module.has_only(part, std.ascii.isHex, "");
        if (!is_group or groups.len == groups_max) return null;
        groups.bits = groups.bits << 16 | (std.fmt.parseInt(u16, part, 16) catch return null);
        groups.len += 1;
    }
    return groups;
}

test "a block has an address and a prefix" {
    for ([_]struct { []const u8, u128, u8 }{
        .{ "::/0", 0, 0 },
        .{ "::1/128", 1, 128 },
        .{ "2001:db8::/32", 0x20010db8 << 96, 32 },
        .{ "2001:db8:0:1::/64", 0x20010db800000001 << 64, 64 },
        .{ "1:2:3:4:5:6:7:8/128", 0x00010002000300040005000600070008, 128 },
        .{ "1:2:3:4:5:6:7::/112", 0x00010002000300040005000600070000, 112 },
        .{ "::2:3:4:5:6:7:8/128", 0x00000002000300040005000600070008, 128 },
    }) |case| try std.testing.expectEqual(Ipv6Block{ .address = case[1], .prefix_length = case[2] }, try Ipv6Block.parse(case[0]));
}

test "other texts are no block" {
    const wrong = [_][]const u8{ "", "/", "::", "::/", "::/129", "::/064", ":/0", ":::/0", "1::2::3/128", "1:2:3:4:5:6:7/128", "1:2:3:4:5:6:7:8:9/128", "1:2:3:4:5:6:7:8::/128", "12345::/16", "g::/16", "1:/16", ":1/16", " ::/0", "::/0 ", "+1::/16", "1_0::/16", "10.0.0.0/8", "::ffff:192.0.2.1/128", "fe80::1%en0/128" };
    for (wrong) |text| try std.testing.expectError(error.InvalidBlock, Ipv6Block.parse(text));
    for ([_][]const u8{ "2001:db8::1/32", "::1/0", "::1/127" }) |text| try std.testing.expectError(error.HostBits, Ipv6Block.parse(text));
}

test "one block has many spellings" {
    for ([_][]const u8{ "2001:DB8::/32", "2001:0db8::/32", "2001:db8:0:0:0:0:0:0/32", "2001:db8:0::/32" }) |text| try std.testing.expect(Ipv6Block.is_same("2001:db8::/32", text));
    for ([_][]const u8{ "2001:db8::/33", "2001:db9::/32", "10.0.0.0/8" }) |text| try std.testing.expect(!Ipv6Block.is_same("2001:db8::/32", text));
}
