//! The credentials for each account of the files, and the check that they belong to it. castor sends a request for an account
//! only after AWS said that the credentials are of that account.
const std = @import("std");
const aws = @import("aws");
const aws_failure = @import("aws_failure.zig");
const aws_identity = @import("aws_identity.zig");
const castor = @import("castor");
const credential_source = @import("aws_credential_source.zig");
const stdx = @import("stdx");
const aws_transport = @import("aws_transport.zig");

const Anchor = @import("root_certificates.zig").Anchor;
const Account = castor.AwsAccount;
const Allocator = std.mem.Allocator;
const Context = aws_failure.Context;
const Credentials = aws.Credentials;
const Identity = aws_identity.Identity;
const LocalEndpoint = @import("aws_endpoint.zig").LocalEndpoint;
const regions = aws.region.all;
const secret_filter = @import("secret_filter.zig");
const sts = aws.sts;

/// castor gets new credentials this long before the old ones expire, because a request takes some time.
const renewal_seconds = 5 * 60;
/// How long castor waits before it asks again for credentials that expire soon, or that it could not renew.
const renewal_pause_seconds = 60;
/// The credentials of a role are shorter. The rest of the answer is the ARN of the role and a few numbers.
const answer_bytes = 2 * aws.limits.credentials_file_bytes_max;

const account_id_digits = 12;

pub const Error = error{
    /// `Sessions.failure` says why.
    ConnectionFailed,
    Canceled,
};

/// Credentials with memory of their own.
const Held = struct {
    memory: []u8,
    credentials: Credentials = undefined,
    is_loaded: bool = false,
    /// Null when castor does not know when they expire.
    expires_at: ?i64 = null,
    renew_at: ?i64 = null,

    fn is_current(held: *const Held, now: i64) bool {
        return held.is_loaded and now < (held.renew_at orelse return true);
    }

    /// After an error, the old credentials are still there.
    fn set(held: *Held, credentials: Credentials, expires_at: ?i64, now: i64) error{ CredentialsTooLong, CredentialsExpired }!void {
        const names = comptime std.meta.fieldNames(Credentials);
        var bytes: usize = 0;
        inline for (names) |name| bytes += @field(credentials, name).len;
        if (bytes > held.memory.len) return error.CredentialsTooLong;
        if (expires_at) |time| if (time <= now) return error.CredentialsExpired;
        held.wipe();
        var rest = held.memory;
        inline for (names) |name| {
            const value = @field(credentials, name);
            @memcpy(rest[0..value.len], value);
            @field(held.credentials, name) = rest[0..value.len];
            rest = rest[value.len..];
        }
        held.expires_at = expires_at;
        held.renew_at = if (expires_at) |time| @min(time, @max(time -| renewal_seconds, now + renewal_pause_seconds)) else null;
        held.is_loaded = true;
    }

    /// Keeps the credentials after a failed renewal. Returns whether they are still right.
    fn postpone(held: *Held, now: i64) bool {
        const time = held.expires_at orelse return false;
        if (!held.is_loaded or time <= now) return false;
        held.renew_at = @min(time, now + renewal_pause_seconds);
        return true;
    }

    fn wipe(held: *Held) void {
        std.crypto.secureZero(u8, held.memory);
        held.is_loaded = false;
    }
};

const Session = struct {
    /// A copy, because castor can run the files again while it has the session.
    account_id: [account_id_digits]u8,
    role: Held,
    /// AWS confirmed it in the regions of `is_checked`.
    identity: Identity = .{},
    is_checked: std.StaticBitSet(regions.len) = .empty,
};

