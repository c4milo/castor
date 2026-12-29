//! What the check of a resource needs: the resources before it, and a way to fail with the words that alondra uses.
const std = @import("std");
const alondra = @import("alondra");
const ipv4_block = @import("ipv4_block.zig");
const limits = @import("../limits.zig");
const resource_list = @import("resource_list.zig");
const text_module = @import("text.zig");

const Error = alondra.Error;
const Ipv4Block = ipv4_block.Ipv4Block;

/// What tells the resources of one type apart, for castor and at AWS.
pub const Key = struct {
    fields: []const []const u8,
    /// Whether `Web` and `web` are the same name.
    ignores_case: bool = false,
    /// Whether two accounts or two regions cannot have the same one either.
    is_global: bool = false,
};

pub const Tags = alondra.Dict([]const u8, []const u8);
pub const no_tags: Tags = .{ .entries = &.{} };

/// The starts of the keys that a file cannot give a tag. AWS keeps the first for itself, and castor the second.
const reserved_tag_prefixes = [_][]const u8{ "aws:", "castor:" };

/// What every service of AWS allows in a tag, besides letters, digits and spaces. Some services, such as EC2, allow more.
const tag_characters = "_.:/=+-@";

pub const Scope = struct {
    evaluator: *alondra.Evaluator,
    resources: *const resource_list.ResourceList,
    /// The function that the file called.
    function: []const u8,
    /// The element of a list that the check looks at, if any.
    element: ?Element = null,

    pub const Element = struct {
        list: []const u8,
        /// The key of the list, when a parameter is a dict of lists.
        key: ?[]const u8 = null,
        index: usize,

        pub fn format(element: Element, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            try writer.writeAll(element.list);
            if (element.key) |key| try writer.print(".{s}", .{key});
            try writer.print("[{d}]", .{element.index});
        }
    };

    /// The scope for the check of one element.
    pub fn at(scope: Scope, element: Element) Scope {
        var inner = scope;
        inner.element = element;
        return inner;
    }

    /// Fails because of the whole call, or of the whole element.
    pub fn fail(scope: Scope, comptime format: []const u8, arguments: anytype) Error {
        const element = scope.element orelse return scope.evaluator.fail("{s}: " ++ format, .{scope.function} ++ arguments);
        return scope.evaluator.fail("{s}: for parameter {f}: " ++ format, .{ scope.function, element } ++ arguments);
    }

    /// Fails because of one parameter, or of one field of the element. Null means the element itself.
    pub fn refuse(scope: Scope, parameter: ?[]const u8, comptime format: []const u8, arguments: anytype) Error {
        const name = parameter orelse return scope.fail(format, arguments);
        const element = scope.element orelse return scope.evaluator.fail("{s}: for parameter {s}: " ++ format, .{ scope.function, name } ++ arguments);
        return scope.evaluator.fail("{s}: for parameter {f}.{s}: " ++ format, .{ scope.function, element, name } ++ arguments);
    }

    /// Checks a name that becomes a tag, because AWS has no name for the resource.
    pub fn check_tag_name(scope: Scope, name: []const u8) Error!void {
        try scope.check_text("name", name, limits.tag_value_characters_max);
    }

    pub fn check_tags(scope: Scope, tags: Tags) Error!void {
        if (tags.entries.len > limits.tags_max) return scope.refuse("tags", "{d} tags are more than {d}", .{ tags.entries.len, limits.tags_max });
        for (tags.entries) |tag| {
            try scope.check_text("tags", tag.key, limits.tag_key_characters_max);
            const characters = text_module.count_characters(tag.value) orelse return scope.refuse("tags", "the value of {s} has a control character, or is not UTF-8", .{tag.key});
            if (characters > limits.tag_value_characters_max) return scope.refuse("tags", "the value of {s} has {d} characters, and the limit is {d}", .{ tag.key, characters, limits.tag_value_characters_max });
            for ([_][]const u8{ tag.key, tag.value }) |text| {
                if (!has_tag_characters(text)) return scope.refuse("tags", "\"{s}\" can have only letters, digits, spaces and these characters: {s}", .{ text, tag_characters });
            }
            if (is_reserved(tag.key)) return scope.refuse("tags", "castor or AWS sets the tag {s}", .{tag.key});
        }
    }

    /// Refuses a text that is empty, too long, not UTF-8, or that has a control character.
    pub fn check_text(scope: Scope, parameter: ?[]const u8, text: []const u8, characters_max: usize) Error!void {
        if (text.len == 0) return scope.refuse(parameter, "the text is empty", .{});
        const characters = text_module.count_characters(text) orelse return scope.refuse(parameter, "the text has a control character, or is not UTF-8", .{});
        if (characters > characters_max) return scope.refuse(parameter, "the text has {d} characters, and the limit is {d}", .{ characters, characters_max });
    }

    pub fn check_range(scope: Scope, parameter: []const u8, number: u32, range: limits.Range) Error!void {
        if (number < range.min or number > range.max) return scope.refuse(parameter, "{d} is not between {d} and {d}", .{ number, range.min, range.max });
    }

    /// Refuses a text that `check_text` refuses, or with a character that is not a letter, a digit, or in `others`.
    pub fn check_name(scope: Scope, parameter: []const u8, text: []const u8, characters_max: usize, others: []const u8) Error!void {
        try scope.check_text(parameter, text, characters_max);
        if (text_module.has_only(text, std.ascii.isAlphanumeric, others)) return;
        return scope.refuse(parameter, "\"{s}\" can have only ASCII letters, digits and these characters: {s}", .{ text, others });
    }

    pub fn check_block(scope: Scope, parameter: []const u8, text: []const u8) Error!Ipv4Block {
        return Ipv4Block.parse(text) catch |err| switch (err) {
            error.InvalidBlock => scope.refuse(parameter, "\"{s}\" is not an IPv4 CIDR block such as 10.0.0.0/16", .{text}),
            error.HostBits => scope.refuse(parameter, "{s} does not start at the first address of its block", .{text}),
        };
    }

    /// Checks the addresses of a VPC or of a subnet.
    pub fn check_network_block(scope: Scope, parameter: []const u8, text: []const u8) Error!Ipv4Block {
        const block = try scope.check_block(parameter, text);
        if (block.prefix_length >= limits.network_prefix_length_min and block.prefix_length <= limits.network_prefix_length_max) return block;
        return scope.refuse(parameter, "{s} is not between /{d} and /{d}", .{ text, limits.network_prefix_length_min, limits.network_prefix_length_max });
    }

    /// Refuses a resource in another account or region than `declared`.
    pub fn check_same_location(scope: Scope, declared: anytype, parameter: ?[]const u8, other: anytype) Error!void {
        const resource = scope.resources.get(other);
        const location = scope.resources.location_of(declared);
        if (std.meta.eql(location, scope.resources.location_of(resource))) return;
        if (location.region == null) return scope.refuse(parameter, "{s} is in another account", .{resource.name});
        return scope.refuse(parameter, "{s} is in another account or region", .{resource.name});
    }

    /// Refuses a resource in another VPC than `declared`.
    pub fn check_same_vpc(scope: Scope, declared: anytype, parameter: ?[]const u8, handle: anytype) Error!void {
        const other = scope.resources.get(handle);
        const vpc = scope.resources.vpc_of(declared);
        const other_vpc = scope.resources.vpc_of(other);
        if (other_vpc.index == vpc.index) return;
        return scope.refuse(parameter, "{s} is in the VPC {s}, and not in {s}", .{ other.name, scope.resources.get(other_vpc).name, scope.resources.get(vpc).name });
    }

    /// Refuses a list with a resource in another VPC than `declared`, or with the same resource twice.
    pub fn check_list_in_vpc(scope: Scope, declared: anytype, list: []const u8, handles: anytype) Error!void {
        for (handles, 0..) |handle, index| try scope.at(.{ .list = list, .index = index }).check_same_vpc(declared, null, handle);
        try scope.check_unique(list, handles);
    }

    /// Refuses a list with the same resource or the same text twice.
    pub fn check_unique(scope: Scope, list: []const u8, items: anytype) Error!void {
        for (items, 0..) |item, index| {
            for (items[0..index]) |earlier| {
                if (resource_list.is_equal(item, earlier, false)) return scope.at(.{ .list = list, .index = index }).fail("the list has it already", .{});
            }
        }
    }

    /// Refuses a zone of another region, such as `us-east-1a` in `eu-west-1`.
    pub fn check_zone(scope: Scope, declared: anytype, zone: []const u8) Error!void {
        const region = scope.resources.get(scope.resources.location_of(declared).region.?);
        if (std.mem.cutPrefix(u8, zone, region.name)) |rest| {
            if (is_zone_suffix(rest)) return;
        }
        return scope.refuse("availability_zone", "\"{s}\" is not a zone of {s}, such as {s}a", .{ zone, region.name, region.name });
    }
};

