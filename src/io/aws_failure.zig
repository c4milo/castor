//! Says why castor could not connect to AWS, and what to do. It does no I/O, so its tests need no server.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const credential_process = @import("credential_process.zig");
const credential_source = @import("aws_credential_source.zig");
const http_client = @import("http_client.zig");
const root_certificates = @import("root_certificates.zig");

const limits = castor.limits;
const ConnectionFailure = castor.ConnectionFailure;
const Reason = ConnectionFailure.Reason;
const ServiceError = aws.ServiceError;

/// The step that failed.
pub const Step = enum {
    /// castor chooses and reads the first credentials, or asks AWS for their identity.
    first_credentials,
    /// castor exchanges the token of an identity provider for the first credentials.
    assume_role_with_web_identity,
    assume_role,
    /// castor asks AWS for the identity in one region of an account.
    check,
    /// A request of a comparison.
    request,
};

/// The texts must live as long as the failure.
pub const Context = struct {
    step: Step = .first_credentials,
    /// Where the first credentials come from.
    place: ?credential_source.Place = null,
    /// The profile in the file of `place`.
    profile: ?[]const u8 = null,
    url: ?[]const u8 = null,
    /// The value of AWS_CA_BUNDLE.
    ca_bundle: ?[]const u8 = null,
    /// Why the last TLS handshake failed.
    alert: ?http_client.AlertReport = null,
    account: ?castor.AwsAccount = null,
    region: ?[]const u8 = null,
    /// The ARN of the role.
    role: ?[]const u8 = null,
    identity: ?[]const u8 = null,

    fn failure(context: Context, reason: Reason, headline: []const u8, help: []const u8) ConnectionFailure {
        const is_of_network = reason == .no_network or reason == .tls_failed or reason == .no_endpoint;
        // The file matters when the first credentials are wrong.
        const names_file = context.account == null and !is_of_network;
        const place = context.place;
        return .{
            .provider = .aws,
            .reason = reason,
            .headline = headline,
            .help = help,
            .source = if (place) |one| @tagName(one.setting) else null,
            .source_file = if (place != null and names_file) place.?.path else null,
            .profile = if (names_file) context.profile else null,
            .url = if (is_of_network) context.url else null,
            .account = if (context.account) |account| account.id else null,
            .account_name = if (context.account) |account| account.name else null,
            .region = context.region,
            .role = context.role,
            .identity = context.identity,
        };
    }

    fn bundle_failure(context: Context, headline: []const u8, help: []const u8) ConnectionFailure {
        var result = context.failure(.tls_failed, headline, help);
        result.source_file = context.ca_bundle;
        return result;
    }
};

const emulator_help = "Set AWS_ENDPOINT_URL to the URL of an emulator on this computer, such as http://127.0.0.1:4566";
const temporary_help = "Add aws_session_token to the profile, or set AWS_SESSION_TOKEN. An emulator usually takes any value. castor takes only temporary credentials";
const answer_help = "Check that AWS_ENDPOINT_URL is the URL of the emulator";
const bundle_help = "Check the path and the permissions of the file, or remove " ++ root_certificates.variable ++ ". Without it, castor trusts the root certificates of this computer";
const handshake_help = "castor needs TLS 1.3 with the post-quantum key exchange X25519MLKEM768. Check that the server has both, and that the port is the one for https";
const certificate_help = "Check both certificates. The certificate of the server needs the subject alternative name localhost, the key usage digitalSignature and the extended key usage serverAuth, and no CA:TRUE. Its key must be RSA with 2048 to 4096 bits, P-256 or P-384. The root certificate needs the critical basic constraint CA:TRUE and the key usage keyCertSign. So one certificate cannot be both";

