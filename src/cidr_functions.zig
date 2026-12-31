//! The functions of the files that compute with blocks of IP addresses. They take and return texts, so that a result can go
//! into an argument such as `cidr_block` as it is.
const std = @import("std");
const alondra = @import("alondra");
const cidr_block = @import("cidr_block.zig");
const limits = @import("limits.zig");

const CidrBlock = cidr_block.CidrBlock;
const Error = alondra.Error;
const Evaluator = alondra.Evaluator;

/// The longest text of a block: 39 characters of an IPv6 address, a slash and 128.
const block_characters_max = 43;

pub const CidrDetails = struct {
    prefix_length: u8,
    first_address: []const u8,
    last_address: []const u8,
    /// An integer. It can need 129 bits, and the types of the host have 64 at most.
    address_count: alondra.Value,
};

/// Gives the files every function of this module.
pub fn define(evaluator: *Evaluator) Error!void {
    try evaluator.define_type(CidrDetails);
    // The functions need nothing but their arguments, and alondra asks for a context.
    try evaluator.define_function("cidr_subnets", evaluator, cidr_subnets);
    try evaluator.define_function("cidr_address", evaluator, cidr_address);
    try evaluator.define_function("cidr_contains", evaluator, cidr_contains);
    try evaluator.define_function("cidr_overlaps", evaluator, cidr_overlaps);
    try evaluator.define_function("cidr_details", evaluator, cidr_details);
}

const SubnetsArguments = struct { cidr_block: []const u8, prefix_lengths: []const i64 };

fn cidr_subnets(_: *Evaluator, evaluator: *Evaluator, arguments: SubnetsArguments) Error![]const []const u8 {
    const block = try parse_block(evaluator, "cidr_subnets", "cidr_block", arguments.cidr_block);
    const lengths = arguments.prefix_lengths;
    if (lengths.len > limits.list_elements_max) return evaluator.fail("cidr_subnets: for parameter prefix_lengths: {d} prefix lengths are more than {d}", .{ lengths.len, limits.list_elements_max });
    const address_bits = block.first_address.family.address_bits();
    const subnets = try evaluator.heap.allocate_array([]const u8, lengths.len);
    var space: cidr_block.FreeSpace = .init(block);
    for (subnets, lengths, 0..) |*subnet, length, index| {
        if (length < block.prefix_length or length > address_bits) return evaluator.fail("cidr_subnets: for parameter prefix_lengths[{d}]: {d} is not between {d}, the prefix length of {f}, and {d}", .{ index, length, block.prefix_length, block, address_bits });
        const taken = space.take(@intCast(length)) orelse return evaluator.fail("cidr_subnets: for parameter prefix_lengths[{d}]: {f} has no space left for a /{d}", .{ index, block, length });
        subnet.* = try text_of(evaluator, taken);
    }
    return subnets;
}

const AddressArguments = struct { cidr_block: []const u8, index: i64 };

fn cidr_address(_: *Evaluator, evaluator: *Evaluator, arguments: AddressArguments) Error![]const u8 {
    const block = try parse_block(evaluator, "cidr_address", "cidr_block", arguments.cidr_block);
    if (arguments.index < 0 or arguments.index > block.last_index()) return evaluator.fail("cidr_address: for parameter index: {d} is not between 0 and {d}, the index of the last address of {f}", .{ arguments.index, block.last_index(), block });
    return text_of(evaluator, block.address_at(@intCast(arguments.index)));
}

const ContainsArguments = struct { outer: []const u8, inner: []const u8 };

fn cidr_contains(_: *Evaluator, evaluator: *Evaluator, arguments: ContainsArguments) Error!bool {
    const outer = try parse_block(evaluator, "cidr_contains", "outer", arguments.outer);
    return outer.contains(try parse_block(evaluator, "cidr_contains", "inner", arguments.inner));
}

const OverlapsArguments = struct { first: []const u8, second: []const u8 };

fn cidr_overlaps(_: *Evaluator, evaluator: *Evaluator, arguments: OverlapsArguments) Error!bool {
    const first = try parse_block(evaluator, "cidr_overlaps", "first", arguments.first);
    return first.overlaps(try parse_block(evaluator, "cidr_overlaps", "second", arguments.second));
}

const DetailsArguments = struct { cidr_block: []const u8 };

fn cidr_details(_: *Evaluator, evaluator: *Evaluator, arguments: DetailsArguments) Error!CidrDetails {
    const block = try parse_block(evaluator, "cidr_details", "cidr_block", arguments.cidr_block);
    return .{
        .prefix_length = block.prefix_length,
        .first_address = try text_of(evaluator, block.first_address),
        .last_address = try text_of(evaluator, block.address_at(block.last_index())),
        .address_count = try count_addresses(evaluator, block),
    };
}

fn count_addresses(evaluator: *Evaluator, block: CidrBlock) Error!alondra.Value {
    const count = @as(u129, block.last_index()) + 1;
    var limbs: [std.math.big.int.calcTwosCompLimbCount(129)]std.math.big.Limb = undefined;
    return alondra.integer.from_const(evaluator, std.math.big.int.Mutable.init(&limbs, count).toConst());
}

fn parse_block(evaluator: *Evaluator, comptime function: []const u8, comptime parameter: []const u8, text: []const u8) Error!CidrBlock {
    const place = function ++ ": for parameter " ++ parameter ++ ": ";
    return CidrBlock.parse(text) catch |err| switch (err) {
        error.InvalidBlock => evaluator.fail(place ++ "\"{s}\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32", .{text}),
        error.HostBits => evaluator.fail(place ++ "{s} does not start at the first address of its block", .{text}),
    };
}

/// The text of an address or a block, in the memory of the files.
fn text_of(evaluator: *Evaluator, value: anytype) Error![]const u8 {
    var buffer: [block_characters_max]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{f}", .{value}) catch unreachable;
    return (try evaluator.intern(text)).text();
}
