//! A block of IP addresses, written as `10.0.0.0/16` (RFC 4632, section 3.1) or `2001:db8::/32` (RFC 4291, section 2.3).
//! It knows nothing about a provider.
const std = @import("std");
const dique = @import("dique");
const ipv4_block = @import("resources/ipv4_block.zig");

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

pub const IpAddress = struct {
    family: Family,
    number: u128,

    /// Reads an IPv6 address without an IPv4 address in it, such as `2001:db8::1`, or an IPv4 address.
    pub fn parse(text: []const u8) ?IpAddress {
        if (ipv4_block.parse_address(text)) |number| return .{ .family = .ipv4, .number = number };
        return .{ .family = .ipv6, .number = parse_ipv6(text) orelse return null };
    }

    /// Writes an IPv6 address as RFC 5952 recommends.
    pub fn format(address: IpAddress, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        switch (address.family) {
            .ipv4 => {
                const bytes = std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(address.number)));
                try writer.print("{d}.{d}.{d}.{d}", .{ bytes[0], bytes[1], bytes[2], bytes[3] });
            },
            .ipv6 => try write_ipv6(address.number, writer),
        }
    }
};

pub const CidrBlock = struct {
    first_address: IpAddress,
    /// How many bits, from the left, are the same in every address of the block.
    prefix_length: u8,

    /// `HostBits` says that the address is not the first one of its block, as in `10.0.0.1/16`.
    pub const Error = error{ InvalidBlock, HostBits };

    pub fn parse(text: []const u8) Error!CidrBlock {
        const slash = std.mem.findScalar(u8, text, '/') orelse return error.InvalidBlock;
        const address = IpAddress.parse(text[0..slash]) orelse return error.InvalidBlock;
        const prefix_length = text_module.parse_number(text[slash + 1 ..], 128) orelse return error.InvalidBlock;
        if (prefix_length > address.family.address_bits()) return error.InvalidBlock;
        const block: CidrBlock = .{ .first_address = address, .prefix_length = @intCast(prefix_length) };
        if (address.number & block.last_index() != 0) return error.HostBits;
        return block;
    }

    pub fn format(block: CidrBlock, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.print("{f}/{d}", .{ block.first_address, block.prefix_length });
    }

    /// Whether each address of `inner` is in this block too. A block of the other family never is.
    pub fn contains(block: CidrBlock, inner: CidrBlock) bool {
        if (inner.first_address.family != block.first_address.family or inner.prefix_length < block.prefix_length) return false;
        return inner.first_address.number & ~block.last_index() == block.first_address.number;
    }

    /// Whether the blocks have an address in common. Then one of them contains the other.
    pub fn overlaps(block: CidrBlock, other: CidrBlock) bool {
        return block.contains(other) or other.contains(block);
    }

    /// The index of the last address. The first one has the index 0.
    pub fn last_index(block: CidrBlock) u128 {
        const host_bits = block.first_address.family.address_bits() - block.prefix_length;
        // A shift by all 128 bits gives 0, and then the subtraction gives the largest number.
        return std.math.shl(u128, 1, host_bits) -% 1;
    }

    /// The address with this index, which must not be more than `last_index`.
    pub fn address_at(block: CidrBlock, index: u128) IpAddress {
        std.debug.assert(index <= block.last_index());
        return .{ .family = block.first_address.family, .number = block.first_address.number | index };
    }
};

/// The addresses of a block that no subnet has yet.
///
/// Each subnet gets the lowest place that is free and long enough. So the subnets before it never change, and a small
/// subnet fills a gap that a larger one left. The free blocks always have different sizes, and a larger one has higher
/// addresses. So `take` fails only when fewer addresses are free than the subnet needs.
pub const FreeSpace = struct {
    family: Family,
    /// The first address of the free block with each prefix length.
    free: [128 + 1]?u128 = @splat(null),

    pub fn init(block: CidrBlock) FreeSpace {
        var space: FreeSpace = .{ .family = block.first_address.family };
        space.free[block.prefix_length] = block.first_address.number;
        return space;
    }

    /// The next subnet, or null when the block has no space for it. The prefix length must be one of the family.
    pub fn take(space: *FreeSpace, prefix_length: u8) ?CidrBlock {
        const address_bits = space.family.address_bits();
        std.debug.assert(prefix_length <= address_bits);
        var length = prefix_length;
        while (space.free[length] == null) : (length -= 1) {
            if (length == 0) return null;
        }
        const first = space.free[length].?;
        space.free[length] = null;
        // The subnet gets the start of the free block. Half of what is left becomes free at each step.
        while (length < prefix_length) {
            length += 1;
            space.free[length] = first | std.math.shl(u128, 1, address_bits - length);
        }
        return .{ .first_address = .{ .family = space.family, .number = first }, .prefix_length = prefix_length };
    }
};

