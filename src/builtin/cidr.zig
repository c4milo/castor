//! A block of IP addresses, written as `10.0.0.0/16` (RFC 4632, section 3.1) or `2001:db8::/32` (RFC 4291, section 2.3).
const std = @import("std");
const dique = @import("dique");
const ipv4_block = @import("../resources/ipv4_block.zig");

const text_module = dique.text;
const ipv6_groups = 8;

pub const Family = enum {
    ipv4,
    ipv6,

    pub fn address_bits(family: Family) u8 {
        return switch (family) {
            .ipv4 => 32,
            .ipv6 => 128,
        };
    }
};

pub const Address = struct {
    family: Family,
    number: u128,

    /// Reads an IPv6 address without an IPv4 address in it, such as `2001:db8::1`, or an IPv4 address.
    pub fn parse(text: []const u8) ?Address {
        if (ipv4_block.parse_address(text)) |number| return .{ .family = .ipv4, .number = number };
        return .{ .family = .ipv6, .number = parse_ipv6(text) orelse return null };
    }

    /// Writes an IPv6 address as RFC 5952 recommends.
    pub fn format(address: Address, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (address.family) {
            .ipv4 => {
                const bytes = std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(address.number)));
                try writer.print("{d}.{d}.{d}.{d}", .{ bytes[0], bytes[1], bytes[2], bytes[3] });
            },
            .ipv6 => try write_ipv6(address.number, writer),
        }
    }
};

pub const Block = struct {
    first_address: Address,
    /// How many bits, from the left, are the same in every address of the block.
    prefix_length: u8,

    /// `HostBits` says that the address is not the first one of its block, as in `10.0.0.1/16`.
    pub const Error = error{ InvalidBlock, HostBits };

    pub fn parse(text: []const u8) Error!Block {
        const address_text, const length_text = std.mem.cutScalar(u8, text, '/') orelse return error.InvalidBlock;
        const address = Address.parse(address_text) orelse return error.InvalidBlock;
        const prefix_length = text_module.parse_number(length_text, 128) orelse return error.InvalidBlock;
        if (prefix_length > address.family.address_bits()) return error.InvalidBlock;
        const block: Block = .{ .first_address = address, .prefix_length = @intCast(prefix_length) };
        if (address.number & block.last_index() != 0) return error.HostBits;
        return block;
    }

    /// As `parse`, but an IPv4 block is an `InvalidBlock`, also one with `HostBits`.
    pub fn parse_ipv6(text: []const u8) Error!Block {
        // Each IPv6 address has a colon, and no IPv4 address has one.
        if (std.mem.findScalar(u8, text, ':') == null) return error.InvalidBlock;
        return parse(text);
    }

    pub fn format(block: Block, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{f}/{d}", .{ block.first_address, block.prefix_length });
    }

    /// Whether each address of `inner` is in this block too. A block of the other family never is.
    pub fn contains(block: Block, inner: Block) bool {
        if (inner.first_address.family != block.first_address.family or inner.prefix_length < block.prefix_length) return false;
        return inner.first_address.number & ~block.last_index() == block.first_address.number;
    }

    /// Whether the blocks have an address in common. Then one of them contains the other.
    pub fn overlaps(block: Block, other: Block) bool {
        return block.contains(other) or other.contains(block);
    }

    /// The index of the last address. The first one has the index 0.
    pub fn last_index(block: Block) u128 {
        return block.last_subnet_index(block.first_address.family.address_bits());
    }

    /// The address with this index, which must not be more than `last_index`.
    pub fn address_at(block: Block, index: u128) Address {
        return block.subnet_at(block.first_address.family.address_bits(), index).first_address;
    }

    /// The index of the last part of this block that has this prefix length. The first one has the index 0.
    pub fn last_subnet_index(block: Block, prefix_length: u8) u128 {
        std.debug.assert(prefix_length >= block.prefix_length and prefix_length <= block.first_address.family.address_bits());
        // A shift by all 128 bits gives 0, and then the subtraction gives the largest number.
        return std.math.shl(u128, 1, prefix_length - block.prefix_length) -% 1;
    }

    /// The part of this block with this prefix length and this index, which must not be more than `last_subnet_index`.
    pub fn subnet_at(block: Block, prefix_length: u8, index: u128) Block {
        std.debug.assert(index <= block.last_subnet_index(prefix_length));
        const family = block.first_address.family;
        const number = block.first_address.number | std.math.shl(u128, index, family.address_bits() - prefix_length);
        return .{ .first_address = .{ .family = family, .number = number }, .prefix_length = prefix_length };
    }
};