/// The words for an error of castor or of the network, or null for an error that has nothing to do with the connection.
pub fn from_error(context: Context, err: anyerror) ?ConnectionFailure {
    return switch (err) {
        error.NoEndpoint => context.failure(.no_endpoint, "castor does not call AWS yet", emulator_help),
        error.NotLocalEndpoint => context.failure(.no_endpoint, "AWS_ENDPOINT_URL is not a URL of this computer", emulator_help),
        error.HttpsWithIpAddress => context.failure(.no_endpoint, "AWS_ENDPOINT_URL has https with an IP address", "Write https://localhost, because castor compares the certificate of the emulator with that name"),
        error.NotConnected => context.failure(.no_network, "Nothing listens on the address in AWS_ENDPOINT_URL", "Start the emulator, or correct the URL"),
        error.ConnectionClosed => context.failure(.no_network, "The connection to the address in AWS_ENDPOINT_URL failed", "Check that the emulator runs, and that the URL has https if the emulator uses TLS. Then run castor again"),
        error.Timeout => context.failure(.no_network, std.fmt.comptimePrint("The address in AWS_ENDPOINT_URL gave no whole answer in {d} seconds", .{limits.http_read_seconds_max}), "Check that the emulator runs, and then run castor again"),
        error.NoResources => context.failure(.no_network, "This computer has too little memory or too many open files for a connection", "Close other programs, and then run castor again"),
        error.InvalidRequest => context.failure(.source_failed, "A credential is not one that a request can have", "Check that the session token has 8192 characters or fewer"),
        else => from_tls_error(context, err) orelse from_source_error(context, err),
    };
}

fn from_tls_error(context: Context, err: anyerror) ?ConnectionFailure {
    return switch (err) {
        error.CaBundleUnreadable => context.bundle_failure("castor cannot read the file in " ++ root_certificates.variable, bundle_help),
        error.CaBundleInvalid => context.bundle_failure("castor cannot use the file in " ++ root_certificates.variable, std.fmt.comptimePrint("The file needs 1 to {d} certificates in the PEM format, in {d} MiB or less, and nothing else, such as a private key", .{ limits.root_certificates_max, limits.root_certificates_file_bytes_max >> 20 })),
        error.NoRootCertificates => context.failure(.tls_failed, "castor finds no root certificates on this computer", "Install the package ca-certificates, or set " ++ root_certificates.variable ++ " to a PEM file of them"),
        error.HandshakeClosed, error.HandshakeTimeout => context.failure(.tls_failed, "The server closed the connection during the TLS handshake, or did not answer", handshake_help),
        error.TlsRefused => from_alert(context),
        else => null,
    };
}

fn from_alert(context: Context) ConnectionFailure {
    // With the origin `local`, castor refused the certificate of the server.
    if (context.alert) |alert| if (alert.origin == .local) switch (alert.description) {
        .unknown_ca => return context.failure(.tls_failed, "castor does not trust the authority that signed the certificate of the server", "Set " ++ root_certificates.variable ++ " to a PEM file with the root certificate of that authority. An emulator often has its own authority"),
        .certificate_expired => return context.failure(.tls_failed, "The certificate of the server or of its authority has expired, or is not valid yet", "Check the clock of this computer. Then check the dates of the certificate of the server, and of the root certificate in " ++ root_certificates.variable ++ " or on this computer"),
        .bad_certificate => return context.failure(.tls_failed, "The certificate of the server is for another name, or one of the two certificates is not valid", "Check that the certificate of the server has the host in AWS_ENDPOINT_URL as a subject alternative name. Check also that both certificates have the X.509 version 3"),
        .unsupported_certificate => return context.failure(.tls_failed, "castor cannot use the certificate of the server or of its authority", certificate_help),
        else => {},
    };
    return context.failure(.tls_failed, "The TLS connection failed", handshake_help);
}

