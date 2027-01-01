//! The client of `castor apply --dry-run`, `castor adopt` and `castor identity`. It sends requests to an emulator of AWS on this computer.
const std = @import("std");
const aws = @import("aws");
const aws_failure = @import("aws_failure.zig");
const aws_sessions = @import("aws_sessions.zig");
const castor = @import("castor");
const credential_source = @import("aws_credential_source.zig");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;

/// It must not move after `init`.
pub const AwsClient = struct {
    sessions: aws_sessions.Sessions,
    /// What the service answered, after `error.ServiceError`. Its texts are in the memory of that answer.
    service_error: aws.ServiceError = .{ .status = 0 },

    pub const Options = aws_sessions.Sessions.Options;

    /// `failure_of` has the words for each error.
    pub fn options_from_environment(variables: *const std.process.Environ.Map, crypto: stdx.crypto.Context) !Options {
        return .{
            .endpoint = try .parse(variables.get("AWS_ENDPOINT_URL") orelse return error.NoEndpoint),
            .source = try .from_environment(variables),
            .role_session_name = try credential_source.role_session_name(variables),
            .crypto = crypto,
        };
    }

    /// Why `options_from_environment` failed.
    pub fn failure_of(err: anyerror) castor.ConnectionFailure {
        return aws_failure.from_error(.{}, err) orelse unreachable;
    }

    pub fn init(client: *AwsClient, gpa: Allocator, io: std.Io, options: Options) Allocator.Error!void {
        client.* = .{ .sessions = undefined };
        try client.sessions.init(gpa, io, options);
    }

    pub fn deinit(client: *AwsClient, gpa: Allocator) void {
        client.sessions.deinit(gpa);
        client.* = undefined;
    }

    /// Sends one request for an account, and keeps the texts and the lists of its output in `answer`. It first makes sure that the
    /// credentials belong to the account. `region` is one of `aws.region.all`. After `error.ConnectionFailed`, `failure` says why.
    pub fn call(client: *AwsClient, account: castor.AwsAccount, region: []const u8, operation: anytype, answer: []u8) !@TypeOf(operation).Output {
        const credentials = try client.sessions.prepare(account, region);
        const read = client.sessions.transport.send(credentials, .{ .account_id = account.id, .region = region }, operation, answer) catch |err| return client.sessions.explain(account, region, err);
        switch (read) {
            .output => |output| return output,
            .service_error => |service_error| {
                if (client.sessions.explain_answer(account, region, service_error)) return error.ConnectionFailed;
                client.service_error = service_error;
                return error.ServiceError;
            },
        }
    }

    /// Writes a line to `writer` when castor waits for a limit of AWS for a long time.
    pub fn show_waits(client: *AwsClient, writer: *std.Io.Writer) void {
        client.sessions.transport.pacer.notice_writer = writer;
    }

    /// The requests that the client sent, and the least time that the limits of AWS allow for them.
    pub fn usage(client: *const AwsClient) castor.request_limiter.RequestLimiter.Usage {
        return client.sessions.transport.pacer.usage();
    }

    /// Gives each element of the last answer that `known` does not have to `context.take`. See unknown_elements.zig of `src/aws/`.
    pub fn find_unknown(client: *const AwsClient, list: []const u8, known: []const aws.unknown_elements.KnownElement, context: anytype) !void {
        return aws.unknown_elements.find(client.sessions.transport.last_body, list, known, client.sessions.transport.crypto.features, context);
    }

    /// Returns the ARN of the identity that castor uses for an account. It is right until the next call.
    pub fn check(client: *AwsClient, account: castor.AwsAccount, region: []const u8) aws_sessions.Error![]const u8 {
        return client.sessions.check(account, region);
    }

    /// The identity of the first credentials.
    pub const First = struct {
        account: []const u8,
        arn: []const u8,
        /// A region that each account of its partition has.
        home_region: []const u8,
    };

    /// Asks AWS for the identity of the first credentials, in the partition of `region`. It is right until the next call.
    pub fn check_first(client: *AwsClient, region: []const u8) aws_sessions.Error!First {
        const arn = try client.sessions.check_first(region);
        return .{ .account = arn.account, .arn = client.sessions.first_identity.arn_text.slice(), .home_region = aws.endpoint.home_region(arn.partition) };
    }

    /// Why the last call gave `error.ConnectionFailed`. Its texts last until the next call.
    pub fn failure(client: *const AwsClient) castor.ConnectionFailure {
        return client.sessions.failure;
    }

    /// What AWS answered when only the region of the last call refused the credentials, or null after any other failure.
    pub fn region_refusal(client: *const AwsClient) ?[]const u8 {
        const last = client.failure();
        // Without a region, the failure is for the whole account.
        if (last.region == null) return null;
        return switch (last.reason) {
            .region_refused, .credentials_refused => last.detail,
            else => null,
        };
    }

    /// The variable that names the first credentials.
    pub fn source_name(client: *const AwsClient) []const u8 {
        return @tagName(client.sessions.place.setting);
    }
};

/// The words for an error of `Comparison.run` that has nothing to do with the connection.
pub fn reason(err: anyerror) []const u8 {
    return switch (err) {
        error.TooManyPages, error.TooManyResults, error.AnswerTooLong, error.NoSpaceLeft => "the answers are larger than castor's limits",
        error.IncompleteAnswer, error.MissingField => "an answer left out a value that AWS always gives",
        error.HttpHeadersInvalid, error.HttpContentEncodingUnsupported => not_aws,
        else => if (is_unreadable_answer(err)) not_aws else @errorName(err),
    };
}

const not_aws = "the answer is not one that AWS gives. Check that AWS_ENDPOINT_URL is the URL of the emulator";

fn is_unreadable_answer(err: anyerror) bool {
    inline for (@typeInfo(aws.Response.Error).error_set.?) |member| {
        if (err == @field(anyerror, member.name)) return true;
    }
    return false;
}

test "an answer that castor cannot read has a reason for the person" {
    try std.testing.expectEqualStrings(not_aws, reason(error.Truncated));
    try std.testing.expectEqualStrings(not_aws, reason(error.InvalidAnswer));
    try std.testing.expectEqualStrings(not_aws, reason(error.HttpContentEncodingUnsupported));
    try std.testing.expectEqualStrings("the answers are larger than castor's limits", reason(error.NoSpaceLeft));
}
