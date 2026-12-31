//! A block of IPv4 addresses, written as `10.0.0.0/16` (RFC 4632 §3.1).
const std = @import("std");
const dique = @import("dique");

const text_module = dique.text;

pub const Ipv4Block = struct {
    /// The first address of the block.
    address: u32,
    /// How many bits, from the left, are the same in every address of the block.
    prefix_length: u6,

    /// `HostBits` says that the address is not the first one of its block, as in `10.0.0.1/16`. AWS would store
    /// `10.0.0.0/16`, and the file would then always differ from AWS.
    pub const Error = error{ InvalidBlock, HostBits };

    pub fn parse(text: []const u8) Error!Ipv4Block {
        const slash = std.mem.findScalar(u8, text, '/') orelse return error.InvalidBlock;
        const prefix_length = text_module.parse_number(text[slash + 1 ..], 32) orelse return error.InvalidBlock;
        const block: Ipv4Block = .{ .address = parse_address(text[0..slash]) orelse return error.InvalidBlock, .prefix_length = @intCast(prefix_length) };
        if (block.address & ~block.mask() != 0) return error.HostBits;
        return block;
    }

    /// Whether each address of `inner` is in this block too.
    pub fn contains(block: Ipv4Block, inner: Ipv4Block) bool {
        return inner.prefix_length >= block.prefix_length and inner.address & block.mask() == block.address;
    }

    /// Whether the two blocks have an address in common.
    pub fn overlaps(block: Ipv4Block, other: Ipv4Block) bool {
        return block.contains(other) or other.contains(block);
    }

    pub fn last_address(block: Ipv4Block) u32 {
        return block.address | ~block.mask();
    }

    fn mask(block: Ipv4Block) u32 {
        std.debug.assert(block.prefix_length <= 32);
        return @truncate(@as(u64, std.math.maxInt(u32)) << (32 - block.prefix_length));
    }
};

/// Whether the text is one address, such as `192.0.2.1`.
pub fn is_address(text: []const u8) bool {
    return parse_address(text) != null;
}

/// Reads one address, such as `192.0.2.1`.
pub fn parse_address(text: []const u8) ?u32 {
    var parts = std.mem.splitScalar(u8, text, '.');
    var address: u32 = 0;
    for (0..4) |_| address = address << 8 | (text_module.parse_number(parts.next() orelse return null, 255) orelse return null);
    return if (parts.next() == null) address else null;
}

test "a block has an address and a prefix" {
    try std.testing.expectEqual(Ipv4Block{ .address = 0x0a100000, .prefix_length = 16 }, try Ipv4Block.parse("10.16.0.0/16"));
    try std.testing.expectEqual(Ipv4Block{ .address = 0, .prefix_length = 0 }, try Ipv4Block.parse("0.0.0.0/0"));
    try std.testing.expectEqual(Ipv4Block{ .address = 0xffffffff, .prefix_length = 32 }, try Ipv4Block.parse("255.255.255.255/32"));
}

test "other texts are no block" {
    const wrong = [_][]const u8{ "", "/", "10.0.0.0", "10.0.0.0/", "10.0.0/16", "10.0.0.0.0/16", "10.0.0.256/32", "10.0.0.0/33", "010.0.0.0/8", "10.0.0.0/08", "10.0.0.0/+8", " 10.0.0.0/8", "10.0.0.0/8 ", "::/0", "10..0.0/8" };
    for (wrong) |text| try std.testing.expectError(error.InvalidBlock, Ipv4Block.parse(text));
    try std.testing.expectError(error.HostBits, Ipv4Block.parse("10.0.0.1/16"));
    try std.testing.expectError(error.HostBits, Ipv4Block.parse("0.0.0.1/0"));
}

test "a block contains itself and its parts" {
    const outer = try Ipv4Block.parse("10.16.0.0/16");
    for ([_][]const u8{ "10.16.0.0/16", "10.16.0.0/24", "10.16.255.0/24" }) |text| try std.testing.expect(outer.contains(try .parse(text)));
    for ([_][]const u8{ "10.17.0.0/24", "10.0.0.0/8", "0.0.0.0/0" }) |text| try std.testing.expect(!outer.contains(try .parse(text)));
}

test "two blocks overlap when one contains the other" {
    const block = try Ipv4Block.parse("10.16.0.0/16");
    for ([_][]const u8{ "10.16.0.0/16", "10.16.1.0/24", "10.0.0.0/8" }) |text| try std.testing.expect(block.overlaps(try .parse(text)));
    for ([_][]const u8{ "10.17.0.0/16", "10.15.255.0/24" }) |text| try std.testing.expect(!block.overlaps(try .parse(text)));
}

test "the last address of a block" {
    for ([_][2][]const u8{ .{ "10.16.0.0/16", "10.16.255.255" }, .{ "10.0.0.16/28", "10.0.0.31" }, .{ "0.0.0.0/0", "255.255.255.255" }, .{ "192.0.2.1/32", "192.0.2.1" } }) |case| {
        try std.testing.expectEqual(parse_address(case[1]).?, (try Ipv4Block.parse(case[0])).last_address());
    }
}
