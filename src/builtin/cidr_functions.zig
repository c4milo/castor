//! The functions of the files that compute with blocks of IP addresses. They take and return texts, so that a result can go
//! into an argument such as `cidr_block` as it is.
const std = @import("std");
const alondra = @import("alondra");
const cidr = @import("cidr.zig");
const limits = @import("../limits.zig");

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;

/// The longest text of a block: 39 characters of an IPv6 address, a slash and 128.
const block_characters_max = 43;

/// Two blocks that have an address in common, as the file wrote them. The first one is earlier in the list.
const Pair = []const []const u8;

pub fn define(evaluator: *Evaluator) Error!void {
    // The functions need nothing but their arguments, and alondra asks for a context.
    try evaluator.define_function("cidr_subnet", evaluator, cidr_subnet);
    try evaluator.define_function("cidr_address", evaluator, cidr_address);
    try evaluator.define_function("cidr_contains", evaluator, cidr_contains);
    try evaluator.define_function("cidr_overlaps", evaluator, cidr_overlaps);
}

const SubnetArguments = struct { cidr_block: []const u8, prefix_length: i64, index: i64 };

fn cidr_subnet(_: *Evaluator, evaluator: *Evaluator, arguments: SubnetArguments) Error![]const u8 {
    const block = try parse_block(evaluator, "cidr_subnet", &.{.{ .name = "cidr_block" }}, arguments.cidr_block);
    const address_bits = block.first_address.family.address_bits();
    if (arguments.prefix_length < block.prefix_length or arguments.prefix_length > address_bits) return evaluator.fail_argument("cidr_subnet", &.{.{ .name = "prefix_length" }}, "{d} is not between {d}, the prefix length of {f}, and {d}", .{ arguments.prefix_length, block.prefix_length, block, address_bits });
    const prefix_length: u8 = @intCast(arguments.prefix_length);
    const last_index = block.last_subnet_index(prefix_length);
    if (arguments.index < 0 or arguments.index > last_index) return evaluator.fail_argument("cidr_subnet", &.{.{ .name = "index" }}, "{d} is not between 0 and {d}, the index of the last /{d} of {f}", .{ arguments.index, last_index, prefix_length, block });
    return text_of(evaluator, block.subnet_at(prefix_length, @intCast(arguments.index)));
}

const AddressArguments = struct { cidr_block: []const u8, index: i64 };

fn cidr_address(_: *Evaluator, evaluator: *Evaluator, arguments: AddressArguments) Error![]const u8 {
    const block = try parse_block(evaluator, "cidr_address", &.{.{ .name = "cidr_block" }}, arguments.cidr_block);
    if (arguments.index < 0 or arguments.index > block.last_index()) return evaluator.fail_argument("cidr_address", &.{.{ .name = "index" }}, "{d} is not between 0 and {d}, the index of the last address of {f}", .{ arguments.index, block.last_index(), block });
    return text_of(evaluator, block.address_at(@intCast(arguments.index)));
}

const ContainsArguments = struct { outer: []const u8, inner: []const u8 };

fn cidr_contains(_: *Evaluator, evaluator: *Evaluator, arguments: ContainsArguments) Error!bool {
    const outer = try parse_block(evaluator, "cidr_contains", &.{.{ .name = "outer" }}, arguments.outer);
    return outer.contains(try parse_block(evaluator, "cidr_contains", &.{.{ .name = "inner" }}, arguments.inner));
}

const OverlapsArguments = struct { cidr_blocks: []const []const u8 };

fn cidr_overlaps(_: *Evaluator, evaluator: *Evaluator, arguments: OverlapsArguments) Error![]const Pair {
    const texts = arguments.cidr_blocks;
    if (texts.len > limits.list_elements_max) return evaluator.fail_argument("cidr_overlaps", &.{.{ .name = "cidr_blocks" }}, "{d} blocks are more than {d}", .{ texts.len, limits.list_elements_max });
    var memory: [limits.list_elements_max]cidr.Block = undefined;
    const blocks = memory[0..texts.len];
    for (blocks, texts, 0..) |*block, text, index| block.* = try parse_block(evaluator, "cidr_overlaps", &.{ .{ .name = "cidr_blocks" }, .{ .index = index } }, text);
    const pairs = try evaluator.heap.allocate_array(Pair, count_overlaps(blocks));
    var next: usize = 0;
    for (blocks, 0..) |second, index| {
        for (blocks[0..index], 0..) |first, first_index| {
            if (!first.overlaps(second)) continue;
            const pair = try evaluator.heap.allocate_array([]const u8, 2);
            pair[0] = texts[first_index];
            pair[1] = texts[index];
            pairs[next] = pair;
            next += 1;
        }
    }
    return pairs;
}

fn count_overlaps(blocks: []const cidr.Block) usize {
    var count: usize = 0;
    for (blocks, 0..) |second, index| {
        for (blocks[0..index]) |first| count += @intFromBool(first.overlaps(second));
    }
    return count;
}

/// Reads a block, or fails with the function and the path to its argument.
fn parse_block(evaluator: *Evaluator, function: []const u8, path: []const alondra.PathStep, text: []const u8) Error!cidr.Block {
    return cidr.Block.parse(text) catch |err| switch (err) {
        error.InvalidBlock => evaluator.fail_argument(function, path, "\"{s}\" is not a CIDR block such as 10.0.0.0/16 or 2001:db8::/32", .{text}),
        error.HostBits => evaluator.fail_argument(function, path, "{s} does not start at the first address of its block", .{text}),
    };
}

/// The text of an address or a block, in the memory of the files.
fn text_of(evaluator: *Evaluator, value: anytype) Error![]const u8 {
    var buffer: [block_characters_max]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{f}", .{value}) catch unreachable;
    return (try evaluator.intern(text)).text();
}
