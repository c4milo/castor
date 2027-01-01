//! The requests and the answers.
const std = @import("std");
const colibri = @import("colibri");

const uri = colibri.http.uri;

/// How a session reaches the BMC. The program that uses the library writes it.
pub const Client = struct {
    context: *anyopaque,
    /// It must give up when an answer takes too long. Otherwise a BMC that stops in the middle of a change stops the program.
    send: *const fn (context: *anyopaque, request: *const Request) anyerror!Response,
    wait: *const fn (context: *anyopaque, milliseconds: u32) anyerror!void,
};

pub const Method = enum { GET, POST, PATCH, DELETE };

pub const Request = struct {
    method: Method,
    /// The path at the BMC, which starts with a slash.
    path: []const u8,
    authentication: Authentication = .none,
    /// JSON, or empty for a request without a body.
    body: []const u8 = "",
    /// The value of the header `If-Match`.
    if_match: ?[]const u8 = null,
};

/// How a request proves who sends it. The client must not print it.
pub const Authentication = union(enum) {
    none,
    /// The value of the header `X-Auth-Token`.
    token: []const u8,
    /// RFC 7617. The client writes the header `Authorization`.
    basic: Credentials,
};

pub const Credentials = struct {
    username: []const u8,
    password: []const u8,
};

/// The texts stay valid until the next request.
pub const Response = struct {
    status: u16,
    body: []const u8 = "",
    /// The header `Location`.
    location: ?[]const u8 = null,
    /// The header `X-Auth-Token`.
    token: ?[]const u8 = null,
    /// The header `ETag`.
    etag: ?[]const u8 = null,

    pub fn is_success(response: Response) bool {
        return response.status >= 200 and response.status < 300;
    }
};

const root = "/redfish/";

/// What a server can read as a way up, or as another slash. RFC 3986, section 2.1, has the encoded forms.
const ways_out = [_][]const u8{ "/..", "%2e", "%2f", "%5c", "\\" };

/// The path of a link in an answer. It can be a whole URL. It must not leave the Redfish service: another program at the BMC,
/// or another host, must not get the token.
pub fn path_of(link: []const u8) error{InvalidAnswer}![]const u8 {
    const path = if (uri.absolute_uri(link)) |parts| link[parts.scheme.len + "://".len + (parts.authority orelse return error.InvalidAnswer).len ..] else link;
    if (!std.mem.startsWith(u8, path, root) or !uri.is_origin_form(path)) return error.InvalidAnswer;
    for (ways_out) |way| if (std.ascii.findIgnoreCase(path, way) != null) return error.InvalidAnswer;
    return path;
}

test "a link stays in the Redfish service" {
    try std.testing.expectEqualStrings("/redfish/v1/Systems/1", try path_of("/redfish/v1/Systems/1"));
    try std.testing.expectEqualStrings("/redfish/v1/Sessions/1", try path_of("https://192.0.2.10/redfish/v1/Sessions/1"));
    for ([_][]const u8{ "", "/", "/redfish", "/other", "https://192.0.2.10", "https://192.0.2.10/other", "/redfish/../other", "/redfish/%2e%2E/other", "/redfish/..%2Fother", "/redfish/..%5cother", "/redfish/..\\other", "/redfish/v1/a b", "/redfish/v1/a\r\nX: y" }) |link| try std.testing.expectError(error.InvalidAnswer, path_of(link));
}