/// Whether the text is what a zone adds to the name of its region: a letter, or for a local zone or a Wavelength zone a
/// text such as `-bos-1a` or `-wl1-bos-wlz-1`.
fn is_zone_suffix(text: []const u8) bool {
    if (text.len == 1) return std.ascii.isLower(text[0]);
    const parts = std.mem.cutPrefix(u8, text, "-") orelse return false;
    const place, const number = std.mem.cutScalarLast(u8, parts, '-') orelse return false;
    var words = std.mem.splitScalar(u8, place, '-');
    while (words.next()) |word| {
        if (word.len == 0 or !text_module.has_only(word, text_module.is_lower_or_digit, "")) return false;
    }
    if (number.len == 0 or !std.ascii.isDigit(number[0])) return false;
    const digits = if (std.ascii.isLower(number[number.len - 1])) number[0 .. number.len - 1] else number;
    return text_module.has_only(digits, std.ascii.isDigit, "");
}

/// Takes each byte outside ASCII for a part of a letter.
fn has_tag_characters(text: []const u8) bool {
    return text_module.has_only(text, is_tag_byte, tag_characters);
}

fn is_tag_byte(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == ' ' or !std.ascii.isAscii(byte);
}

fn is_reserved(key: []const u8) bool {
    if (std.mem.eql(u8, key, "Name")) return true;
    for (reserved_tag_prefixes) |prefix| {
        if (std.ascii.startsWithIgnoreCase(key, prefix)) return true;
    }
    return false;
}

test "a zone adds a letter, or a place and a number, to its region" {
    for ([_][]const u8{ "a", "-bos-1a", "-wl1-bos-wlz-1", "-cmn-wlz-1a" }) |text| try std.testing.expect(is_zone_suffix(text));
    for ([_][]const u8{ "", "1", "ab", "-", "--", "-a", "-1a", "-bos-a", "-bos-", "-bos-1ab", "--1a", "-BOS-1a" }) |text| try std.testing.expect(!is_zone_suffix(text));
}
