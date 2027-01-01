//! What an application load balancer answers by itself, without a target: a redirect or a fixed response.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const Protocol = @import("load_balancer.zig").Protocol;
const Scope = @import("../scope.zig").Scope;

const Error = alondra.Error;
const Rule = dique.Rule;
const text_module = dique.text;

pub const RedirectStatusCode = enum { HTTP_301, HTTP_302 };

const RedirectProtocol = enum { HTTP, HTTPS, @"#{protocol}" };

/// The property RedirectConfig. A part that is null stays as it is in the request. `#{host}`, `#{port}`, `#{path}` and
/// `#{query}` stand for the parts of the request.
pub const RedirectConfig = struct {
    /// `HTTP_301` is permanent, and browsers keep it.
    status_code: RedirectStatusCode,
    protocol: ?RedirectProtocol = null,
    host: ?[]const u8 = null,
    port: ?[]const u8 = null,
    path: ?[]const u8 = null,
    query: ?[]const u8 = null,

    pub const rules = .{ .host = Rule.custom, .port = Rule.custom, .path = Rule.custom, .query = Rule.custom };

    /// `protocol` and `port` are those of the listener.
    pub fn check(redirect: RedirectConfig, scope: Scope, protocol: Protocol, port: u16) Error!void {
        if (redirect.port) |text| {
            const number = text_module.parse_number(text, limits.port.max) orelse 0;
            if (number < limits.port.min and !std.mem.eql(u8, text, "#{port}")) return scope.refuse("redirect_config.port", "\"{s}\" is not a port from {d} to {d}, or #{{port}}", .{ text, limits.port.min, limits.port.max });
        }
        if (redirect.host) |host| try check_part(scope, "redirect_config.host", host, &.{"host"});
        if (redirect.path) |path| {
            try check_part(scope, "redirect_config.path", path, &.{ "host", "port", "path" });
            if (path[0] != '/') return scope.refuse("redirect_config.path", "\"{s}\" does not start with /", .{path});
        }
        if (redirect.query) |query| {
            // An empty query removes the one of the request.
            if (query.len > 0) try check_part(scope, "redirect_config.query", query, &.{ "protocol", "host", "port", "path", "query" });
        }
        if (protocol == .HTTPS and redirect.protocol == .HTTP) return scope.refuse("redirect_config.protocol", "AWS does not redirect HTTPS to HTTP", .{});
        if (!redirect.changes(protocol, port)) return scope.refuse("redirect_config", "it leads back to the same address, so it must change the protocol, the host, the port or the path", .{});
    }

    /// Whether the redirect leads to another address than the one of the request.
    fn changes(redirect: RedirectConfig, protocol: Protocol, port: u16) bool {
        if (redirect.protocol == .HTTPS and protocol == .HTTP) return true;
        if (redirect.port) |text| {
            if (text_module.parse_number(text, limits.port.max)) |number| {
                if (number != port) return true;
            }
        }
        if (redirect.host) |host| {
            if (!std.mem.eql(u8, host, "#{host}")) return true;
        }
        const path = redirect.path orelse return false;
        return !std.mem.eql(u8, path, "/#{path}");
    }
};

/// Refuses a text with the wrong length or characters, or with a keyword that AWS does not replace there.
fn check_part(scope: Scope, name: []const u8, text: []const u8, keywords: []const []const u8) Error!void {
    try dique.check_text(scope, name, text, limits.redirect_part_characters_max);
    if (!text_module.has_only(text, std.ascii.isGraphical, "")) return scope.refuse(name, "\"{s}\" can have only ASCII characters, without spaces", .{text});
    var rest = text;
    while (std.mem.cut(u8, rest, "#{")) |parts| {
        const keyword, rest = std.mem.cut(u8, parts[1], "}") orelse return scope.refuse(name, "\"{s}\" has a #{{ without its }}", .{text});
        for (keywords) |known| {
            if (std.mem.eql(u8, known, keyword)) break;
        } else return scope.refuse(name, "AWS does not replace #{{{s}}} there", .{keyword});
    }
}

const ContentType = enum { @"text/plain", @"text/css", @"text/html", @"application/javascript", @"application/json" };

/// The property FixedResponseConfig.
pub const FixedResponseConfig = struct {
    status_code: []const u8,
    content_type: ?ContentType = null,
    message_body: ?[]const u8 = null,

    pub const rules = .{ .status_code = Rule.custom, .message_body = Rule.file_text };

    pub fn check(response: FixedResponseConfig, scope: Scope) Error!void {
        if (!is_status_code(response.status_code)) return scope.refuse("fixed_response_config.status_code", "\"{s}\" is not a status such as 200, 404 or 503. For a 3XX status, use redirect_config", .{response.status_code});
        const body = response.message_body orelse return;
        const characters = std.unicode.utf8CountCodepoints(body) catch return scope.refuse("fixed_response_config.message_body", "the text is not UTF-8", .{});
        if (characters > limits.fixed_response_characters_max) return scope.refuse("fixed_response_config.message_body", "the text has {d} characters, and the limit is {d}", .{ characters, limits.fixed_response_characters_max });
    }
};

/// AWS takes the classes 2XX, 4XX and 5XX.
fn is_status_code(text: []const u8) bool {
    return text.len == 3 and std.mem.findScalar(u8, "245", text[0]) != null and text_module.has_only(text, std.ascii.isDigit, "");
}

test "a fixed response has a status of three classes" {
    for ([_][]const u8{ "200", "404", "503" }) |text| try std.testing.expect(is_status_code(text));
    for ([_][]const u8{ "", "20", "2000", "100", "301", "600", "2XX" }) |text| try std.testing.expect(!is_status_code(text));
}