/// Whether two texts are the same IPv6 block. One block has many spellings, such as `2001:DB8::/32` and `2001:db8:0::/32`.
pub fn is_same_ipv6(a: []const u8, b: []const u8) bool {
    return std.meta.eql(Block.parse_ipv6(a) catch return false, Block.parse_ipv6(b) catch return false);
}

/// The number of an address such as `2001:db8::1` (RFC 4291, section 2.2), without an IPv4 address in it. Null when the
/// text is no such address.
pub fn parse_ipv6(text: []const u8) ?u128 {
    const before, const after = std.mem.cut(u8, text, "::") orelse {
        const groups = parse_groups(text) orelse return null;
        return if (groups.count == ipv6_groups) groups.number else null;
    };
    const start = parse_groups(before) orelse return null;
    const end = parse_groups(after) orelse return null;
    if (start.count + end.count >= ipv6_groups) return null;
    return std.math.shl(u128, start.number, 16 * (ipv6_groups - start.count)) | end.number;
}

const Groups = struct { number: u128 = 0, count: usize = 0 };

/// Reads groups of one to four hexadecimal digits as one number. Null when one of them is something else, or when there
/// are too many.
fn parse_groups(text: []const u8) ?Groups {
    var groups: Groups = .{};
    if (text.len == 0) return groups;
    var parts = std.mem.splitScalar(u8, text, ':');
    while (parts.next()) |part| : (groups.count += 1) {
        if (groups.count == ipv6_groups or part.len == 0 or part.len > 4) return null;
        if (!text_module.has_only(part, std.ascii.isHex, "")) return null;
        groups.number = groups.number << 16 | (std.fmt.parseInt(u16, part, 16) catch return null);
    }
    return groups;
}

fn write_ipv6(number: u128, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    var groups: [ipv6_groups]u16 = undefined;
    for (&groups, 0..) |*group, index| group.* = @truncate(number >> @intCast(16 * (ipv6_groups - 1 - index)));
    const zeros = find_longest_zeros(groups);
    if (zeros.len < 2) return write_groups(&groups, writer);
    try write_groups(groups[0..zeros.start], writer);
    try writer.writeAll("::");
    try write_groups(groups[zeros.start + zeros.len ..], writer);
}

fn write_groups(groups: []const u16, writer: *std.Io.Writer) std.Io.Writer.Error!void {
    for (groups, 0..) |group, index| try writer.print("{s}{x}", .{ if (index == 0) "" else ":", group });
}

const Zeros = struct { start: usize = 0, len: usize = 0 };

/// The longest run of groups that are zero, and the first one of two that are equally long.
fn find_longest_zeros(groups: [ipv6_groups]u16) Zeros {
    var longest: Zeros = .{};
    var run: Zeros = .{};
    for (groups, 0..) |group, index| {
        run = if (group == 0) .{ .start = run.start, .len = run.len + 1 } else .{ .start = index + 1 };
        if (run.len > longest.len) longest = run;
    }
    return longest;
}

fn expect_text(expected: []const u8, value: anytype) !void {
    var buffer: [64]u8 = undefined;
    try std.testing.expectEqualStrings(expected, try std.fmt.bufPrint(&buffer, "{f}", .{value}));
}