/// It must not move after `init`.
pub const Sessions = struct {
    transport: aws_transport.Transport,
    options: Options,
    /// Where the first credentials came from.
    place: credential_source.Place,
    source_memory: *credential_source.Memory,
    first: Held,
    first_identity: Identity = .{},
    /// One for each account that castor used, in the order of the first use.
    sessions: []Session,
    sessions_len: usize = 0,
    credentials_memory: []u8,
    answer: []u8,
    /// The role of the account of the last call.
    role_arn: aws_identity.Text(aws_identity.arn_bytes_max) = .{},
    /// Why the last call gave `ConnectionFailed`. Its texts last until the next call.
    failure: castor.ConnectionFailure = undefined,
    failure_memory: [4096]u8 = undefined,

    pub const Options = struct {
        endpoint: LocalEndpoint,
        /// The roots that castor trusts, for an endpoint with TLS. They must live as long as the sessions.
        roots: []const Anchor = &.{},
        source: credential_source.Source,
        role_session_name: []const u8,
        crypto: stdx.crypto.Context,
    };

    const held_bytes = aws.limits.credentials_file_bytes_max;

    pub fn init(all: *Sessions, gpa: Allocator, io: std.Io, options: Options) Allocator.Error!void {
        const sessions = try gpa.alloc(Session, castor.limits.accounts_max);
        errdefer gpa.free(sessions);
        const credentials_memory = try gpa.alloc(u8, (sessions.len + 1) * held_bytes);
        errdefer gpa.free(credentials_memory);
        const source_memory = try gpa.create(credential_source.Memory);
        errdefer gpa.destroy(source_memory);
        const answer = try gpa.alloc(u8, answer_bytes);
        errdefer gpa.free(answer);
        all.* = .{
            .transport = undefined,
            .options = options,
            .place = switch (options.source) {
                .environment => .{ .setting = .AWS_ACCESS_KEY_ID },
                .web_identity => |web_identity| .{ .setting = .AWS_WEB_IDENTITY_TOKEN_FILE, .path = web_identity.token_path },
                // `load_profile` says which of the two files it is.
                .profile => .{ .setting = .AWS_SHARED_CREDENTIALS_FILE },
            },
            .source_memory = source_memory,
            .first = .{ .memory = credentials_memory[0..held_bytes] },
            .sessions = sessions,
            .credentials_memory = credentials_memory,
            .answer = answer,
        };
        try all.transport.init(gpa, io, options.endpoint, options.roots, options.crypto);
    }

    pub fn deinit(all: *Sessions, gpa: Allocator) void {
        all.transport.deinit(gpa);
        all.wipe();
        std.crypto.secureZero(u8, all.credentials_memory);
        gpa.free(all.credentials_memory);
        gpa.free(all.answer);
        gpa.destroy(all.source_memory);
        gpa.free(all.sessions);
        all.* = undefined;
    }

    /// Clears the memory that had credentials on their way to a `Held`.
    fn wipe(all: *Sessions) void {
        std.crypto.secureZero(u8, all.answer);
        std.crypto.secureZero(u8, std.mem.asBytes(all.source_memory));
    }

    /// Returns credentials that AWS confirmed for this account in this region. They are right until the next call.
    pub fn prepare(all: *Sessions, account: Account, region: []const u8) Error!*const Credentials {
        const session = all.session_of(account.id);
        const credentials = try all.credentials_of(session, account, region);
        const index = region_index(region);
        if (!session.identity.is_of_key(credentials.access_key_id)) {
            session.identity = .{};
            session.is_checked = .empty;
            // AWS confirmed the first credentials in the home region already.
            if (credentials == &all.first.credentials) {
                session.identity = all.first_identity;
                session.is_checked.set(region_index(home_of(region)));
            }
        }
        if (session.is_checked.isSet(index)) return credentials;
        try all.identify(credentials, region, all.context_of(.check, account, region), &session.identity);
        if (!std.mem.eql(u8, session.identity.arn().account, account.id)) {
            // The next call asks again.
            session.identity.access_key_id = .{};
            return all.refuse_account(account, region, session.identity.arn_text.slice());
        }
        session.is_checked.set(index);
        return credentials;
    }

    /// Returns the ARN of the identity for the account, after the same check as `prepare`.
    pub fn check(all: *Sessions, account: Account, region: []const u8) Error![]const u8 {
        _ = try all.prepare(account, region);
        return all.session_of(account.id).identity.arn_text.slice();
    }

    /// Returns the identity of the first credentials. castor asks for it in the home region of the partition of `region`.
    pub fn check_first(all: *Sessions, region: []const u8) Error!aws_identity.Arn {
        try all.load_first();
        const credentials = &all.first.credentials;
        if (!all.first_identity.is_of_key(credentials.access_key_id)) try all.identify(credentials, home_of(region), all.context_of(.first_credentials, null, null), &all.first_identity);
        return all.first_identity.arn();
    }

    /// Keeps the failure when the error has to do with the connection. Any other error stays as it is.
    pub fn explain(all: *Sessions, account: Account, region: []const u8, err: anyerror) anyerror {
        all.failure = aws_failure.from_error(all.context_of(.request, account, region), err) orelse return err;
        all.record_attempts();
        return error.ConnectionFailed;
    }

    /// Keeps the failure when AWS refused the credentials and not only the request. Returns whether it did.
    pub fn explain_answer(all: *Sessions, account: Account, region: []const u8, service_error: aws.ServiceError) bool {
        if (aws_failure.classify(.request, service_error) == .other_answer) return false;
        all.record_answer(all.context_of(.request, account, region), service_error);
        return true;
    }

    fn context_of(all: *const Sessions, step: aws_failure.Step, account: ?Account, region: ?[]const u8) Context {
        return .{
            .step = step,
            .place = all.place,
            .profile = if (all.options.source == .profile) all.options.source.profile.name else null,
            .url = all.options.endpoint.url,
            .alert = all.transport.http.alert,
            .account = account,
            .region = region,
            .role = if (account != null and account.?.role_name != null) all.role_arn.slice() else null,
        };
    }

    fn session_of(all: *Sessions, account_id: []const u8) *Session {
        for (all.sessions[0..all.sessions_len]) |*session| {
            if (std.mem.eql(u8, &session.account_id, account_id)) return session;
        }
        const index = all.sessions_len;
        all.sessions_len += 1;
        // The files cannot name more accounts.
        all.sessions[index] = .{ .account_id = account_id[0..account_id_digits].*, .role = .{ .memory = all.credentials_memory[(index + 1) * held_bytes ..][0..held_bytes] } };
        return &all.sessions[index];
    }

    fn credentials_of(all: *Sessions, session: *Session, account: Account, region: []const u8) Error!*const Credentials {
        if (account.role_name) |role_name| {
            var memory: [aws_identity.arn_bytes_max]u8 = undefined;
            // The limits of a role name are lower.
            all.role_arn.set(std.fmt.bufPrint(&memory, "arn:{t}:iam::{s}:role/{s}", .{ partition_of(region), account.id, role_name }) catch unreachable) catch unreachable;
            if (session.role.is_current(all.transport.now())) return &session.role.credentials;
        }
        return all.new_credentials(session, account, region) catch |err| {
            if (err == error.ConnectionFailed and account.role_name != null and session.role.postpone(all.transport.now())) return &session.role.credentials;
            return err;
        };
    }

    fn new_credentials(all: *Sessions, session: *Session, account: Account, region: []const u8) Error!*const Credentials {
        const arn = try all.check_first(region);
        const text = all.first_identity.arn_text.slice();
        if (arn.partition != partition_of(region)) {
            var context = all.context_of(.check, account, null);
            context.identity = text;
            all.failure = aws_failure.wrong_partition(context);
            return error.ConnectionFailed;
        }
        const role_name = account.role_name orelse return if (std.mem.eql(u8, arn.account, account.id)) &all.first.credentials else all.refuse_account(account, null, text);
        // A role can assume itself only when its trust policy says so.
        if (arn.is_session_of(account.id, role_name)) return &all.first.credentials;
        try all.assume_role(session, account, region);
        return &session.role.credentials;
    }

    /// `arn` is of the identity that the credentials have. `region` is null when no region can accept them.
    fn refuse_account(all: *Sessions, account: Account, region: ?[]const u8, arn: []const u8) Error {
        var context = all.context_of(.check, account, region);
        context.identity = arn;
        all.failure = aws_failure.wrong_account(context);
        return error.ConnectionFailed;
    }

    fn load_first(all: *Sessions) Error!void {
        // Another program can renew the credentials file at any time.
        const is_file = all.place.setting == .AWS_SHARED_CREDENTIALS_FILE;
        if (!is_file and all.first.is_current(all.transport.now())) return;
        defer all.wipe();
        all.renew_first() catch |err| {
            // The program of `credential_process` can take a minute.
            if (err == error.ConnectionFailed and all.first.postpone(all.transport.now())) return;
            return err;
        };
    }

    fn renew_first(all: *Sessions) Error!void {
        const loaded: credential_source.Loaded = switch (all.options.source) {
            .environment => |credentials| .{ .credentials = credentials },
            .profile => |profile| credential_source.load_profile(all.transport.http.io, profile, all.source_memory, all.transport.crypto.features, &all.place) catch |err| return all.fail(all.context_of(.first_credentials, null, null), err),
            .web_identity => |web_identity| return all.assume_first_role(web_identity),
        };
        all.first.set(loaded.credentials, loaded.expires_at, all.transport.now()) catch |err| return all.fail(all.context_of(.first_credentials, null, null), err);
    }

    fn assume_first_role(all: *Sessions, web_identity: credential_source.WebIdentity) Error!void {
        var context = all.context_of(.assume_role_with_web_identity, null, null);
        context.role = web_identity.role_arn;
        const token = credential_source.read_token(all.transport.http.io, web_identity, all.source_memory) catch |err| return all.fail(context, err);
        const operation: sts.AssumeRoleWithWebIdentity = .{ .role_arn = web_identity.role_arn, .role_session_name = all.options.role_session_name, .web_identity_token = token };
        defer all.transport.wipe();
        const answer = all.transport.send_web_identity(operation, all.answer) catch |err| return all.fail(context, err);
        return all.hold(&all.first, answer, context);
    }

    fn assume_role(all: *Sessions, session: *Session, account: Account, region: []const u8) Error!void {
        // A role is for all the regions of its account.
        var context = all.context_of(.assume_role, account, null);
        context.identity = all.first_identity.arn_text.slice();
        defer all.wipe();
        defer all.transport.wipe();
        const operation: sts.AssumeRole = .{ .role_arn = all.role_arn.slice(), .role_session_name = all.options.role_session_name };
        const answer = all.transport.send(&all.first.credentials, .{ .region = home_of(region) }, operation, all.answer) catch |err| return all.fail(context, err);
        return all.hold(&session.role, answer, context);
    }

    /// Keeps the credentials of an answer.
    fn hold(all: *Sessions, held: *Held, answer: anytype, context: Context) Error!void {
        const given = switch (answer) {
            .output => |output| output.credentials,
            .service_error => |service_error| {
                all.record_answer(context, service_error);
                return error.ConnectionFailed;
            },
        };
        const credentials: Credentials = .{ .access_key_id = given.access_key_id, .secret_access_key = given.secret_access_key, .session_token = given.session_token };
        const expires_at = aws.timestamp.parse(given.expiration) catch return all.fail(context, error.InvalidAnswer);
        held.set(credentials.check() catch return all.fail(context, error.InvalidAnswer), expires_at, all.transport.now()) catch |err| return all.fail(context, switch (err) {
            error.CredentialsTooLong => error.InvalidAnswer,
            error.CredentialsExpired => error.GivenCredentialsExpired,
        });
    }

    /// Asks AWS for the identity of the credentials.
    fn identify(all: *Sessions, credentials: *const Credentials, region: []const u8, context: Context, identity: *Identity) Error!void {
        const answer = all.transport.send(credentials, .{ .region = region }, sts.GetCallerIdentity{}, all.answer) catch |err| return all.fail(context, err);
        const output = switch (answer) {
            .output => |output| output,
            .service_error => |service_error| return all.refuse_identity(region, context, service_error),
        };
        // castor prints the ARN.
        if (has_credential(output.arn, credentials)) return all.fail(context, error.InvalidAnswer);
        identity.set(credentials.access_key_id, output.account, output.arn) catch |err| return all.fail(context, err);
    }

    /// A region that the account has not enabled refuses the credentials with the code of wrong ones. AWS accepted them in the home
    /// region before that, or gave them there.
    fn refuse_identity(all: *Sessions, region: []const u8, context: Context, service_error: aws.ServiceError) Error {
        all.record_answer(context, service_error);
        if (context.step != .check or all.failure.reason != .credentials_refused or std.mem.eql(u8, region, home_of(region))) return error.ConnectionFailed;
        const detail = all.failure.detail;
        all.failure = aws_failure.region_refused(context);
        all.failure.detail = detail;
        return error.ConnectionFailed;
    }

    fn record_answer(all: *Sessions, context: Context, service_error: aws.ServiceError) void {
        var detail: std.Io.Writer = .fixed(&all.failure_memory);
        // A text that does not fit loses its end.
        if (service_error.code.len > 0) {
            detail.print("{s}: {s}", .{ service_error.code, service_error.message }) catch {};
        } else detail.print("the status {d}", .{service_error.status}) catch {};
        all.failure = aws_failure.from_service(context, service_error, detail.buffered());
        all.record_attempts();
    }

    /// Says how many times castor sent the last request. Only a request fails for these reasons.
    fn record_attempts(all: *Sessions) void {
        switch (all.failure.reason) {
            .no_network, .throttled, .service_unavailable => {},
            else => return,
        }
        const last = all.transport.pacer.last_request;
        if (last.attempts < 2) return;
        all.failure.operation = last.operation;
        all.failure.attempts = last.attempts;
    }

    fn fail(all: *Sessions, context: Context, err: anyerror) Error {
        if (err == error.Canceled) return error.Canceled;
        // The context can be older than the request.
        var now = context;
        now.alert = all.transport.http.alert;
        all.failure = aws_failure.from_error(now, err) orelse aws_failure.unreadable_answer(context);
        all.record_attempts();
        return error.ConnectionFailed;
    }
};

