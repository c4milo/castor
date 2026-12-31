//! The checks that several resources of CoreWeave share.
const std = @import("std");
const alondra = @import("alondra");
const cidr = @import("../../builtin/cidr.zig");
const dique = @import("dique");
const resource_list = @import("../resource_list.zig");
const scope_module = @import("../scope.zig");
const ip_block = @import("ip_block.zig");

const Error = alondra.Error;
const Block = cidr.Block;
const Scope = scope_module.Scope;
const text_module = dique.text;

/// Refuses a record unless exactly one of its fields `names` has a value. A boolean has one when it is true.
pub fn check_exactly_one(scope: Scope, record: anytype, comptime names: []const []const u8) Error!void {
    var count: usize = 0;
    inline for (names) |name| {
        const value = @field(record, name);
        count += @intFromBool(if (@TypeOf(value) == bool) value else value != null);
    }
    if (count != 1) return scope.fail("it needs exactly one of " ++ comptime enumerate(names), .{});
}

/// `a, b or c`.
fn enumerate(comptime names: []const []const u8) []const u8 {
    var text: []const u8 = names[0];
    for (names[1..], 2..) |name, count| text = text ++ (if (count == names.len) " or " else ", ") ++ name;
    return text;
}

/// Refuses a list of texts or enum values, in a record or a parameter, with the same one twice.
pub fn refuse_repeated(scope: Scope, field: []const u8, items: anytype) Error!void {
    const format = if (@TypeOf(items) == []const []const u8) "{s}" else "{t}";
    for (items, 0..) |item, index| {
        for (items[0..index]) |earlier| {
            if (resource_list.is_equal(item, earlier, false)) return scope.refuse(field, "the list has " ++ format ++ " twice", .{item});
        }
    }
}

/// Refuses a list of records with the same text or enum value in `field` twice. A record without a value is no copy.
pub fn refuse_repeated_field(scope: Scope, list: []const u8, records: anytype, comptime field: []const u8) Error!void {
    const Field = @FieldType(std.meta.Child(@TypeOf(records)), field);
    const Value = if (@typeInfo(Field) == .optional) std.meta.Child(Field) else Field;
    const format = if (Value == []const u8) "\"{s}\"" else "{t}";
    for (records, 0..) |record, index| {
        const value = @as(?Value, @field(record, field)) orelse continue;
        for (records[0..index]) |earlier| {
            const other = @as(?Value, @field(earlier, field)) orelse continue;
            if (resource_list.is_equal(value, other, false)) return scope.at(.{ .list = list, .index = index }).refuse(field, "the list has " ++ format ++ " already", .{value});
        }
    }
}

pub fn is_one_of(text: []const u8, texts: []const []const u8) bool {
    for (texts) |other| {
        if (std.mem.eql(u8, text, other)) return true;
    }
    return false;
}

/// Refuses a list with more than `max` elements. `noun` is their name in the plural.
pub fn check_count(scope: Scope, field: []const u8, count: usize, max: usize, comptime noun: []const u8) Error!void {
    if (count > max) return scope.refuse(field, "{d} " ++ noun ++ " are more than {d}", .{ count, max });
}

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
    try refuse_repeated(scope, field, texts);
}

/// Checks a dict from a name to a text, such as the annotations of a Pod. A value can have several lines.
pub fn check_texts(scope: Scope, field: []const u8, texts: scope_module.Tags) Error!void {
    for (texts.entries) |entry| try check_text(scope, field, entry.key, entry.value);
}

/// Checks one key of the dict `field`, and its value.
pub fn check_text(scope: Scope, field: []const u8, key: []const u8, value: []const u8) Error!void {
    try check_key(scope, field, key);
    if (!std.unicode.utf8ValidateSlice(value)) return scope.refuse(field, "the value of {s} is not UTF-8", .{key});
}

pub fn check_key(scope: Scope, field: []const u8, key: []const u8) Error!void {
    if (key.len == 0) return scope.refuse(field, "a key is empty", .{});
    if (text_module.count_characters(key) == null) return scope.refuse(field, "a key has a control character, or is not UTF-8", .{});
}

test "the names in a message" {
    try std.testing.expectEqualStrings("a or b", comptime enumerate(&.{ "a", "b" }));
    try std.testing.expectEqualStrings("a, b or c", comptime enumerate(&.{ "a", "b", "c" }));
}