test "a block is written as RFC 5952 recommends" {
    for ([_][2][]const u8{
        .{ "10.16.0.0/16", "10.16.0.0/16" },
        .{ "0.0.0.0/0", "0.0.0.0/0" },
        .{ "255.255.255.255/32", "255.255.255.255/32" },
        .{ "2001:DB8:0:0:0:0:0:0/32", "2001:db8::/32" },
        .{ "::/0", "::/0" },
        .{ "::1/128", "::1/128" },
        .{ "2001:db8:0:1:1:1:1:1/128", "2001:db8:0:1:1:1:1:1/128" },
        .{ "2001:0:0:1:0:0:0:1/128", "2001:0:0:1::1/128" },
        .{ "2001:db8:0:0:1:0:0:1/128", "2001:db8::1:0:0:1/128" },
        .{ "1:2:3:4:5:6:7:8/128", "1:2:3:4:5:6:7:8/128" },
        .{ "1:2:3:4:5:6:0:0/96", "1:2:3:4:5:6::/96" },
    }) |case| try expect_text(case[1], try Block.parse(case[0]));
}

test "other texts are no block" {
    const wrong = [_][]const u8{ "", "/", "10.0.0.0", "10.0.0.0/", "10.0.0/16", "10.0.0.0/33", "010.0.0.0/8", "10.0.0.0/08", "10.0.0.0/-1", " 10.0.0.0/8", "10.0.0.0/8 ", "10.0.0.0/8/8", "2001:db8::", "::/129", "::1::/128", "::ffff:10.0.0.0/112", "fe80::1%en0/128" };
    for (wrong) |text| try std.testing.expectError(error.InvalidBlock, Block.parse(text));
    for ([_][]const u8{ "10.0.0.1/16", "0.0.0.1/0", "10.0.0.1/31", "2001:db8::1/32", "::1/0" }) |text| try std.testing.expectError(error.HostBits, Block.parse(text));
}

test "a block contains itself and its parts" {
    const Case = struct { []const u8, []const u8, bool, bool };
    for ([_]Case{
        .{ "10.16.0.0/16", "10.16.0.0/16", true, true },
        .{ "10.16.0.0/16", "10.16.255.0/24", true, true },
        .{ "10.16.0.0/16", "10.0.0.0/8", false, true },
        // Both blocks start at the same address.
        .{ "10.16.0.0/24", "10.16.0.0/16", false, true },
        .{ "10.16.0.0/16", "10.17.0.0/16", false, false },
        .{ "0.0.0.0/0", "255.255.255.255/32", true, true },
        .{ "192.0.2.0/31", "192.0.2.1/32", true, true },
        .{ "192.0.2.0/32", "192.0.2.1/32", false, false },
        .{ "2001:db8::/32", "2001:db8:ffff::/48", true, true },
        .{ "::/0", "2001:db8::/32", true, true },
        // The numbers of these addresses are the same.
        .{ "::/0", "0.0.0.0/0", false, false },
        .{ "0.0.0.0/0", "::/128", false, false },
    }) |case| {
        const outer: Block = try .parse(case[0]);
        const inner: Block = try .parse(case[1]);
        errdefer std.debug.print("{f} and {f}\n", .{ outer, inner });
        try std.testing.expectEqual(case[2], outer.contains(inner));
        try std.testing.expectEqual(case[3], outer.overlaps(inner));
        try std.testing.expectEqual(case[3], inner.overlaps(outer));
    }
}

test "the last address of a block" {
    for ([_][2][]const u8{
        .{ "10.16.0.0/16", "10.16.255.255" },
        .{ "0.0.0.0/0", "255.255.255.255" },
        .{ "192.0.2.0/31", "192.0.2.1" },
        .{ "192.0.2.1/32", "192.0.2.1" },
        .{ "2001:db8::/64", "2001:db8::ffff:ffff:ffff:ffff" },
        .{ "::/0", "ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff" },
    }) |case| {
        const block: Block = try .parse(case[0]);
        try expect_text(case[1], block.address_at(block.last_index()));
    }
}