/// Whether an ARN has a part of a secret. The access key ID is no secret, and some emulators take the account ID for it. A short
/// value is one for an emulator, such as `test`, and a role can have that name.
fn has_credential(arn: []const u8, credentials: *const Credentials) bool {
    for ([_][]const u8{ credentials.secret_access_key, credentials.session_token }) |secret| {
        if (secret.len >= secret_filter.part_characters and secret_filter.has_secret(arn, &.{secret})) return true;
    }
    return false;
}

/// `name` is one of the list, as each region of the files is.
fn region_index(name: []const u8) usize {
    for (regions, 0..) |region, index| if (std.mem.eql(u8, region.name, name)) return index;
    unreachable;
}

fn partition_of(region: []const u8) aws.region.Partition {
    return regions[region_index(region)].partition;
}

/// A region that each account of the partition has.
fn home_of(region: []const u8) []const u8 {
    return aws.endpoint.home_region(partition_of(region));
}

test "castor renews credentials before they expire, and not for each request" {
    var memory: [32]u8 = undefined;
    var held: Held = .{ .memory = &memory };
    const credentials: Credentials = .{ .access_key_id = "ASIAEXAMPLE", .secret_access_key = "b", .session_token = "c" };
    try std.testing.expect(!held.is_current(0));
    try held.set(credentials, 3600, 0);
    try std.testing.expect(held.is_current(3600 - renewal_seconds - 1) and !held.is_current(3600 - renewal_seconds));
    // A program that keeps its credentials prints them again until they expire.
    try held.set(credentials, 100, 0);
    try std.testing.expect(held.is_current(59) and !held.is_current(60));
    try held.set(credentials, 30, 0);
    try std.testing.expect(held.is_current(29) and !held.is_current(30));
    try held.set(credentials, null, 0);
    try std.testing.expect(held.is_current(std.math.maxInt(i64)));
    try std.testing.expectError(error.CredentialsExpired, held.set(credentials, 10, 10));
    try std.testing.expectError(error.CredentialsTooLong, held.set(.{ .access_key_id = "a" ** 33, .secret_access_key = "", .session_token = "" }, null, 0));
    // The old credentials can still be right.
    try std.testing.expect(held.is_loaded);
    try std.testing.expectEqualStrings("ASIAEXAMPLE", held.credentials.access_key_id);
}

test "credentials that castor cannot renew stay in use until they expire" {
    var memory: [32]u8 = undefined;
    var held: Held = .{ .memory = &memory };
    const credentials: Credentials = .{ .access_key_id = "ASIAEXAMPLE", .secret_access_key = "b", .session_token = "c" };
    try std.testing.expect(!held.postpone(0));
    try held.set(credentials, 100, 0);
    try std.testing.expect(held.postpone(70) and held.is_current(99) and !held.is_current(100));
    try std.testing.expect(!held.postpone(100));
    // Nothing says whether these are still right.
    try held.set(credentials, null, 0);
    try std.testing.expect(!held.postpone(0));
}