fn from_source_error(context: Context, err: anyerror) ?ConnectionFailure {
    return switch (err) {
        error.NoCredentials => context.failure(.no_credentials, "No variable names credentials for AWS", "Set AWS_SHARED_CREDENTIALS_FILE to a file with temporary credentials of the emulator. castor reads no default file"),
        error.EnvironmentIncomplete => context.failure(.no_credentials, "Only one of AWS_ACCESS_KEY_ID and AWS_SECRET_ACCESS_KEY has a value", "Set both and AWS_SESSION_TOKEN, or none of them"),
        error.NoRoleArn => context.failure(.no_credentials, "AWS_WEB_IDENTITY_TOKEN_FILE needs a role", "Set AWS_ROLE_ARN to the ARN of the role that trusts the identity provider"),
        error.CredentialsMissing => context.failure(.no_credentials, "The profile has no access key ID or no secret access key", "Add both keys and aws_session_token to the profile, or set AWS_PROFILE to another one"),
        error.ProfileMissing => context.failure(.no_credentials, "The file does not have the profile", "Correct AWS_PROFILE, or add the profile to the file. Without that variable, castor takes the profile default"),
        error.ProfileWithoutProcess => context.failure(.no_credentials, "The profile in AWS_CONFIG_FILE has no credential_process", "castor reads no other source from that file. For a profile of IAM Identity Center, a second profile can have credential_process = aws configure export-credentials --profile <profile>"),
        error.CredentialsNotTemporary => context.failure(.long_term_credentials, "The credentials have no session token", temporary_help),
        error.CredentialsExpired => context.failure(.expired_credentials, "The credentials have expired", "Get new credentials, and then run castor again"),
        error.GivenCredentialsExpired => context.failure(.clock_skew, "AWS gave credentials that have already expired", "Set the clock of this computer"),
        error.CredentialsUnreadable => context.failure(.source_failed, "castor cannot read the file in AWS_SHARED_CREDENTIALS_FILE", "Check the path and the permissions of the file"),
        error.ConfigUnreadable => context.failure(.source_failed, "castor cannot read the file in AWS_CONFIG_FILE", "Check the path and the permissions of the file"),
        error.TokenUnreadable => context.failure(.source_failed, "castor cannot read a token from the file in AWS_WEB_IDENTITY_TOKEN_FILE", "Check that the file is not empty, and check its path and its permissions"),
        error.TokenTooLong => context.failure(.source_failed, std.fmt.comptimePrint("The token of the identity provider has more than {d} characters", .{aws.limits.web_identity_token_bytes_max}), "AWS does not take a longer token. Check that the file has only the token"),
        error.InvalidRoleArn => context.failure(.source_failed, "AWS_ROLE_ARN is not the ARN of a role", "Write an ARN such as arn:aws:iam::123456789012:role/castor"),
        error.InvalidRoleSessionName => context.failure(.source_failed, "AWS_ROLE_SESSION_NAME is not a name that AWS takes", "Use 2 to 64 letters, digits and characters of _+=,.@-"),
        error.CredentialsTooLong => context.failure(.source_failed, std.fmt.comptimePrint("The credentials have more than {d} bytes", .{aws.limits.credentials_file_bytes_max}), "Move the profile to a file of its own"),
        error.InvalidCredentials => context.failure(.source_failed, "The credentials have a character that no key or token has", "Copy them again"),
        else => from_process_error(context, err),
    };
}

fn from_process_error(context: Context, err: anyerror) ?ConnectionFailure {
    const help = "If you signed in to get credentials, sign in again, because a sign-in expires. If not, run the command of credential_process yourself. castor does not show its output, which can have a secret";
    return switch (err) {
        error.InvalidCommand, error.TooManyArguments => context.failure(.source_failed, "The command in credential_process is not valid", "Write the path of a program and its arguments. castor starts no shell"),
        error.ProcessNotStarted => context.failure(.source_failed, "castor cannot start the program of credential_process", "Check the path of the program. castor starts no shell"),
        error.ProcessFailed => context.failure(.source_failed, "The program of credential_process failed", help),
        error.ProcessTimeout => context.failure(.source_failed, std.fmt.comptimePrint("The program of credential_process did not end in {d} seconds", .{credential_process.seconds_max}), help),
        error.ProcessOutputTooLong, error.InvalidProcessOutput => context.failure(.source_failed, "The program of credential_process did not print credentials", "It must print the JSON object of version 1 that the AWS SDKs read"),
        else => null,
    };
}

/// The words for an answer that castor cannot read.
pub fn unreadable_answer(context: Context) ConnectionFailure {
    return context.failure(.other_answer, "The answer is not one that AWS gives", answer_help);
}

pub fn wrong_account(context: Context) ConnectionFailure {
    return context.failure(.wrong_account, "The credentials belong to another account", if (context.role == null)
        "Use credentials of this account, or give its aws.account the role_name of a role in it"
    else
        "Check that the emulator has the role in this account");
}

pub fn wrong_partition(context: Context) ConnectionFailure {
    return context.failure(.wrong_partition, "The credentials belong to another partition of AWS", "No credentials work in two partitions, such as aws and aws-cn. Use credentials of the partition of this account, and run castor separately for each partition, with a file of its own if the command takes one");
}

