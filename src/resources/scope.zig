//! What the check of a resource needs: the resources before it, and a way to fail with the words that alondra uses.
const cidr = @import("../builtin/cidr.zig");
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const dique = @import("dique");
const ipv4_block = @import("ipv4_block.zig");
const limits = @import("../limits.zig");
const MaskableText = @import("../builtin/mask.zig").MaskableText;
const Mistake = @import("../mistake.zig").Mistake;
const resource_list = @import("resource_list.zig");

const Ipv4Block = ipv4_block.Ipv4Block;
const text_module = dique.text;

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

/// The rule for the name of a resource that AWS has no name for. The name becomes a tag.
pub const tag_name_rule: dique.Rule = .{ .text = .{ .characters_max = limits.tag_value_characters_max } };

/// The tag that the console of AWS shows as the name of a resource.
pub const name_tag = "Name";
/// The tag by which castor finds a resource again. It holds the name of the resource in the files.
pub const castor_name_tag = "castor:name";

/// The starts of the keys that a file cannot give a tag. AWS keeps the first for itself, and castor the second.
const reserved_tag_prefixes = [_][]const u8{ "aws:", "castor:" };

/// What every service of AWS allows in a tag, besides letters, digits and spaces. Some services, such as EC2, allow more.
const tag_characters = "_.:/=+-@";

/// How many of these optional fields have a value.
pub fn count_given(declared: anytype, comptime fields: anytype) usize {
    var count: usize = 0;
    inline for (fields) |field| count += @intFromBool(@field(declared, field) != null);
    return count;
}

