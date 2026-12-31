//! The rules for cross-origin requests to a bucket: which pages of other sites can use its objects in a browser.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const object_filter = @import("s3_object_filter.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

/// What the name of an HTTP header can have besides letters and digits, and without `*`. RFC 9110, section 5.6.2.
const header_characters = "!#$%&'+-.^_`|~";

pub const CorsMethod = enum { GET, PUT, HEAD, POST, DELETE };

pub const CorsRule = struct {
    id: ?[]const u8 = null,
    allowed_methods: []const CorsMethod,
    allowed_origins: []const []const u8,
    /// The headers that a request can have, for a preflight request of the browser.
    allowed_headers: []const []const u8 = &.{},
    /// The headers of an answer that a page can read.
    exposed_headers: []const []const u8 = &.{},
    /// The seconds that a browser can keep the answer to a preflight request.
    max_age: ?u32 = null,

    pub const rules = .{
        .id = object_filter.id_rule,
        .allowed_methods = Rule{ .non_empty = "the rule needs a method" },
        .allowed_origins = Rule{ .format = .{ .is_valid = is_origin, .description = "an origin such as https://www.example.com, without a path and with one * at most" } },
        .allowed_headers = Rule{ .format = .{ .is_valid = is_header_pattern, .description = "the name of a header, with one * at most" } },
        .exposed_headers = Rule{ .format = .{ .is_valid = is_header, .description = "the name of a header such as ETag" } },
        .max_age = Rule{ .range = limits.cors_max_age_seconds },
    };
};

pub fn check_rules(scope: Scope, rules: []const CorsRule) Error!void {
    const list = "cors_rules";
    if (rules.len > limits.cors_rules_max) return scope.refuse(list, "{d} rules are more than {d}", .{ rules.len, limits.cors_rules_max });
    try object_filter.check_ids(scope, list, rules);
    for (rules, 0..) |rule, index| {
        const element = scope.at(.{ .list = list, .index = index });
        if (rule.allowed_origins.len == 0) return element.refuse("allowed_origins", "the rule needs an origin", .{});
        try element.check_unique("allowed_methods", rule.allowed_methods);
    }
}

/// Whether the text is `*`, or has the form `<scheme>://<host>` with an optional port. A browser sends no path, so an origin
/// with one would never match. A `*` can stand for the scheme too.
fn is_origin(text: []const u8) bool {
    if (!has_one_wildcard_at_most(text)) return false;
    const scheme, const host = std.mem.cut(u8, text, "://") orelse if (std.mem.startsWith(u8, text, "*")) .{ text, text } else return false;
    return scheme.len > 0 and host.len > 0 and text_module.has_only(host, std.ascii.isAlphanumeric, "*.-_:[]");
}

fn is_header_pattern(text: []const u8) bool {
    return text.len > 0 and has_one_wildcard_at_most(text) and text_module.has_only(text, std.ascii.isAlphanumeric, header_characters ++ "*");
}

fn is_header(text: []const u8) bool {
    return text.len > 0 and text_module.has_only(text, std.ascii.isAlphanumeric, header_characters);
}

fn has_one_wildcard_at_most(text: []const u8) bool {
    return std.mem.countScalar(u8, text, '*') <= 1;
}

test "origins" {
    for ([_][]const u8{ "*", "https://www.example.com", "http://*.example.com", "https://*", "http://localhost:8080", "*.example.com", "*://example.com", "http://[::1]:80" }) |text| try std.testing.expect(is_origin(text));
    for ([_][]const u8{ "", "www.example.com", "https://", "://example.com", "https://www.example.com/", "https://*.*.com", "https://a b" }) |text| try std.testing.expect(!is_origin(text));
}

test "the names of headers" {
    for ([_][]const u8{ "*", "x-amz-*", "Content-Type" }) |text| try std.testing.expect(is_header_pattern(text));
    for ([_][]const u8{ "", "x-*-*", "a b", "a:" }) |text| try std.testing.expect(!is_header_pattern(text));
    try std.testing.expect(is_header("ETag"));
    for ([_][]const u8{ "", "*", "x-amz-*" }) |text| try std.testing.expect(!is_header(text));
}
