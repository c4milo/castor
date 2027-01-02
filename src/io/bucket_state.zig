//! Keeps the state of a project in an S3 bucket. castor.state_lock has the rules of the lock, and this file has the clock and the requests.
//!
//! Each write has a condition: the object must be the one that castor read or wrote last. So a run that lost the lock changes nothing.
const std = @import("std");
const aws_client = @import("aws_client.zig");
const aws_sessions = @import("aws_sessions.zig");
const bucket_client = @import("bucket_client.zig");
const castor = @import("castor");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const BucketClient = bucket_client.BucketClient;
const EntityTag = bucket_client.EntityTag;
const Io = std.Io;
const limits = castor.limits;
const open_creates = castor.open_creates;
const state_lock = castor.state_lock;

/// The attempts of one write, and the wait before each next one.
const attempts_max = 3;
const attempt_pause_ms = 500;
/// How long castor waits after a renewal that failed. Without it, each request to AWS would wait for a bucket that does not answer.
const renewal_pause_ms = 10_000;

pub const Error = bucket_client.Error || castor.open_creates.OpenCreates.InitError || aws_sessions.Error || error{
    /// Another run has the lock.
    Locked,
};

/// It must not move after `open`.
pub const BucketState = struct {
    /// For memory that lives as long as the state.
    arena: Allocator,
    gpa: Allocator,
    io: Io,
    sessions: *aws_sessions.Sessions,
    account: castor.AwsAccount,
    client: BucketClient,
    lock_key: []const u8,
    creates_key: []const u8,
    held: state_lock.Held,
    lock_etag: ?EntityTag = null,
    creates_etag: ?EntityTag = null,
    /// What an earlier run left in `creates.json`.
    creates_text: []const u8 = "",
    /// Whether another run took the lock, or a person deleted the state.
    is_lost: bool = false,
    /// Why the last write of `creates.json` failed.
    write_error: ?Error = null,
    next_renewal_ms: u64 = 0,

    pub const Options = struct {
        /// For memory that lives as long as the state.
        arena: Allocator,
        gpa: Allocator,
        io: Io,
        crypto: stdx.crypto.Context,
        /// It must live as long as the state.
        aws: *aws_client.AwsClient,
        account: castor.AwsAccount,
        region: []const u8,
        bucket: []const u8,
        prefix: []const u8,
        project: []const u8,
        /// Another one in each run.
        run: state_lock.RunId,
    };

    /// Sends nothing yet. The files can run again while castor has the state, so it copies what comes from them.
    pub fn init(state: *BucketState, options: Options) Allocator.Error!void {
        const arena = options.arena;
        const account: castor.AwsAccount = .{
            .name = try arena.dupe(u8, options.account.name),
            .id = try arena.dupe(u8, options.account.id),
            .role_name = if (options.account.role_name) |name| try arena.dupe(u8, name) else null,
        };
        state.* = .{
            .arena = arena,
            .gpa = options.gpa,
            .io = options.io,
            .sessions = &options.aws.sessions,
            .account = account,
            .client = undefined,
            .lock_key = try std.fmt.allocPrint(arena, "{s}/projects/{s}/lock", .{ options.prefix, options.project }),
            .creates_key = try std.fmt.allocPrint(arena, "{s}/projects/{s}/creates.json", .{ options.prefix, options.project }),
            .held = .{ .run = options.run, .renewed_ms = 0 },
        };
        state.client.init(options.io, options.aws.sessions.transport.network, options.crypto, .{
            .endpoint = state.sessions.options.endpoint,
            .bucket = try arena.dupe(u8, options.bucket),
            .region = try arena.dupe(u8, options.region),
            .owner = account.id,
            .body = try arena.alloc(u8, limits.state_bytes_max),
        });
    }

    /// Closes the connection. It does not free the lock.
    pub fn deinit(state: *BucketState) void {
        state.client.deinit();
        state.* = undefined;
    }

    /// Takes the lock, and reads the state. `on_wait` runs once when castor must look whether another run still works, which can take
    /// some minutes. After an error, castor has tried to free the lock. If that failed, the next run waits until the lock is old.
    pub fn open(state: *BucketState, on_wait: anytype) Error!void {
        try state.update_credentials();
        var watch: state_lock.Watch = .{};
        for (0..attempts_max) |_| {
            state.lock_etag = try state.wait_for_lock(&watch, on_wait);
            if (try state.take_lock()) break;
        } else return error.Locked;
        errdefer state.free() catch {};
        try state.claim_creates();
    }

    /// Returns the entity tag of the lock when castor can take it, or null when the bucket has none.
    fn wait_for_lock(state: *BucketState, watch: *state_lock.Watch, on_wait: anytype) Error!?EntityTag {
        while (true) {
            const asked_ms = state.now_ms();
            const found = try state.find(state.lock_key);
            const lock = if (found) |object| try state_lock.Lock.parse(state.gpa, object.text) else null;
            const is_first = watch.seen == null;
            switch (watch.next(lock, asked_ms, state.now_ms())) {
                .take => return if (found) |object| object.etag else null,
                .busy => return error.Locked,
                .wait_ms => |wait_ms| {
                    if (is_first) on_wait.run();
                    try state.io.sleep(.fromMilliseconds(@intCast(wait_ms)), .awake);
                    // The wait can be longer than the rest of their time.
                    try state.update_credentials();
                },
            }
        }
    }

    /// Returns false when another run was faster.
    fn take_lock(state: *BucketState) Error!bool {
        state.write_lock(.taken, attempts_max) catch |err| {
            if (err != error.Locked) {
                // The bucket can have the lock without an answer. The first attempt then only finds that out, and the second one frees it.
                state.write_lock(.free, 2) catch {};
                return err;
            }
            state.is_lost = false;
            return false;
        };
        return true;
    }

    /// Lets the next run start at once. Without it, that run waits some minutes.
    pub fn free(state: *BucketState) Error!void {
        if (!state.is_lost) try state.write_lock(.free, attempts_max);
    }

    /// Writes the lock again when it is time. castor calls it before each request to AWS. After a failure, it tries again later, and sends
    /// no create when that takes too long.
    pub fn renew_if_due(state: *BucketState) void {
        const now = state.now_ms();
        if (state.is_lost or !state.held.is_due(now) or now < state.next_renewal_ms) return;
        // From the end of the renewal, because a bucket that does not answer can take longer than the pause.
        defer state.next_renewal_ms = state.now_ms() + renewal_pause_ms;
        state.update_credentials() catch return;
        // The server can have closed the connection since the last renewal, and then the first attempt fails.
        state.write_lock(.taken, 2) catch {};
    }

    pub fn store(state: *BucketState) open_creates.Store {
        return .{ .context = state, .write = write_erased, .now_s = now_s_erased, .help = help_erased, .run = &state.held.run };
    }

    pub fn now_s(state: *const BucketState) u64 {
        return state.client.now_s();
    }

    fn write_erased(context: *anyopaque, text: []const u8) error{StateNotWritten}!void {
        const state: *BucketState = @ptrCast(@alignCast(context));
        state.write_error = null;
        state.write_creates(text) catch |err| {
            state.write_error = err;
            return error.StateNotWritten;
        };
    }

    fn now_s_erased(context: *anyopaque) u64 {
        const state: *const BucketState = @ptrCast(@alignCast(context));
        return state.now_s();
    }

    fn help_erased(context: *anyopaque) []const u8 {
        const state: *BucketState = @ptrCast(@alignCast(context));
        if (state.is_lost) return "Another castor apply took the lock of the project, or someone deleted the state. Run castor apply again when no other one works";
        if ((state.write_error orelse error.NoAnswer) == error.Refused) return state.refusal_text() catch "S3 refused a write of the state";
        return "The bucket of the state gave no answer in time. Look at the connection to it, and run castor apply again";
    }

    fn refusal_text(state: *BucketState) error{ OutOfMemory, WriteFailed }![]const u8 {
        var text: Io.Writer.Allocating = .init(state.arena);
        try state.write_refusal(&text.writer);
        return text.toOwnedSlice();
    }

    /// Says what S3 refused, and what a person can do.
    pub fn write_refusal(state: *const BucketState, writer: *Io.Writer) Io.Writer.Error!void {
        const refusal = &state.client.refusal;
        try writer.print("S3 refused the bucket {s} of the state with the status {d}", .{ state.client.bucket, refusal.status });
        if (refusal.code().len > 0) try writer.print(" and {s}", .{refusal.code()});
        try writer.writeAll(advice(refusal.status, refusal.code()));
    }

    /// The caller can be in the middle of a request to AWS, so this does not ask for new credentials.
    fn write_creates(state: *BucketState, text: []const u8) Error!void {
        try state.hold_lock();
        try state.write(state.creates_key, &state.creates_etag, text, attempts_max);
        // The write can have taken a long time.
        if (!state.held.can_create(state.now_ms())) return error.NoAnswer;
    }

    /// Makes sure that no other run can have taken the lock yet.
    fn hold_lock(state: *BucketState) Error!void {
        if (state.is_lost) return error.Locked;
        var renewal_error: Error = error.NoAnswer;
        if (state.held.is_due(state.now_ms())) state.write_lock(.taken, attempts_max) catch |err| {
            if (err == error.Locked) return err;
            renewal_error = err;
        };
        if (!state.held.can_create(state.now_ms())) return renewal_error;
    }

    /// Writes the lock of this run again, or frees it.
    fn write_lock(state: *BucketState, status: enum { taken, free }, attempts: usize) Error!void {
        const sent_ms = state.now_ms();
        state.held.renewal += 1;
        var buffer: [state_lock.text_bytes_max]u8 = undefined;
        try state.write(state.lock_key, &state.lock_etag, state.held.lock(status == .free).write(&buffer), attempts);
        state.held.renewed_ms = sent_ms;
    }

    /// Makes `creates.json` one of this run. From then on, the bucket refuses each write of an earlier run.
    /// `open` calls it. It is public for the tests.
    pub fn claim_creates(state: *BucketState) Error!void {
        const buffer = try state.gpa.alloc(u8, limits.state_bytes_max);
        defer state.gpa.free(buffer);
        for (0..attempts_max) |_| {
            const text = try state.claim_once(buffer) orelse continue;
            state.creates_text = try state.arena.dupe(u8, text);
            return;
        }
        return error.Locked;
    }

    /// Returns the new text, or null when the old run wrote the object after castor read it. castor needs what it wrote, and must read it again.
    fn claim_once(state: *BucketState, buffer: []u8) Error!?[]const u8 {
        const found = try state.find(state.creates_key);
        state.creates_etag = if (found) |object| object.etag else null;
        const text = try open_creates.with_run(state.gpa, buffer, if (found) |object| object.text else "", &state.held.run);
        // Without this, a run that lost its lock could take the object from the run that has it.
        try state.hold_lock();
        state.write(state.creates_key, &state.creates_etag, text, attempts_max) catch |err| {
            if (err != error.Locked) return err;
            state.is_lost = false;
            return null;
        };
        return text;
    }

    /// Reads an object, in a few attempts. Null when the bucket has none.
    fn find(state: *BucketState, key: []const u8) Error!?bucket_client.Object {
        for (0..attempts_max) |attempt| {
            if (attempt > 0) try state.pause();
            return state.client.get(key) catch |err| switch (err) {
                error.NoAnswer => continue,
                error.NoObject => null,
                else => err,
            };
        }
        return error.NoAnswer;
    }

    /// Writes an object of this run. `etag` is of the version that castor knows, or null when there is no object yet. A write without an
    /// answer can have worked, so castor then looks at the object. `error.Locked`: another run wrote it.
    fn write(state: *BucketState, key: []const u8, etag: *?EntityTag, text: []const u8, attempts: usize) Error!void {
        for (0..attempts) |attempt| {
            if (attempt > 0) try state.pause();
            etag.* = state.client.put(key, text, if (etag.*) |*known| .{ .matches = known.slice() } else .absent) catch |err| switch (err) {
                error.NoAnswer, error.Changed, error.NoObject => {
                    if (try state.find_written(key, etag, text)) return;
                    continue;
                },
                else => return err,
            };
            return;
        }
        return error.NoAnswer;
    }

    /// Returns whether the object has the text already. False means that another attempt can work.
    fn find_written(state: *BucketState, key: []const u8, etag: *?EntityTag, text: []const u8) Error!bool {
        const found = state.client.get(key) catch |err| switch (err) {
            error.NoAnswer => return false,
            error.NoObject => return if (etag.* == null) false else state.lose(),
            else => return err,
        };
        const is_written = std.mem.eql(u8, found.text, text);
        const is_same = if (etag.*) |*known| std.mem.eql(u8, known.slice(), found.etag.slice()) else false;
        // An earlier write of this run can have worked without an answer.
        if (!is_written and !is_same and !state.is_own(key, found.text)) return state.lose();
        etag.* = found.etag;
        return is_written;
    }

    fn is_own(state: *const BucketState, key: []const u8, text: []const u8) bool {
        if (key.ptr == state.creates_key.ptr) return open_creates.is_of_run(state.gpa, text, &state.held.run);
        return state.held.is_own(state_lock.Lock.parse(state.gpa, text) catch return false);
    }

    fn lose(state: *BucketState) error{Locked} {
        state.is_lost = true;
        return error.Locked;
    }

    fn update_credentials(state: *BucketState) aws_sessions.Error!void {
        // The sessions keep the address, and put new credentials there.
        state.client.credentials = try state.sessions.prepare(state.account, state.client.region);
    }

    fn pause(state: *BucketState) Io.Cancelable!void {
        try state.io.sleep(.fromMilliseconds(attempt_pause_ms), .awake);
    }

    /// This clock also counts while the computer sleeps, when another run can take the lock.
    fn now_ms(state: *const BucketState) u64 {
        return @intCast(@max(0, Io.Clock.boot.now(state.io).toMilliseconds()));
    }
};