pub const Scope = struct {
    evaluator: *alondra.Evaluator,
    resources: *const resource_list.ResourceList,
    /// Keeps the parts of a mistake. A check can give it a headline, a note and a help before it fails.
    mistake: *Mistake,
    /// The function that the file called.
    function: []const u8,
    /// The element of a list or a dict, or the record in a parameter, that the check looks at, if any.
    element: ?Element = null,

    // The declarations that dique needs.
    pub const Error = alondra.Error;
    pub const list_elements_max = limits.list_elements_max;

    pub const Element = struct {
        /// The element that has this one inside, if any. `at` sets it.
        parent: ?*const Element = null,
        /// The parameter, or the field of the outer element, that has the list or the record.
        list: []const u8,
        /// The key of the list or of the record, when the parameter is a dict of them.
        key: ?[]const u8 = null,
        /// Null for the one record of a parameter.
        index: ?usize = null,

        pub fn format(element: Element, writer: *std.Io.Writer) std.Io.Writer.Error!void {
            if (element.parent) |parent| try writer.print("{f}.", .{parent.*});
            try writer.writeAll(element.list);
            if (element.key) |key| try writer.print(".{s}", .{key});
            if (element.index) |index| try writer.print("[{d}]", .{index});
        }

        /// Adds the way to this element, from the outermost one.
        pub fn add_steps(element: Element, mistake: *Mistake) void {
            if (element.parent) |parent| parent.add_steps(mistake);
            mistake.add_step(.{ .argument = element.list });
            if (element.key) |key| mistake.add_step(.{ .key = key });
            if (element.index) |index| mistake.add_step(.{ .index = index });
        }
    };

    /// The scope for the check of one element. It points to `scope`, which must stay valid as long.
    pub fn at(scope: *const Scope, element: Element) Scope {
        var inner = scope.*;
        inner.element = element;
        inner.element.?.parent = if (scope.element) |*outer| outer else null;
        return inner;
    }

    /// Fails because of the whole call, or of the whole element.
    pub fn fail(scope: Scope, comptime format: []const u8, arguments: anytype) Error {
        scope.keep_mistake(null, format, arguments);
        const element = scope.element orelse return scope.evaluator.fail("{s}: " ++ format, .{scope.function} ++ arguments);
        return scope.evaluator.fail("{s}: for parameter {f}: " ++ format, .{ scope.function, element } ++ arguments);
    }

    /// Fails because of one parameter, or of one field of the element. Null means the element itself.
    pub fn refuse(scope: Scope, parameter: ?[]const u8, comptime format: []const u8, arguments: anytype) Error {
        const name = parameter orelse return scope.fail(format, arguments);
        scope.keep_mistake(name, format, arguments);
        const element = scope.element orelse return scope.evaluator.fail("{s}: for parameter {s}: " ++ format, .{ scope.function, name } ++ arguments);
        return scope.evaluator.fail("{s}: for parameter {f}.{s}: " ++ format, .{ scope.function, element, name } ++ arguments);
    }

    /// The name of the region of a resource. It is only for a type that has a region.
    pub fn region_name_of(scope: Scope, declared: anytype) []const u8 {
        return scope.resources.get(scope.resources.location_of(declared).region.?).name;
    }

    /// Fails as `refuse` does. The headline says it in one sentence that names the parameter.
    pub fn refuse_with_headline(scope: Scope, parameter: []const u8, headline: []const u8, comptime format: []const u8, arguments: anytype) Error {
        scope.mistake.headline.print("{s}", .{headline});
        return scope.refuse(parameter, format, arguments);
    }

    /// Fails as `fail` does. The help says how to repair the mistake.
    pub fn fail_with_help(scope: Scope, help: []const u8, comptime format: []const u8, arguments: anytype) Error {
        scope.mistake.help.print("{s}", .{help});
        return scope.fail(format, arguments);
    }

    /// Fails because an earlier element of the list is equal to this one.
    pub fn fail_as_repeated(scope: Scope) Error {
        scope.mistake.headline.print("The list has this value twice", .{});
        return scope.fail("the list has it already", .{});
    }

    /// The real text of a parameter that takes a string or the result of `mask`. Null as `parameter` means the element
    /// itself. A message must not have the text in it.
    pub fn check_maskable(scope: Scope, parameter: ?[]const u8, value: MaskableText) Error![]const u8 {
        const text = scope.resources.masked_texts.text_of(value);
        // `str` and `repr` write this for a masked value, and the provider would get it in place of the real text.
        if (std.mem.find(u8, text, "<Masked>") == null) return text;
        scope.mistake.help.print("Make the whole text first, and then mask it, as in mask(\"TOKEN=\" + token)", .{});
        return scope.refuse(parameter, "the text has <Masked> in place of a masked value", .{});
    }

    fn keep_mistake(scope: Scope, parameter: ?[]const u8, comptime format: []const u8, arguments: anytype) void {
        var path_len: usize = 0;
        if (scope.element) |element| {
            element.add_steps(scope.mistake);
            path_len = std.fmt.count("{f}", .{element});
        }
        if (parameter) |name| {
            // A check can name a field of a record too, as in `redirect_config.port`.
            var fields = std.mem.splitScalar(u8, name, '.');
            while (fields.next()) |field| scope.mistake.add_step(.{ .argument = field });
            path_len += @intFromBool(path_len > 0) + name.len;
        }
        scope.mistake.keep_reason(scope.function, path_len, format, arguments);
    }

    pub fn check_tags(scope: Scope, tags: Tags) Error!void {
        if (tags.entries.len > limits.tags_max) return scope.refuse("tags", "{d} tags are more than {d}", .{ tags.entries.len, limits.tags_max });
        for (tags.entries) |tag| {
            try scope.check_tag_text("tags", tag);
            for ([_][]const u8{ tag.key, tag.value }) |text| {
                if (!has_tag_characters(text)) return scope.refuse("tags", "\"{s}\" can have only letters, digits, spaces and these characters: {s}", .{ text, tag_characters });
            }
            if (is_reserved_tag(tag.key)) return scope.refuse("tags", "castor or AWS sets the tag {s}", .{tag.key});
        }
    }

    /// Checks the length of the key and of the value, and refuses control characters.
    pub fn check_tag_text(scope: Scope, parameter: []const u8, tag: anytype) Error!void {
        try dique.check_text(scope, parameter, tag.key, limits.tag_key_characters_max);
        const characters = text_module.count_characters(tag.value) orelse return scope.refuse(parameter, "the value of {s} has a control character, or is not UTF-8", .{tag.key});
        if (characters > limits.tag_value_characters_max) return scope.refuse(parameter, "the value of {s} has {d} characters, and the limit is {d}", .{ tag.key, characters, limits.tag_value_characters_max });
    }

    /// IAM keeps `aws:` for itself in the values too.
    pub fn check_iam_tag_values(scope: Scope, tags: Tags) Error!void {
        for (tags.entries) |tag| {
            if (std.ascii.startsWithIgnoreCase(tag.value, "aws:")) return scope.refuse("tags", "the value of {s} starts with aws:, which AWS keeps for itself", .{tag.key});
        }
    }

    pub fn check_block(scope: Scope, parameter: []const u8, text: []const u8) Error!Ipv4Block {
        return Ipv4Block.parse(text) catch |err| switch (err) {
            error.InvalidBlock => scope.refuse(parameter, "\"{s}\" is not an IPv4 CIDR block such as 10.0.0.0/16", .{text}),
            error.HostBits => scope.refuse(parameter, "{s} does not start at the first address of its block", .{text}),
        };
    }

    pub fn check_ipv6_block(scope: Scope, parameter: []const u8, text: []const u8) Error!cidr.Block {
        return cidr.Block.parse_ipv6(text) catch |err| switch (err) {
            error.InvalidBlock => scope.refuse(parameter, "\"{s}\" is not an IPv6 CIDR block such as 2001:db8::/32", .{text}),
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
        const subject: Subject = .{ .scope = scope, .parameter = parameter };
        scope.mistake.headline.print("{f} is in another account{s}", .{ subject, if (location.region == null) "" else " or region" });
        if (location.region == null) return scope.refuse(parameter, "{s} is in another account", .{resource.name});
        return scope.refuse(parameter, "{s} is in another account or region", .{resource.name});
    }

    /// Refuses a resource in another VPC than `declared`.
    pub fn check_same_vpc(scope: Scope, declared: anytype, parameter: ?[]const u8, handle: anytype) Error!void {
        const other = scope.resources.get(handle);
        const vpc = scope.resources.vpc_of(declared);
        const other_vpc = scope.resources.vpc_of(other);
        if (other_vpc.index == vpc.index) return;
        const subject: Subject = .{ .scope = scope, .parameter = parameter };
        const name = scope.resources.get(vpc).name;
        const other_name = scope.resources.get(other_vpc).name;
        if (std.mem.eql(u8, name, other_name)) {
            scope.mistake.headline.print("{f} is in another VPC with the name {s}", .{ subject, name });
        } else scope.mistake.headline.print("{f} is in the VPC {s}, and not in {s}", .{ subject, other_name, name });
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
                if (resource_list.is_equal(item, earlier, false)) return scope.at(.{ .list = list, .index = index }).fail_as_repeated();
            }
        }
    }

    /// Refuses a zone of another region, such as `us-east-1a` in `eu-west-1`, and one past the last zone in the
    /// table of regions, such as `us-east-1z`.
    pub fn check_zone(scope: Scope, declared: anytype, zone: []const u8) Error!void {
        const region = scope.region_name_of(declared);
        if (std.mem.cutPrefix(u8, zone, region)) |rest| {
            if (is_zone_suffix(aws_region.find(region).?, rest)) return;
        }
        return scope.refuse("availability_zone", "\"{s}\" is not a zone of {s} that castor knows, such as {s}a", .{ zone, region, region });
    }
};