test "the subnets of one size follow each other and fill the block" {
    for ([_][]const u8{ "192.0.2.16/28", "2001:db8::10/124" }) |text| {
        const block: Block = try .parse(text);
        for (block.prefix_length..block.first_address.family.address_bits() + 1) |length| {
            const prefix_length: u8 = @intCast(length);
            var next = block.first_address.number;
            for (0..@intCast(block.last_subnet_index(prefix_length) + 1)) |index| {
                const subnet = block.subnet_at(prefix_length, index);
                try std.testing.expectEqual(next, subnet.first_address.number);
                try std.testing.expect(block.contains(subnet));
                next += subnet.last_index() + 1;
            }
            try std.testing.expectEqual(block.first_address.number + block.last_index() + 1, next);
        }
    }
}

test "the subnets of the largest blocks" {
    for ([_][]const u8{ "::/0", "0.0.0.0/0" }, [_][]const u8{ "8000::/1", "128.0.0.0/1" }) |text, second_half| {
        const block: Block = try .parse(text);
        try expect_text(text, block.subnet_at(0, 0));
        try expect_text(second_half, block.subnet_at(1, 1));
        try std.testing.expectEqual(0, block.last_subnet_index(0));
    }
}

test "an IPv6 block has an address and a prefix" {
    for ([_]struct { []const u8, u128, u8 }{
        .{ "::/0", 0, 0 },
        .{ "::1/128", 1, 128 },
        .{ "2001:db8::/32", 0x20010db8 << 96, 32 },
        .{ "2001:db8:0:1::/64", 0x20010db800000001 << 64, 64 },
        .{ "1:2:3:4:5:6:7:8/128", 0x00010002000300040005000600070008, 128 },
        .{ "1:2:3:4:5:6:7::/112", 0x00010002000300040005000600070000, 112 },
        .{ "::2:3:4:5:6:7:8/128", 0x00000002000300040005000600070008, 128 },
    }) |case| try std.testing.expectEqual(Block{ .first_address = .{ .family = .ipv6, .number = case[1] }, .prefix_length = case[2] }, try Block.parse_ipv6(case[0]));
}

test "other texts are no IPv6 block" {
    const wrong = [_][]const u8{ "", "/", "::", "::/", "::/129", "::/064", ":/0", ":::/0", "1::2::3/128", "1:2:3:4:5:6:7/128", "1:2:3:4:5:6:7:8:9/128", "1:2:3:4:5:6:7:8::/128", "12345::/16", "g::/16", "1:/16", ":1/16", " ::/0", "::/0 ", "+1::/16", "1_0::/16", "10.0.0.0/8", "10.0.0.1/8", "::ffff:192.0.2.1/128", "fe80::1%en0/128" };
    for (wrong) |text| try std.testing.expectError(error.InvalidBlock, Block.parse_ipv6(text));
    for ([_][]const u8{ "2001:db8::1/32", "::1/0", "::1/127" }) |text| try std.testing.expectError(error.HostBits, Block.parse_ipv6(text));
}

test "an IPv6 block contains itself and its parts" {
    const outer = try Block.parse_ipv6("2001:db8::/32");
    for ([_][]const u8{ "2001:db8::/32", "2001:db8:1::/48", "2001:db8::1/128" }) |text| try std.testing.expect(outer.contains(try .parse_ipv6(text)));
    for ([_][]const u8{ "2001:db9::/32", "2001::/16", "::/0" }) |text| try std.testing.expect(!outer.contains(try .parse_ipv6(text)));
}

test "one IPv6 block has many spellings" {
    for ([_][]const u8{ "2001:DB8::/32", "2001:0db8::/32", "2001:db8:0:0:0:0:0:0/32", "2001:db8:0::/32" }) |text| try std.testing.expect(is_same_ipv6("2001:db8::/32", text));
    for ([_][]const u8{ "2001:db8::/33", "2001:db9::/32", "10.0.0.0/8" }) |text| try std.testing.expect(!is_same_ipv6("2001:db8::/32", text));
}
