//! The checks that several resources of AWS share, and the tags that castor sets.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const cidr = @import("../../builtin/cidr.zig");
const data_source = @import("data_source.zig");
const database = @import("database.zig");
const dique = @import("dique");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Ipv4Block = ipv4_block.Ipv4Block;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

/// The rule for the name of a resource that AWS has no name for. The name becomes a tag.
pub const tag_name_rule: dique.Rule = .{ .text = .{ .characters_max = limits.tag_value_characters_max, .other_characters = tag_characters, .allows_spaces_and_unicode = true } };

/// What AWS allows in the name of a role, a policy and an instance profile, besides ASCII letters and digits.
pub const iam_name_characters = "_+=,.@-";

/// The tags by which castor finds a resource again. They hold the name of the project and the name of the resource in the files.
/// A name that AWS keeps itself can have characters that no tag has, and then there is no tag for it. castor never sets `Name`,
/// the tag that the console of AWS shows as the name. A file can give it like any other tag.
pub const castor_project_tag = "castor:project";
pub const castor_name_tag = "castor:name";

/// The tag that says which file declares the resource. source_path.zig has the form of its value.
pub const castor_source_tag = "castor:source";

/// The starts of the keys that a file cannot give a tag. AWS keeps the first for itself, and castor the second.
const reserved_tag_prefixes = [_][]const u8{ "aws:", "castor:" };

/// What every service of AWS allows in a tag, besides letters, digits and spaces. Some services, such as EC2, allow more.
const tag_characters = "_.:/=+-@";