test {
    _ = @import("bucket_state_test.zig");
}

/// What a person can do when S3 refuses a request of the state.
fn advice(status: u16, code: []const u8) []const u8 {
    for ([_]struct { []const u8, []const u8 }{
        .{ "ExpiredToken", ". The credentials have expired, so get new ones" },
        .{ "RequestTimeTooSkewed", ". The clock of this computer is wrong" },
        .{ "AuthorizationHeaderMalformed", wrong_region },
    }) |known| if (std.mem.eql(u8, code, known[0])) return known[1];
    if (std.mem.startsWith(u8, code, "KMS.")) return ". Look at the KMS key of the bucket";
    return switch (status) {
        301, 307 => wrong_region,
        403 => ". The bucket must belong to the account of its region, and castor needs s3:GetObject, s3:PutObject and s3:ListBucket for it. If a KMS key encrypts the bucket, castor also needs kms:GenerateDataKey and kms:Decrypt for the key",
        404 => ". castor does not create this bucket, so create it first",
        else => "",
    };
}

const wrong_region = ". Check that the bucket is in the region of aws.StateBucket";

test "the advice for each refusal of S3" {
    for ([_]struct { u16, []const u8, []const u8 }{
        .{ 400, "AuthorizationHeaderMalformed", "region of aws.StateBucket" },
        .{ 301, "", "region of aws.StateBucket" },
        .{ 400, "ExpiredToken", "get new ones" },
        .{ 403, "RequestTimeTooSkewed", "clock" },
        .{ 400, "KMS.DisabledException", "KMS key" },
        .{ 403, "AccessDenied", "kms:GenerateDataKey" },
        .{ 404, "NoSuchBucket", "create it first" },
    }) |case| try std.testing.expect(std.mem.find(u8, advice(case[0], case[1]), case[2]) != null);
    for ([_][]const u8{ "InvalidRequest", "InvalidToken" }) |code| try std.testing.expectEqualStrings("", advice(400, code));
}
