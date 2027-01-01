//! One signed request to a service, in storage that the caller places.
const std = @import("std");
const colibri = @import("colibri");
const query = @import("query.zig");
const sts = @import("sts/sts.zig");

const Endpoint = colibri.sigv4.Endpoint;
const Field = colibri.http.Field;

const query_headers = [_]Field{.{ .name = "content-type", .value = query_content_type }};

/// The type of the body of a request to a service that takes a query, such as EC2 and STS.
pub const query_content_type = "application/x-www-form-urlencoded; charset=utf-8";

/// Writes the body of a request that has no signature. Only an operation that gives credentials takes one, and
/// `sts.AssumeRoleWithWebIdentity` is the one here. Send the body with a POST to `/` and the type `query_content_type`.
pub fn write_unsigned(buffer: []u8, operation: sts.AssumeRoleWithWebIdentity) query.Error![]const u8 {
    var writer: colibri.core.Writer = .init(buffer);
    try query.write_body(&writer, sts.service, sts.AssumeRoleWithWebIdentity.action, operation);
    return writer.written();
}

/// The caller places one, calls `sign`, and sends `method()`, `target()`, `headers()` and `body` to the endpoint's
/// host over TLS. The request keeps slices of itself, of the buffer and of the endpoint. So none of them may move or
/// change until the request is sent.
pub const Request = struct {
    signed: colibri.sigv4.Request,
    body: []const u8,

    /// `NoSpaceLeft`: the buffer is too short for the body. `InvalidParameter`: a value of `operation` is outside the limits
    /// of AWS's model. `InvalidHost` and `InvalidCredentials`: a value of `endpoint` is not valid. `InvalidTime`:
    /// `unix_seconds` is in the year 10000 or later, as when it counts milliseconds. No request here gives the other errors.
    pub const Error = colibri.sigv4.Request.Error || query.Error;

    /// Writes the body of `operation` in `buffer`, and signs the request. `operation` is a struct such as
    /// `ec2.CreateVpc`. `unix_seconds` is the time now: AWS refuses a request that is more than 5 minutes old, so sign
    /// again before each new try. `endpoint.service` must be the endpoint prefix of the operation's service, such as
    /// `ec2.service.endpoint_prefix`.
    pub fn sign(request: *Request, buffer: []u8, endpoint: *const Endpoint, unix_seconds: u64, operation: anytype) Error!void {
        const Operation = @TypeOf(operation);
        std.debug.assert(std.mem.eql(u8, endpoint.service, Operation.service.endpoint_prefix));
        const has_json = @hasDecl(Operation.service, "target_prefix");
        if (has_json) {
            request.body = try operation.write_body(buffer, endpoint.crypto.features);
        } else {
            var writer: colibri.core.Writer = .init(buffer);
            try query.write_body(&writer, Operation.service, Operation.action, operation);
            request.body = writer.written();
        }
        const message_headers = if (has_json) &json_headers(Operation) else &query_headers;
        try request.signed.sign(endpoint, unix_seconds, &.{ .method = "POST", .headers = message_headers, .body = request.body });
    }

    pub fn method(request: *const Request) []const u8 {
        return request.signed.method;
    }

    pub fn target(request: *const Request) []const u8 {
        return request.signed.target();
    }

    /// The headers for a client that writes `content-length` and the host itself. One of them can hold the session token,
    /// which is a secret, so they go in `never_indexed` of colibri's `client.Request`.
    pub fn headers(request: *const Request) colibri.http.NeverIndexed {
        return request.signed.client_headers();
    }
};

fn json_headers(comptime Operation: type) [2]Field {
    return .{
        .{ .name = "content-type", .value = "application/x-amz-json-1.1" },
        .{ .name = "x-amz-target", .value = Operation.service.target_prefix ++ Operation.action },
    };
}