/// The number of an address such as `2001:db8::1` (RFC 4291, section 2.2), without an IPv4 address in it. Null when the
/// text is no such address.
pub fn parse_ipv6(text: []const u8) ?u128 {
    var groups: [ipv6_groups]u16 = @splat(0);
    const gap = std.mem.find(u8, text, "::") orelse {
        const count = read_groups(text, &groups) orelse return null;
        return if (count == ipv6_groups) number_of(groups) else null;
    };
    const before = read_groups(text[0..gap], &groups) orelse return null;
    var last: [ipv6_groups]u16 = undefined;
    const after = read_groups(text[gap + 2 ..], &last) orelse return null;
    if (before + after >= ipv6_groups) return null;
    @memcpy(groups[ipv6_groups - after ..], last[0..after]);
    return number_of(groups);
}

/// Reads groups of one to four hexadecimal digits, and returns their count. Null when one of them is something else, or when
/// there are too many.
fn read_groups(text: []const u8, groups: *[ipv6_groups]u16) ?usize {
    if (text.len == 0) return 0;
    var parts = std.mem.splitScalar(u8, text, ':');
    var count: usize = 0;
    while (parts.next()) |part| : (count += 1) {
        if (count == ipv6_groups or part.len == 0 or part.len > 4) return null;
        if (!text_module.has_only(part, std.ascii.isHex, "")) return null;
        groups[count] = std.fmt.parseInt(u16, part, 16) catch return null;
    }
    return count;
}

fn number_of(groups: [ipv6_groups]u16) u128 {
    var number: u128 = 0;
    for (groups) |group| number = number << 16 | group;
    return number;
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
    }) |case| try expect_text(case[1], try CidrBlock.parse(case[0]));
}

test "other texts are no block" {
    const wrong = [_][]const u8{ "", "/", "10.0.0.0", "10.0.0.0/", "10.0.0/16", "10.0.0.0/33", "010.0.0.0/8", "10.0.0.0/08", "10.0.0.0/-1", " 10.0.0.0/8", "10.0.0.0/8 ", "10.0.0.0/8/8", "2001:db8::", "::/129", "::1::/128", "::ffff:10.0.0.0/112", "fe80::1%en0/128" };
    for (wrong) |text| try std.testing.expectError(error.InvalidBlock, CidrBlock.parse(text));
    for ([_][]const u8{ "10.0.0.1/16", "0.0.0.1/0", "10.0.0.1/31", "2001:db8::1/32", "::1/0" }) |text| try std.testing.expectError(error.HostBits, CidrBlock.parse(text));
}

test "a block contains itself and its parts" {
    const Case = struct { []const u8, []const u8, bool, bool };
    for ([_]Case{
        .{ "10.16.0.0/16", "10.16.0.0/16", true, true },
        .{ "10.16.0.0/16", "10.16.255.0/24", true, true },
        .{ "10.16.0.0/16", "10.0.0.0/8", false, true },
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
        const outer: CidrBlock = try .parse(case[0]);
        const inner: CidrBlock = try .parse(case[1]);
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
        const block: CidrBlock = try .parse(case[0]);
        try expect_text(case[1], block.address_at(block.last_index()));
    }
}

/// The lowest free place for a subnet, in a map with one element for each address of the block. Null when there is none.
fn find_place(taken: []const bool, size: usize) ?usize {
    var start: usize = 0;
    while (start < taken.len) : (start += size) {
        if (std.mem.findScalar(bool, taken[start..][0..size], true) == null) return start;
    }
    return null;
}

/// Takes the subnets, and compares each one with a search of all the places.
fn expect_lowest_places(block: CidrBlock, prefix_lengths: []const u8) !void {
    var space: FreeSpace = .init(block);
    var taken: [16]bool = @splat(false);
    for (prefix_lengths) |prefix_length| {
        const size = @as(usize, 1) << @intCast(32 - prefix_length);
        const free = std.mem.count(bool, &taken, &.{false});
        const subnet = space.take(prefix_length) orelse {
            try std.testing.expect(free < size);
            continue;
        };
        const start: usize = @intCast(subnet.first_address.number - block.first_address.number);
        try std.testing.expectEqual(find_place(&taken, size), start);
        @memset(taken[start..][0..size], true);
    }
}

test "each subnet gets the lowest free place, until too few addresses are free" {
    const lengths = [_]u8{ 28, 29, 30, 31, 32 };
    const block: CidrBlock = try .parse("192.0.2.16/28");
    // Every list of six prefix lengths.
    for (0..std.math.pow(usize, lengths.len, 6)) |number| {
        var rest = number;
        var chosen: [6]u8 = undefined;
        for (&chosen) |*length| {
            length.* = lengths[rest % lengths.len];
            rest /= lengths.len;
        }
        errdefer std.debug.print("prefix lengths: {any}\n", .{chosen});
        try expect_lowest_places(block, &chosen);
    }
}

test "the subnets of the largest blocks" {
    for ([_][]const u8{ "::/0", "0.0.0.0/0" }, [_][]const u8{ "8000::/1", "128.0.0.0/1" }) |text, second_half| {
        const block: CidrBlock = try .parse(text);
        var whole: FreeSpace = .init(block);
        try expect_text(text, whole.take(0).?);
        try std.testing.expectEqual(null, whole.take(block.first_address.family.address_bits()));
        var halves: FreeSpace = .init(block);
        _ = halves.take(1).?;
        try expect_text(second_half, halves.take(1).?);
        try std.testing.expectEqual(null, halves.take(1));
    }
}
