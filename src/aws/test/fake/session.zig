//! Signs the requests of a test, gives them to the fake EC2 and reads its answers.
const std = @import("std");
const aws = @import("aws");
const ebs = @import("ebs.zig");
const ec2_module = @import("ec2.zig");
const stdx = @import("stdx");

const Ec2 = ec2_module.Ec2;
const ec2 = aws.ec2;
const testing = std.testing;

/// The fake service of one region, and the client's side of a call.
pub const Session = struct {
    service: Ec2,
    request: aws.Request = undefined,
    body: [8192]u8 = undefined,
    response: [32 << 10]u8 = undefined,
    /// The body of the last response.
    last_body: []const u8 = "",
    /// The memory of the last answer.
    answer: [32 << 10]u8 = undefined,

    /// `region` stays valid as long as the session.
    pub fn start(region: []const u8) !*Session {
        const session = try testing.allocator.create(Session);
        session.* = .{ .service = .{ .region = region } };
        return session;
    }

    pub fn end(session: *Session) void {
        testing.allocator.destroy(session);
    }

    pub fn send(session: *Session, operation: anytype) !ec2_module.Response {
        var no_random: NoRandom = .{};
        var host: aws.endpoint.HostBuffer = undefined;
        const endpoint = try aws.endpoint.resolve(&host, ec2.service, session.service.region);
        try session.request.sign(&session.body, &.{
            .host = endpoint.host,
            .region = endpoint.signing_region,
            .service = ec2.service.endpoint_prefix,
            .access_key_id = "AKIAIOSFODNN7EXAMPLE",
            .secret_access_key = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            .crypto = stdx.crypto.init(.detect(), .init(&no_random, NoRandom.fill)),
        }, 1_767_225_600, operation);
        return session.service.respond(.{
            .authorization = session.header("authorization"),
            .content_type = session.header("content-type"),
            .body = session.request.body,
        }, &session.response);
    }

    /// Sends the request, and reads its answer.
    pub fn call(session: *Session, operation: anytype) !@TypeOf(operation).Output {
        return session.call_into(operation, &session.answer);
    }

    /// Keeps the texts and the lists of the answer in `memory`.
    pub fn call_into(session: *Session, operation: anytype, memory: []u8) !@TypeOf(operation).Output {
        const response = try session.respond(operation);
        session.last_body = response.body;
        const answer = try response.read(@TypeOf(operation), .detect(), memory);
        return switch (answer) {
            .output => |output| output,
            .service_error => error.ServiceError,
        };
    }

    fn respond(session: *Session, operation: anytype) !aws.Response {
        if (@TypeOf(operation).service == aws.ebs.service) {
            const response = try ebs.respond(&session.service, operation, &session.response);
            return .{ .status = response.status, .body = response.body, .error_type = response.error_type };
        }
        const response = try session.send(operation);
        return .{ .status = response.status, .body = response.body };
    }

    fn header(session: *const Session, name: []const u8) []const u8 {
        for (session.request.headers().headers) |field| {
            if (std.mem.eql(u8, field.name, name)) return field.value;
        }
        return "";
    }

    pub fn expect(session: *Session, status: u16, text: []const u8, operation: anytype) !void {
        const response = try session.send(operation);
        errdefer std.debug.print("{d} {s}\n", .{ response.status, response.body });
        try testing.expectEqual(status, response.status);
        try testing.expect(std.mem.find(u8, response.body, text) != null);
    }
};

/// A signature needs no random bytes.
const NoRandom = struct {
    fn fill(_: *NoRandom, _: []u8) void {
        unreachable;
    }
};