/// The parameter or the element that a headline is about. The name of its resource says less, because two resources of
/// different types can have the same name.
const Subject = struct {
    scope: Scope,
    parameter: ?[]const u8,

    pub fn format(subject: Subject, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (subject.parameter) |name| return writer.writeAll(name);
        var element = subject.scope.element orelse return writer.writeAll(subject.scope.function);
        element.parent = null;
        try element.format(writer);
    }
};

/// Whether the text is an ID of EC2: a prefix such as `ami-`, and then 17 hexadecimal digits, or 8 in the older IDs.
pub fn is_id(text: []const u8, prefix: []const u8) bool {
    const digits = std.mem.cutPrefix(u8, text, prefix) orelse return false;
    return (digits.len == 17 or digits.len == 8) and text_module.has_only(digits, std.ascii.isDigit, "abcdef");
}

/// Whether the text is what a zone adds to the name of its region: a letter, or for a local zone or a Wavelength zone a
/// text such as `-bos-1a` or `-wl1-bos-wlz-1`.
fn is_zone_suffix(region: aws_region.Region, text: []const u8) bool {
    if (text.len == 1) return region.has_zone(text[0]);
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

/// Whether castor or AWS sets the tag with this key.
pub fn is_reserved_tag(key: []const u8) bool {
    if (std.mem.eql(u8, key, name_tag)) return true;
    for (reserved_tag_prefixes) |prefix| {
        if (std.ascii.startsWithIgnoreCase(key, prefix)) return true;
    }
    return false;
}

test "a zone adds a letter, or a place and a number, to its region" {
    for ([_][]const u8{ "a", "-bos-1a", "-wl1-bos-wlz-1", "-cmn-wlz-1a" }) |text| try std.testing.expect(is_zone_suffix(aws_region.find("us-east-1").?, text));
    for ([_][]const u8{ "", "1", "ab", "-", "--", "-a", "-1a", "-bos-a", "-bos-", "-bos-1ab", "--1a", "-BOS-1a" }) |text| try std.testing.expect(!is_zone_suffix(aws_region.find("us-east-1").?, text));
}
