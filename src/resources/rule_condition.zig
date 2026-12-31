//! The conditions of `aws_listener_rule`: what a request must have before the rule applies.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const ipv4_block = @import("ipv4_block.zig");
const ipv6_block = @import("ipv6_block.zig");
const limits = @import("../limits.zig");
const Scope = @import("scope.zig").Scope;

const Error = alondra.Error;
const Rule = dique.Rule;
const text_module = dique.text;

/// The part of the request that a condition looks at.
pub const ConditionField = enum { @"host-header", @"path-pattern", @"http-header", @"http-request-method", @"source-ip" };

/// The property RuleCondition of AWS::ElasticLoadBalancingV2::ListenerRule. One of the values is enough.
pub const RuleCondition = struct {
    field: ConditionField,
    /// In a host, a path and the value of a header, `*` is for any characters, and `?` for one.
    values: []const []const u8,
    /// Only for `http-header`.
    http_header_name: ?[]const u8 = null,

    pub const rules = .{
        .values = Rule.custom,
        .http_header_name = Rule{ .format = .{ .is_valid = is_header_name, .description = "the name of a header, such as User-Agent" } },
    };

    fn check(condition: RuleCondition, scope: Scope) Error!void {
        const has_name = condition.http_header_name != null;
        if (has_name and condition.field != .@"http-header") return scope.refuse("http_header_name", "only the field \"http-header\" takes it", .{});
        if (!has_name and condition.field == .@"http-header") return scope.fail("missing argument for http_header_name, which the field \"http-header\" needs", .{});
        if (condition.values.len == 0) return scope.refuse("values", "the condition needs a value", .{});
        if (condition.values.len > limits.listener_rule_condition_values_max) return scope.refuse("values", "{d} values are more than {d}", .{ condition.values.len, limits.listener_rule_condition_values_max });
        const format = format_of(condition.field);
        for (condition.values) |value| {
            if (!format.is_valid(value)) return scope.refuse("values", "\"{s}\" is not {s}", .{ value, format.description });
        }
    }

    fn count_wildcards(condition: RuleCondition) usize {
        // The other fields take no wildcard.
        if (condition.field == .@"http-request-method" or condition.field == .@"source-ip") return 0;
        var count: usize = 0;
        for (condition.values) |value| count += std.mem.countScalar(u8, value, '*') + std.mem.countScalar(u8, value, '?');
        return count;
    }
};

/// Checks each condition of a rule, and what the rule has in all of them together.
pub fn check_all(scope: Scope, conditions: []const RuleCondition) Error!void {
    var values_count: usize = 0;
    var wildcards_count: usize = 0;
    for (conditions, 0..) |condition, index| {
        const element = scope.at(.{ .list = "conditions", .index = index });
        try condition.check(element);
        try check_repeated(element, condition, conditions[0..index]);
        values_count += condition.values.len;
        wildcards_count += condition.count_wildcards();
    }
    if (values_count > limits.listener_rule_values_max) return scope.refuse("conditions", "the rule has {d} values, and the limit is {d}", .{ values_count, limits.listener_rule_values_max });
    if (wildcards_count > limits.listener_rule_wildcards_max) return scope.refuse("conditions", "the rule has {d} wildcards, and the limit is {d}", .{ wildcards_count, limits.listener_rule_wildcards_max });
}

fn check_repeated(scope: Scope, condition: RuleCondition, earlier: []const RuleCondition) Error!void {
    if (condition.field == .@"http-header") return;
    for (earlier) |other| {
        if (other.field == condition.field) return scope.refuse("field", "the rule has a condition for \"{t}\" already", .{condition.field});
    }
}

