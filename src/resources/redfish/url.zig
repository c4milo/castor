//! The rules of castor for the URLs of a BMC and of an ISO image. colibri reads the URLs.
const std = @import("std");
const cidr = @import("../../builtin/cidr.zig");
const colibri = @import("colibri");
const dique = @import("dique");
const domain_name = @import("../domain_name.zig");

const text_module = dique.text;
const uri = colibri.http.uri;

const separator = "://";
/// The hosts that are always this computer.
const local_hosts = [_][]const u8{ "localhost", "127.0.0.1", "[::1]" };

/// Where a BMC listens.
pub const Address = struct {
    scheme: Scheme,
    /// A name, an IPv4 address, or an IPv6 address with its brackets.
    host: []const u8,
    port: u16,

    pub const Scheme = enum {
        http,
        https,

        fn default_port(scheme: Scheme) u16 {
            return switch (scheme) {
                .http => 80,
                .https => 443,
            };
        }
    };

    pub fn is_same(address: Address, other: Address) bool {
        return address.port == other.port and std.ascii.eqlIgnoreCase(address.host, other.host);
    }
};

/// Reads the URL of a BMC, which has a scheme, a host and an optional port. A slash can stand at its end.
pub fn parse_service(text: []const u8) error{ InvalidUrl, HasLogin, HasPath, NotEncrypted }!Address {
    // The message for each other error can print the text, and a login must not be in it.
    if (has_login(text)) return error.HasLogin;
    const scheme_name, _ = std.mem.cut(u8, text, separator) orelse return error.InvalidUrl;
    const scheme = std.meta.stringToEnum(Address.Scheme, scheme_name) orelse return error.InvalidUrl;
    const end = std.mem.findAnyPos(u8, text, scheme_name.len + separator.len, "/?#") orelse text.len;
    const origin = uri.origin(text[0..end], scheme_name) orelse return error.InvalidUrl;
    if (!is_host(origin.host)) return error.InvalidUrl;
    if (end < text.len and !std.mem.eql(u8, text[end..], "/")) return error.HasPath;
    if (scheme == .http and !is_local(origin.host)) return error.NotEncrypted;
    return .{ .scheme = scheme, .host = origin.host, .port = origin.port orelse scheme.default_port() };
}

/// Checks the URL of an ISO image: a scheme that a BMC can use without a login, a host and the path of a file.
pub fn check_image(text: []const u8) error{ InvalidUrl, HasLogin, HasQuery }!void {
    if (has_login(text)) return error.HasLogin;
    if (std.mem.findAny(u8, text, "?#") != null) return error.HasQuery;
    const parts = uri.absolute_uri(text) orelse return error.InvalidUrl;
    if (std.meta.stringToEnum(enum { http, https, nfs }, parts.scheme) == null) return error.InvalidUrl;
    const authority = parts.authority orelse return error.InvalidUrl;
    const end = parts.scheme.len + separator.len + authority.len;
    const origin = uri.origin(text[0..end], parts.scheme) orelse return error.InvalidUrl;
    // A slash at the end is a folder.
    if (!is_host(origin.host) or end == text.len or text[text.len - 1] == '/') return error.InvalidUrl;
}

/// Whether an `@` stands in the text. A login can also have a slash in its password, so the whole text counts. A path writes
/// the character as `%40`.
fn has_login(text: []const u8) bool {
    return std.mem.findScalar(u8, text, '@') != null;
}

fn is_host(host: []const u8) bool {
    if (host.len > 0 and host[0] == '[') return is_ipv6(host);
    return domain_name.is_domain_name(host) and !is_wrong_ipv4(host);
}

/// Whether the text has only digits and dots, and is no IPv4 address, such as `192.0.2.300`.
fn is_wrong_ipv4(host: []const u8) bool {
    return text_module.has_only(host, std.ascii.isDigit, ".") and uri.ipv4_address(host) == null;
}

fn is_ipv6(host: []const u8) bool {
    const text = std.mem.cutSuffix(u8, host[1..], "]") orelse return false;
    return cidr.parse_ipv6(text) != null;
}

fn is_local(host: []const u8) bool {
    for (local_hosts) |local| {
        if (std.mem.eql(u8, host, local)) return true;
    }
    return false;
}

test "the URL of a BMC" {
    for ([_][]const u8{ "https://192.0.2.10", "https://192.0.2.10/", "https://web-1.example.com:8443", "https://[2001:db8::10]", "https://[2001:db8::10]:8443/", "http://localhost:8000", "http://127.0.0.1:8000", "http://[::1]:8000" }) |text| _ = try parse_service(text);
    for ([_][]const u8{ "", "192.0.2.10", "https://", "https:///", "HTTPS://192.0.2.10", "ftp://192.0.2.10", "https://192.0.2.300", "https://192.0.2", "https://a b", "https://-a", "https://a..b", "https://a:", "https://a:0", "https://a:65536", "https://a:+1", "https://2001:db8::10", "https://[2001:db8::10", "https://[::1]a", "https://[fe80::1%en0]", "https://[]" }) |text| try std.testing.expectError(error.InvalidUrl, parse_service(text));
    for ([_][]const u8{ "https://root:pass@192.0.2.10", "https://root@192.0.2.10", "https://root:a/b@192.0.2.10", "root:pass@192.0.2.10" }) |text| try std.testing.expectError(error.HasLogin, parse_service(text));
    for ([_][]const u8{ "https://a/redfish/v1", "https://a?b", "https://a#b", "https://a//" }) |text| try std.testing.expectError(error.HasPath, parse_service(text));
    for ([_][]const u8{ "http://192.0.2.10", "http://localhost.example.com", "http://127.0.0.10", "http://LOCALHOST" }) |text| try std.testing.expectError(error.NotEncrypted, parse_service(text));
}

test "two URLs of the same BMC" {
    const address = try parse_service("https://web-1.example.com");
    for ([_][]const u8{ "https://WEB-1.example.com/", "https://web-1.example.com:443" }) |text| try std.testing.expect(address.is_same(try parse_service(text)));
    for ([_][]const u8{ "https://web-2.example.com", "https://web-1.example.com:8443" }) |text| try std.testing.expect(!address.is_same(try parse_service(text)));
}

test "the URL of an ISO image" {
    for ([_][]const u8{ "https://images.example.com/web.iso", "http://192.0.2.1:8080/a/web%201.iso", "nfs://192.0.2.1/images/web.iso" }) |text| try check_image(text);
    for ([_][]const u8{ "", "web.iso", "https://images.example.com", "https://images.example.com/", "https://images.example.com/a/", "ftp://a/b.iso", "cifs://a/b.iso", "https:///web.iso", "https://a/b c.iso", "https://a/\xc3\xa9.iso", "https://a/b\n", "https://a/b%zz.iso", "https://a:0/b.iso", "https://[v1.a]/b.iso" }) |text| try std.testing.expectError(error.InvalidUrl, check_image(text));
    try std.testing.expectError(error.HasLogin, check_image("https://user:pass@a/b.iso"));
    for ([_][]const u8{ "https://a/b.iso?token=c", "https://a/b.iso#c" }) |text| try std.testing.expectError(error.HasQuery, check_image(text));
}