/// The words for an error that AWS gave. `detail` has the code and the text of AWS.
pub fn from_service(context: Context, service_error: ServiceError, detail: []const u8) ConnectionFailure {
    const reason = classify(context.step, service_error);
    var failure = if (context.step == .assume_role_with_web_identity) from_web_identity(context, reason, service_error) else switch (reason) {
        .role_refused => context.failure(reason, "AWS does not let these credentials assume the role", "Check that the role exists, that its trust policy names the identity, and that the identity can call sts:AssumeRole"),
        .region_refused => region_refused(context),
        .credentials_refused => context.failure(reason, "AWS does not accept the credentials", "Check that they are complete, and that they belong to the emulator"),
        .expired_credentials => context.failure(reason, "AWS says that the credentials have expired", "Get new credentials, and then run castor again"),
        else => from_any_step(context, reason, service_error),
    };
    failure.detail = detail;
    return failure;
}

/// This request has no credentials, so the codes of AWS are about the token.
fn from_web_identity(context: Context, reason: Reason, service_error: ServiceError) ConnectionFailure {
    return switch (reason) {
        .expired_credentials => context.failure(reason, "The token of the identity provider has expired", "Get a new token from the identity provider, and then run castor again"),
        .credentials_refused => context.failure(reason, "AWS does not accept the token of the identity provider", "Get a new token, and check that IAM has its issuer and its audience in an identity provider"),
        .role_refused => context.failure(reason, "AWS does not let the token assume the role", "Check that the role in AWS_ROLE_ARN exists, and that its trust policy allows sts:AssumeRoleWithWebIdentity for this token"),
        else => from_any_step(context, reason, service_error),
    };
}

fn from_any_step(context: Context, reason: Reason, service_error: ServiceError) ConnectionFailure {
    const is_role = context.step == .assume_role or context.step == .assume_role_with_web_identity;
    return switch (reason) {
        .clock_skew => context.failure(reason, "AWS says that the time of the request is wrong", "Set the clock of this computer. AWS refuses a request that is more than 5 minutes old"),
        .throttled => context.failure(reason, "The account sent too many requests to AWS", "Run castor again later, or stop another program that sends requests for this account"),
        .service_unavailable => context.failure(reason, "AWS cannot answer now", "Look at the status of AWS, and run castor again later"),
        else => context.failure(
            .other_answer,
            if (is_role) "AWS did not give the credentials of the role" else "AWS did not give the identity of the credentials",
            if (is_role and service_error.code.len > 0) "Check the role, and AWS_ROLE_SESSION_NAME if you set it" else answer_help,
        ),
    };
}

/// AWS accepts the credentials in the home region of the partition.
pub fn region_refused(context: Context) ConnectionFailure {
    return context.failure(.region_refused, "The region does not accept the credentials", "Enable the region for the account, or leave it out. Credentials of the global endpoint of STS work only in the regions that AWS enables by default");
}

const reasons: std.StaticStringMap(Reason) = .initComptime(.{
    .{ "ExpiredToken", .expired_credentials },
    .{ "RequestExpired", .clock_skew },
    .{ "RequestTimeTooSkewed", .clock_skew },
    .{ "RegionDisabled", .region_refused },
    .{ "AuthFailure", .credentials_refused },
    .{ "IncompleteSignature", .credentials_refused },
    .{ "InvalidAccessKeyId", .credentials_refused },
    .{ "InvalidClientTokenId", .credentials_refused },
    .{ "InvalidIdentityToken", .credentials_refused },
    .{ "IDPRejectedClaim", .credentials_refused },
    .{ "MissingAuthenticationToken", .credentials_refused },
    .{ "SignatureDoesNotMatch", .credentials_refused },
    .{ "UnrecognizedClient", .credentials_refused },
    .{ "InternalFailure", .service_unavailable },
    .{ "ServiceUnavailable", .service_unavailable },
    .{ "Unavailable", .service_unavailable },
});