fn format_of(field: ConditionField) dique.Format {
    return switch (field) {
        .@"host-header" => .{ .is_valid = is_host_pattern, .description = "a host such as *.example.com" },
        .@"path-pattern" => .{ .is_valid = is_path_pattern, .description = "a path such as /images/*" },
        .@"http-header" => .{ .is_valid = is_header_value, .description = "a text of 1 to 128 visible ASCII characters" },
        .@"http-request-method" => .{ .is_valid = is_method, .description = "a method in capital letters, such as GET" },
        .@"source-ip" => .{ .is_valid = is_source_block, .description = "a CIDR block of sources, such as 192.0.2.0/24 or 2001:db8::/32" },
    };
}

fn has_value_length(text: []const u8) bool {
    return text.len > 0 and text.len <= limits.listener_rule_value_characters_max;
}

fn is_host_pattern(text: []const u8) bool {
    if (!has_value_length(text) or !text_module.has_only(text, std.ascii.isAlphanumeric, "-.*?")) return false;
    _, const last_label = std.mem.cutScalarLast(u8, text, '.') orelse return false;
    return last_label.len > 0 and text_module.has_only(last_label, std.ascii.isAlphabetic, "");
}

/// The path of a request starts with a slash, so a pattern with another first character matches nothing.
fn is_path_pattern(text: []const u8) bool {
    if (!has_value_length(text) or !text_module.has_only(text, std.ascii.isAlphanumeric, "_-.$/~\"'@:+&*?")) return false;
    return std.mem.findScalar(u8, "/*?", text[0]) != null;
}

fn is_header_value(text: []const u8) bool {
    return has_value_length(text) and text_module.has_only(text, std.ascii.isPrint, "");
}

/// The characters of a token in RFC 9110, section 5.6.2. AWS takes the host only in a condition of its own.
fn is_header_name(text: []const u8) bool {
    if (text.len == 0 or text.len > limits.listener_rule_name_characters_max) return false;
    return text_module.has_only(text, std.ascii.isAlphanumeric, "!#$%&'*+-.^_`|~") and !std.ascii.eqlIgnoreCase(text, "host");
}

fn is_method(text: []const u8) bool {
    return text.len > 0 and text.len <= limits.listener_rule_name_characters_max and text_module.has_only(text, std.ascii.isUpper, "-_");
}

fn is_source_block(text: []const u8) bool {
    // AWS refuses the broadcast address.
    if (std.mem.eql(u8, text, "255.255.255.255/32")) return false;
    if (ipv4_block.Ipv4Block.parse(text)) |_| return true else |_| {}
    if (ipv6_block.Ipv6Block.parse(text)) |_| return true else |_| return false;
}

test "a host, a path, a header, a method and a source" {
    const longest = "a" ** 124 ++ ".com";
    const Case = struct { *const fn ([]const u8) bool, []const []const u8, []const []const u8 };
    for ([_]Case{
        .{ is_host_pattern, &.{ "example.com", "*.Example.com", "a?.example.com", longest }, &.{ "", "example", "example.", "example.c0m", "example.*", "a_b.com", "a b.com", "a" ++ longest } },
        .{ is_path_pattern, &.{ "/", "/img/*", "*.png", "?img", "/a&b~\"'@:+$" }, &.{ "", "img/*", "/a b", "/a%20b", "/\u{e9}", "/" ** 129 } },
        .{ is_header_value, &.{ "*Chrome*", "a b" }, &.{ "", "a\nb", "\u{e9}", "a" ** 129 } },
        .{ is_header_name, &.{ "User-Agent", "a" ** 40 }, &.{ "", "User Agent", "a:b", "Host", "a" ** 41 } },
        .{ is_method, &.{ "GET", "M-SEARCH", "A" ** 40 }, &.{ "", "get", "GET1", "G*", "A" ** 41 } },
        .{ is_source_block, &.{ "0.0.0.0/0", "192.0.2.0/24", "2001:db8::/32" }, &.{ "", "192.0.2.1", "192.0.2.1/24", "2001:db8::1/32", "255.255.255.255/32" } },
    }) |case| {
        const is_valid, const right, const wrong = case;
        for (right) |text| try std.testing.expect(is_valid(text));
        for (wrong) |text| try std.testing.expect(!is_valid(text));
    }
}