pub fn check_tags(scope: Scope, tags: Tags) Error!void {
    if (tags.entries.len > limits.tags_max) return scope.refuse("tags", "{d} tags are more than {d}. AWS allows 50, and castor keeps {d}", .{ tags.entries.len, limits.tags_max, 50 - limits.tags_max });
    for (tags.entries) |tag| {
        try check_tag_text(scope, "tags", tag);
        for ([_][]const u8{ tag.key, tag.value }) |text| {
            try dique.check_unicode_characters(scope, "tags", text, tag_characters);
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
    const block = try check_block(scope, parameter, text);
    if (block.prefix_length >= limits.network_prefix_length_min and block.prefix_length <= limits.network_prefix_length_max) return block;
    return scope.refuse(parameter, "{s} is not between /{d} and /{d}", .{ text, limits.network_prefix_length_min, limits.network_prefix_length_max });
}

/// Refuses a resource in another account or region than `declared`.
pub fn check_same_location(scope: Scope, declared: anytype, parameter: ?[]const u8, other: anytype) Error!void {
    const resource = scope.resources.get(other);
    const place = location.of(scope.resources, declared);
    if (std.meta.eql(place, location.of(scope.resources, resource))) return;
    const subject: Subject = .{ .scope = scope, .parameter = parameter };
    scope.mistake.headline.print("{f} is in another account{s}", .{ subject, if (place.region == null) "" else " or region" });
    if (place.region == null) return scope.refuse(parameter, "{s} is in another account", .{resource.name});
    return scope.refuse(parameter, "{s} is in another account or region", .{resource.name});
}

/// Refuses a list with a resource in another account or region than `declared`.
pub fn check_list_in_location(scope: Scope, declared: anytype, list: []const u8, handles: anytype) Error!void {
    for (handles, 0..) |handle, index| try check_same_location(scope.at(.{ .list = list, .index = index }), declared, null, handle);
}

/// Refuses a resource in another VPC than `declared`.
pub fn check_same_vpc(scope: Scope, declared: anytype, parameter: ?[]const u8, handle: anytype) Error!void {
    const other = scope.resources.get(handle);
    const vpc = network.vpc_of(scope.resources, declared);
    const other_vpc = network.vpc_of(scope.resources, other);
    const is_same = data_source.is_same_vpc(scope.resources, vpc, other_vpc) orelse return data_source.wait_for_vpc(scope, parameter, vpc, other_vpc);
    if (is_same) return;
    if (comptime can_associate_group(@TypeOf(declared), @TypeOf(other))) if (data_source.position_of(handle)) |position| {
        if (std.meta.eql(location.of(scope.resources, declared), location.of(scope.resources, other))) return scope.leave_unchecked(parameter, position, "security_group_vpc_association", .not_read);
    };
    const subject: Subject = .{ .scope = scope, .parameter = parameter };
    const name = scope.resources.get(vpc).name;
    const other_name = scope.resources.get(other_vpc).name;
    if (std.mem.eql(u8, name, other_name)) {
        scope.mistake.headline.print("{f} is in another VPC with the name {s}", .{ subject, name });
    } else scope.mistake.headline.print("{f} is in the VPC {s}, and not in {s}", .{ subject, other_name, name });
    return scope.refuse(parameter, "{s} is in the VPC {s}, and not in {s}", .{ other.name, scope.resources.get(other_vpc).name, scope.resources.get(vpc).name });
}

/// Whether AWS takes a security group of another VPC that is associated with the VPC of the resource. RDS takes none.
fn can_associate_group(comptime Declared: type, comptime Other: type) bool {
    return Other == data_source.KnownSecurityGroup and Declared != database.DbInstance;
}

/// Refuses a list with a resource in another VPC than `declared`, or with the same resource twice.
pub fn check_list_in_vpc(scope: Scope, declared: anytype, list: []const u8, handles: anytype) Error!void {
    for (handles, 0..) |handle, index| try check_same_vpc(scope.at(.{ .list = list, .index = index }), declared, null, handle);
    try scope.check_unique(list, handles);
}

/// Refuses a zone of another region, such as `us-east-1a` in `eu-west-1`, and one past the last zone in the
/// table of regions, such as `us-east-1z`.
pub fn check_zone(scope: Scope, declared: anytype, zone: []const u8) Error!void {
    const region = location.region_name_of(scope, declared);
    if (std.mem.cutPrefix(u8, zone, region)) |rest| {
        if (is_zone_suffix(aws_region.find(region).?, rest)) return;
    }
    return scope.refuse("availability_zone", "\"{s}\" is not a zone of {s} that castor knows, such as {s}a", .{ zone, region, region });
}

/// The parameter or the element that a headline is about. The name of its resource says less, because two resources of
/// different types can have the same name.
const Subject = struct {
    scope: Scope,
    parameter: ?[]const u8,

    pub fn format(subject: Subject, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (subject.parameter) |name| return writer.writeAll(name);
        const element = subject.scope.element orelse return writer.writeAll(subject.scope.function);
        try element.format(writer);
    }
};

/// The rule for an ID of EC2 that starts with `prefix`.
pub fn id_rule(comptime prefix: []const u8) dique.Rule {
    const Prefixed = struct {
        fn is_valid(text: []const u8) bool {
            return is_id(text, prefix);
        }
    };
    return .{ .format = .{ .is_valid = Prefixed.is_valid, .description = "an ID such as " ++ prefix ++ "0123456789abcdef0" } };
}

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

fn has_tag_characters(text: []const u8) bool {
    return text_module.has_only(text, text_module.is_letter_digit_or_space, tag_characters);
}

/// Whether the name of a resource can be the value of a tag.
pub fn can_be_tag(name: []const u8) bool {
    const characters = text_module.count_characters(name) orelse return false;
    return characters <= limits.tag_value_characters_max and has_tag_characters(name);
}

/// Whether this is the key of a tag that castor sets.
pub fn is_castor_tag(key: []const u8) bool {
    for ([_][]const u8{ castor_project_tag, castor_name_tag, castor_source_tag }) |tag| {
        if (std.mem.eql(u8, tag, key)) return true;
    }
    return false;
}

/// Whether castor or AWS sets the tag with this key.
pub fn is_reserved_tag(key: []const u8) bool {
    for (reserved_tag_prefixes) |prefix| {
        if (std.ascii.startsWithIgnoreCase(key, prefix)) return true;
    }
    return false;
}

test "a zone adds a letter, or a place and a number, to its region" {
    for ([_][]const u8{ "a", "-bos-1a", "-wl1-bos-wlz-1", "-cmn-wlz-1a" }) |text| try std.testing.expect(is_zone_suffix(aws_region.find("us-east-1").?, text));
    for ([_][]const u8{ "", "1", "ab", "-", "--", "-a", "-1a", "-bos-a", "-bos-", "-bos-1ab", "--1a", "-BOS-1a" }) |text| try std.testing.expect(!is_zone_suffix(aws_region.find("us-east-1").?, text));
}