/// Some services write the same code with `Exception` at its end.
pub fn classify(step: Step, service_error: ServiceError) Reason {
    const code = std.mem.cutSuffix(u8, service_error.code, "Exception") orelse service_error.code;
    if (code.len == 0) return classify_status(step, service_error.status);
    if (has_wrong_time(code, service_error.message)) return .clock_skew;
    const is_role = step == .assume_role or step == .assume_role_with_web_identity;
    if (is_role and std.mem.eql(u8, code, "AccessDenied")) return .role_refused;
    return reasons.get(code) orelse switch (service_error.kind()) {
        .throttling => .throttled,
        .transient => .service_unavailable,
        .non_retryable => .other_answer,
    };
}

/// An emulator can leave out the code. To ask for the identity needs no permission, so the status 403 says there that the
/// credentials are wrong. castor asks that before it assumes a role.
fn classify_status(step: Step, status: u16) Reason {
    if (status == 401) return .credentials_refused;
    if (status == 429) return .throttled;
    if (status >= 500) return .service_unavailable;
    if (status != 403) return .other_answer;
    return switch (step) {
        .first_credentials, .check => .credentials_refused,
        .assume_role, .assume_role_with_web_identity => .role_refused,
        .request => .other_answer,
    };
}

/// AWS uses the code of a wrong signature for a wrong time too.
fn has_wrong_time(code: []const u8, message: []const u8) bool {
    if (!std.mem.eql(u8, code, "SignatureDoesNotMatch")) return false;
    return std.mem.startsWith(u8, message, "Signature expired") or std.mem.startsWith(u8, message, "Signature not yet current");
}

const testing = std.testing;

fn expect_reason(expected: Reason, step: Step, code: []const u8, message: []const u8) !void {
    try testing.expectEqual(expected, classify(step, .{ .status = 403, .code = code, .message = message }));
}

test "each code of AWS has a reason" {
    try expect_reason(.expired_credentials, .check, "ExpiredToken", "");
    try expect_reason(.expired_credentials, .assume_role, "ExpiredTokenException", "");
    try expect_reason(.clock_skew, .request, "RequestExpired", "");
    try expect_reason(.clock_skew, .check, "SignatureDoesNotMatch", "Signature expired: 20261231T000000Z is now earlier than");
    try expect_reason(.clock_skew, .check, "SignatureDoesNotMatch", "Signature not yet current: 20261231T000000Z");
    try expect_reason(.credentials_refused, .check, "SignatureDoesNotMatch", "The request signature we calculated does not match");
    try expect_reason(.credentials_refused, .request, "UnrecognizedClientException", "");
    try expect_reason(.region_refused, .assume_role, "RegionDisabledException", "");
    try expect_reason(.role_refused, .assume_role, "AccessDenied", "");
    try expect_reason(.throttled, .request, "ThrottlingException", "");
    try expect_reason(.throttled, .request, "RequestLimitExceeded", "");
    try expect_reason(.throttled, .assume_role, "TooManyRequestsException", "");
    try expect_reason(.service_unavailable, .check, "InternalFailure", "");
    try expect_reason(.service_unavailable, .request, "InternalError", "");
    // The credentials are right, and only lack a permission.
    try expect_reason(.other_answer, .request, "UnauthorizedOperation", "");
    try expect_reason(.other_answer, .request, "AccessDenied", "");
    try testing.expectEqual(Reason.credentials_refused, classify(.check, .{ .status = 401 }));
    try testing.expectEqual(Reason.credentials_refused, classify(.first_credentials, .{ .status = 403 }));
    try testing.expectEqual(Reason.other_answer, classify(.request, .{ .status = 403 }));
    try testing.expectEqual(Reason.role_refused, classify(.assume_role, .{ .status = 403 }));
    try testing.expectEqual(Reason.throttled, classify(.check, .{ .status = 429 }));
    try testing.expectEqual(Reason.service_unavailable, classify(.request, .{ .status = 502 }));
}

test "a refused token of an identity provider has other words than refused credentials" {
    const context: Context = .{ .step = .assume_role_with_web_identity };
    for ([_]struct { []const u8, Reason, []const u8 }{
        .{ "ExpiredTokenException", .expired_credentials, "The token of the identity provider has expired" },
        .{ "InvalidIdentityToken", .credentials_refused, "AWS does not accept the token of the identity provider" },
        .{ "IDPRejectedClaim", .credentials_refused, "AWS does not accept the token of the identity provider" },
        .{ "AccessDenied", .role_refused, "AWS does not let the token assume the role" },
        .{ "IDPCommunicationError", .service_unavailable, "AWS cannot answer now" },
        .{ "ValidationError", .other_answer, "AWS did not give the credentials of the role" },
    }) |case| {
        const failure = from_service(context, .{ .status = 400, .code = case[0] }, "");
        try testing.expectEqual(case[1], failure.reason);
        try testing.expectEqualStrings(case[2], failure.headline);
        // No credentials sign this request, so no identity can lack the permission.
        try testing.expectEqual(null, std.mem.find(u8, failure.help, "can call sts:AssumeRole"));
    }
}

test "a failure names the file only when the first credentials are wrong" {
    const context: Context = .{ .place = .{ .setting = .AWS_CONFIG_FILE, .path = "/work/config" }, .profile = "ci", .url = "http://127.0.0.1:1" };
    const missing = from_error(context, error.ProfileMissing).?;
    try testing.expectEqualStrings("/work/config", missing.source_file.?);
    try testing.expectEqualStrings("ci", missing.profile.?);
    try testing.expectEqual(null, missing.url);
    const refused = from_error(context, error.NotConnected).?;
    try testing.expectEqualStrings("http://127.0.0.1:1", refused.url.?);
    try testing.expectEqual(null, refused.source_file);
}

test "each way in which a request can end without an answer has words" {
    const context: Context = .{ .step = .request, .url = "http://127.0.0.1:1" };
    for ([_]struct { anyerror, Reason }{
        .{ error.NotConnected, .no_network },
        .{ error.ConnectionClosed, .no_network },
        .{ error.Timeout, .no_network },
        .{ error.NoResources, .no_network },
        .{ error.InvalidRequest, .source_failed },
    }) |case| try testing.expectEqual(case[1], from_error(context, case[0]).?.reason);
}

test "each TLS failure has words" {
    const Alert = @FieldType(http_client.AlertReport, "description");
    for ([_]struct { Alert, @FieldType(http_client.AlertReport, "origin"), []const u8 }{
        .{ .unknown_ca, .local, "AWS_CA_BUNDLE" },
        .{ .certificate_expired, .local, "clock" },
        .{ .bad_certificate, .local, "subject alternative name" },
        .{ .unsupported_certificate, .local, "serverAuth" },
        .{ .unsupported_certificate, .local, "keyCertSign" },
        // The server refused castor.
        .{ .unknown_ca, .peer, "X25519MLKEM768" },
        .{ .handshake_failure, .peer, "X25519MLKEM768" },
    }) |case| {
        const failure = from_error(.{ .url = "https://localhost:1", .alert = .{ .description = case[0], .origin = case[1] } }, error.TlsRefused).?;
        try testing.expectEqual(.tls_failed, failure.reason);
        try testing.expectEqualStrings("https://localhost:1", failure.url.?);
        try testing.expect(std.mem.find(u8, failure.help, case[2]) != null);
    }
    for ([_]anyerror{ error.HandshakeClosed, error.HandshakeTimeout, error.CaBundleUnreadable, error.CaBundleInvalid, error.NoRootCertificates }) |err| {
        try testing.expectEqual(.tls_failed, from_error(.{}, err).?.reason);
    }
    for ([_]anyerror{ error.CaBundleUnreadable, error.CaBundleInvalid }) |err| {
        try testing.expectEqualStrings("roots.pem", from_error(.{ .ca_bundle = "roots.pem" }, err).?.source_file.?);
    }
}

test "each error of a source has words" {
    inline for (@typeInfo(@import("aws_credential_source.zig").Error).error_set.?) |member| {
        const err = @field(anyerror, member.name);
        // The person stopped castor.
        if (err == error.Canceled) continue;
        const failure = from_error(.{ .place = .{ .setting = .AWS_CONFIG_FILE } }, err) orelse {
            std.debug.print("no words for {s}\n", .{member.name});
            return error.TestUnexpectedResult;
        };
        try testing.expectEqualStrings("AWS_CONFIG_FILE", failure.source.?);
        try testing.expect(!std.mem.endsWith(u8, failure.headline, "."));
    }
    try testing.expectEqual(null, from_error(.{}, error.TooManyResults));
}
