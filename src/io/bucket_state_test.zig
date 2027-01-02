//! Tests the state in a bucket with a server on this computer, which keeps the objects, and loses requests and answers.
const std = @import("std");
const aws_client = @import("aws_client.zig");
const aws_client_test = @import("aws_client_test.zig");
const BucketState = @import("bucket_state.zig").BucketState;
const castor = @import("castor");
const Network = @import("network.zig").Network;
const stdx = @import("stdx");

const Io = std.Io;
const state_lock = castor.state_lock;
const testing = std.testing;

const lock_key = "castor/projects/shop/lock";
const creates_key = "castor/projects/shop/creates.json";
const owner = aws_client_test.no_role.id;

const Stored = struct {
    memory: [1024]u8 = undefined,
    len: usize = 0,
    /// 0 when there is no object.
    version: u32 = 0,

    fn put(stored: *Stored, body: []const u8) void {
        // As at S3, the same content has the same tag.
        stored.version = std.hash.Crc32.hash(body) | 1;
        @memcpy(stored.memory[0..body.len], body);
        stored.len = body.len;
    }

    fn text(stored: *const Stored) []const u8 {
        return stored.memory[0..stored.len];
    }
};

const Loss = enum { none, request, answer };

/// What the server does next. The test changes it only between two requests.
const Bucket = struct {
    lock: Stored = .{},
    creates: Stored = .{},
    /// For the next write.
    loss: Loss = .none,
    /// The server takes a write of the lock, but sends no answer until a write frees it.
    no_answer_until_free: bool = false,
    is_silent: bool = false,
    /// How long the server holds a connection before it closes it without an answer.
    delay_ms: i64 = 0,
    /// Another run writes this lock directly before the next write arrives.
    other_lock: ?[]const u8 = null,
    /// The old run writes these creates directly before the next write of `creates.json` arrives.
    late_creates: ?[]const u8 = null,
    owner: []const u8 = owner,
    /// Whether a person took the permission to write away.
    is_read_only: bool = false,
    /// The server refuses requests with this access key.
    expired_access_key_id: ?[]const u8 = null,
    puts: usize = 0,

    const Request = struct { method: std.http.Method, access_key_id: []const u8, key: []const u8, body: []const u8, if_match: ?[]const u8, is_new: bool, owner: []const u8 };

    const Reply = struct { status: std.http.Status, tag: u32 = 0, body: []const u8 = "" };

    fn answer(bucket: *Bucket, request: Request) ?Reply {
        const reply = bucket.do(request);
        if (request.method == .PUT) bucket.is_silent = bucket.no_answer_until_free and std.mem.find(u8, request.body, "\"is_free\":false") != null;
        return if (bucket.is_silent) null else reply;
    }

    fn do(bucket: *Bucket, request: Request) ?Reply {
        if (bucket.expired_access_key_id) |expired| if (std.mem.eql(u8, request.access_key_id, expired)) return .{ .status = .bad_request, .body = "<Error><Code>ExpiredToken</Code></Error>" };
        if (!std.mem.eql(u8, request.owner, bucket.owner)) return .{ .status = .forbidden, .body = "<Error><Code>AccessDenied</Code></Error>" };
        const stored = if (std.mem.eql(u8, request.key, lock_key)) &bucket.lock else if (std.mem.eql(u8, request.key, creates_key)) &bucket.creates else return .{ .status = .bad_request };
        if (request.method == .GET) {
            if (stored.version == 0) return .{ .status = .not_found, .body = "<Error><Code>NoSuchKey</Code></Error>" };
            return .{ .status = .ok, .tag = stored.version, .body = stored.text() };
        }
        bucket.puts += 1;
        if (bucket.is_read_only) return .{ .status = .forbidden, .body = "<Error><Code>AccessDenied</Code></Error>" };
        bucket.write_of_others(stored);
        const loss = bucket.loss;
        bucket.loss = .none;
        if (loss == .request) return null;
        if (!is_allowed(stored, request)) return .{ .status = .precondition_failed };
        stored.put(request.body);
        return if (loss == .answer) null else .{ .status = .ok, .tag = stored.version };
    }

    fn write_of_others(bucket: *Bucket, stored: *const Stored) void {
        if (bucket.other_lock) |text| bucket.lock.put(text);
        bucket.other_lock = null;
        if (stored != &bucket.creates) return;
        if (bucket.late_creates) |text| bucket.creates.put(text);
        bucket.late_creates = null;
    }

    fn is_allowed(stored: *const Stored, request: Request) bool {
        if (request.is_new) return stored.version == 0;
        var buffer: [16]u8 = undefined;
        return stored.version != 0 and std.mem.eql(u8, request.if_match orelse return false, tag_text(&buffer, stored.version));
    }
};

fn tag_text(buffer: *[16]u8, version: u32) []const u8 {
    return std.fmt.bufPrint(buffer, "\"{x}\"", .{version}) catch unreachable;
}

fn serve(io: Io, server: *Io.net.Server, bucket: *Bucket) !void {
    while (true) {
        var stream = try server.accept(io);
        defer stream.close(io);
        serve_one(io, &stream, bucket) catch |err| if (err == error.Canceled) return err;
    }
}

fn serve_one(io: Io, stream: *Io.net.Stream, bucket: *Bucket) !void {
    var read_buffer: [8192]u8 = undefined;
    var write_buffer: [2048]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    var writer = stream.writer(io, &write_buffer);
    var http: std.http.Server = .init(&reader.interface, &writer.interface);
    var request = try http.receiveHead();
    var memory: [4][128]u8 = undefined;
    var asked: Bucket.Request = .{ .method = request.head.method, .access_key_id = "", .key = undefined, .body = "", .if_match = null, .is_new = false, .owner = "" };
    asked.key = copy(&memory[2], request.head.target[1..]);
    var headers = request.iterateHeaders();
    while (headers.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, "if-match")) asked.if_match = copy(&memory[0], header.value);
        if (std.ascii.eqlIgnoreCase(header.name, "if-none-match")) asked.is_new = std.mem.eql(u8, header.value, "*");
        if (std.ascii.eqlIgnoreCase(header.name, "authorization")) asked.access_key_id = copy(&memory[3], access_key_id_of(header.value));
        if (std.ascii.eqlIgnoreCase(header.name, "x-amz-expected-bucket-owner")) asked.owner = copy(&memory[1], header.value);
    }
    var body: [2048]u8 = undefined;
    const length: usize = @intCast(request.head.content_length orelse 0);
    if (length > 0) try (try request.readerExpectContinue(&.{})).readSliceAll(body[0..length]);
    if (request.head.method == .POST) return request.respond(aws_client_test.identity(owner, "assumed-role/castor/castor").body, .{ .keep_alive = false });
    asked.body = body[0..length];
    const reply = bucket.answer(asked) orelse return io.sleep(.fromMilliseconds(bucket.delay_ms), .awake);
    var tag: [16]u8 = undefined;
    // The clock of S3 is far ahead of the one of this computer.
    const extra = [_]std.http.Header{ .{ .name = "etag", .value = tag_text(&tag, reply.tag) }, .{ .name = "date", .value = "Fri, 01 Jan 2100 20:00:00 GMT" } };
    try request.respond(reply.body, .{ .status = reply.status, .keep_alive = false, .extra_headers = &extra });
}

fn access_key_id_of(authorization: []const u8) []const u8 {
    const credential = std.mem.cutPrefix(u8, authorization, "AWS4-HMAC-SHA256 Credential=") orelse return "";
    return std.mem.sliceTo(credential, '/');
}

fn copy(memory: []u8, text: []const u8) []const u8 {
    @memcpy(memory[0..text.len], text);
    return memory[0..text.len];
}

const Fixture = struct {
    server: Io.net.Server,
    bucket: Bucket = .{},
    served: Io.Future(@typeInfo(@TypeOf(serve)).@"fn".return_type.?),
    client: aws_client.AwsClient,
    /// For the run `b`, because two runs are two processes, and each has its own event loop.
    other_network: *Network,
    url: [64]u8 = undefined,
    arena: std.heap.ArenaAllocator,
    waits: usize = 0,

    fn init(fixture: *Fixture) !void {
        const io = testing.io;
        var address: Io.net.IpAddress = try .parse("127.0.0.1", 0);
        fixture.* = .{ .server = try address.listen(io, .{}), .served = undefined, .client = undefined, .other_network = undefined, .arena = .init(testing.allocator) };
        errdefer fixture.server.deinit(io);
        const random: std.Random.IoSource = .{ .io = io };
        try fixture.client.init(testing.allocator, io, .{
            .endpoint = try .parse(try std.fmt.bufPrint(&fixture.url, "http://127.0.0.1:{d}", .{fixture.server.socket.address.getPort()})),
            .source = aws_client_test.first,
            .role_session_name = "run-42",
            .crypto = stdx.crypto.init(.detect(), random.interface()),
        });
        errdefer fixture.client.deinit(testing.allocator);
        fixture.other_network = try .create(testing.allocator, io);
        errdefer fixture.other_network.destroy(testing.allocator);
        fixture.served = try io.concurrent(serve, .{ io, &fixture.server, &fixture.bucket });
    }

    fn deinit(fixture: *Fixture) void {
        fixture.served.cancel(testing.io) catch {};
        fixture.other_network.destroy(testing.allocator);
        fixture.client.deinit(testing.allocator);
        fixture.server.deinit(testing.io);
        fixture.arena.deinit();
    }

    /// A run of castor, which does not have the lock yet.
    fn start(fixture: *Fixture, state: *BucketState, letter: u8) !void {
        try state.init(.{
            .arena = fixture.arena.allocator(),
            .gpa = testing.allocator,
            .io = testing.io,
            .crypto = fixture.client.sessions.options.crypto,
            .aws = &fixture.client,
            .account = aws_client_test.no_role,
            .region = "us-east-1",
            .bucket = "acme-infrastructure",
            .prefix = "castor",
            .project = "shop",
            .run = @splat(letter),
        });
        if (letter == 'b') state.client.http.network = fixture.other_network;
    }

    pub fn run(fixture: *Fixture) void {
        fixture.waits += 1;
    }

    fn open(fixture: *Fixture, state: *BucketState) !void {
        try state.open(fixture);
    }

    fn lock(fixture: *Fixture) !state_lock.Lock {
        return .parse(testing.allocator, fixture.bucket.lock.text());
    }
};

fn lock_of(buffer: *[state_lock.text_bytes_max]u8, letter: u8, renewal: u64) []const u8 {
    const run: state_lock.RunId = @splat(letter);
    return (state_lock.Lock{ .run = run, .renewal = renewal }).write(buffer);
}

fn write(state: *BucketState, text: []const u8) !void {
    const store = state.store();
    try store.write(store.context, text);
}

/// What `OpenCreates` writes for the run, with one create.
fn creates_of(comptime run: []const u8) []const u8 {
    return "{\"format\":1,\"run\":\"" ++ run ** 32 ++ "\",\"open_creates\":[{\"resource\":\"aws.vpc web\",\"account\":\"222222222222\",\"region\":\"us-east-1\",\"sent_at\":7}]}";
}

test "a run takes the lock, frees it, and leaves its creates to the next run" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var first: BucketState = undefined;
    try fixture.start(&first, 'a');
    defer first.deinit();
    try fixture.open(&first);
    try testing.expect(!(try fixture.lock()).is_free);
    try write(&first, creates_of("a"));
    try first.free();
    try testing.expect((try fixture.lock()).is_free);

    var second: BucketState = undefined;
    try fixture.start(&second, 'b');
    defer second.deinit();
    try fixture.open(&second);
    try testing.expect(std.mem.find(u8, second.creates_text, "aws.vpc web") != null);
    try testing.expectEqual(0, fixture.waits);
    // The time is that of the bucket.
    try testing.expect(second.now_s() > 4_000_000_000);
}

test "a write whose request or answer is lost still works" {
    for ([_]Loss{ .request, .answer }) |loss| {
        var fixture: Fixture = undefined;
        try fixture.init();
        defer fixture.deinit();
        fixture.bucket.loss = loss;
        var state: BucketState = undefined;
        try fixture.start(&state, 'a');
        defer state.deinit();
        try fixture.open(&state);
        fixture.bucket.loss = loss;
        try write(&state, creates_of("a"));
        try testing.expectEqualStrings(creates_of("a"), fixture.bucket.creates.text());
        fixture.bucket.loss = loss;
        try state.free();
        try testing.expect((try fixture.lock()).is_free);
        try testing.expect(!state.is_lost);
    }
}

test "a run that lost its lock writes nothing more" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var old: BucketState = undefined;
    try fixture.start(&old, 'a');
    defer old.deinit();
    try fixture.open(&old);
    // Removes the lock, so that the next run takes it without the wait of 5 minutes.
    fixture.bucket.lock.version = 0;
    var new: BucketState = undefined;
    try fixture.start(&new, 'b');
    defer new.deinit();
    try fixture.open(&new);
    const claimed = try testing.allocator.dupe(u8, fixture.bucket.creates.text());
    defer testing.allocator.free(claimed);
    // The old run does not know it yet.
    try testing.expectError(error.StateNotWritten, write(&old, creates_of("a")));
    try testing.expect(old.is_lost);
    const puts = fixture.bucket.puts;
    try testing.expectError(error.StateNotWritten, write(&old, creates_of("a")));
    old.held.renewed_ms = 0;
    old.renew_if_due();
    try old.free();
    try testing.expectEqual(puts, fixture.bucket.puts);
    try testing.expectEqualStrings(claimed, fixture.bucket.creates.text());
    try testing.expect(!(try fixture.lock()).is_free);
    try write(&new, creates_of("b"));
}

test "a lock that castor took without an answer does not stay" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.bucket.no_answer_until_free = true;
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try testing.expectError(error.NoAnswer, fixture.open(&state));
    const lock = try fixture.lock();
    try testing.expect(lock.is_free and state.held.is_own(lock));
}

test "the help for a create that castor did not send has the cause" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try fixture.open(&state);
    const store = state.store();
    fixture.bucket.is_read_only = true;
    try testing.expectError(error.StateNotWritten, write(&state, creates_of("a")));
    try testing.expect(std.mem.find(u8, store.help(store.context), "with the status 403 and AccessDenied") != null);
    // The renewal fails first, and has the same cause.
    state.held.renewed_ms = 0;
    try testing.expectError(error.StateNotWritten, write(&state, creates_of("a")));
    try testing.expect(std.mem.find(u8, store.help(store.context), "AccessDenied") != null);
    state.write_error = error.NoAnswer;
    try testing.expect(std.mem.find(u8, store.help(store.context), "no answer in time") != null);
    fixture.bucket.is_read_only = false;
    try write(&state, creates_of("a"));
}

test "a renewal without an answer does not lose the lock" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try fixture.open(&state);
    const puts = fixture.bucket.puts;
    state.renew_if_due();
    try testing.expectEqual(puts, fixture.bucket.puts);
    for ([_]Loss{ .none, .request, .answer }) |loss| {
        state.held.renewed_ms = 0;
        state.next_renewal_ms = 0;
        fixture.bucket.loss = loss;
        const renewal = state.held.renewal;
        state.renew_if_due();
        try testing.expectEqual(renewal + 1, (try fixture.lock()).renewal);
        try testing.expect(state.held.renewed_ms > 0 and !state.is_lost);
    }
    // castor knows only an old version of its own lock.
    var buffer: [state_lock.text_bytes_max]u8 = undefined;
    fixture.bucket.lock.put(lock_of(&buffer, 'a', 1_000));
    state.held.renewed_ms = 0;
    state.next_renewal_ms = 0;
    state.renew_if_due();
    try testing.expect(state.held.renewed_ms > 0 and !state.is_lost);
}

test "the pause after a renewal without an answer starts at its end" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try fixture.open(&state);
    fixture.bucket.no_answer_until_free = true;
    fixture.bucket.delay_ms = 50;
    state.held.renewed_ms = 0;
    const started_ms: u64 = @intCast(Io.Clock.boot.now(testing.io).toMilliseconds());
    state.renew_if_due();
    try testing.expectEqual(0, state.held.renewed_ms);
    try testing.expect(state.next_renewal_ms >= started_ms + 10_000 + 50);
    const puts = fixture.bucket.puts;
    state.renew_if_due();
    try testing.expectEqual(puts, fixture.bucket.puts);
}

fn sleep_not(_: ?*anyopaque, _: Io.Timeout) Io.Cancelable!void {}

test "castor gets new credentials while it waits for a lock" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var buffer: [state_lock.text_bytes_max]u8 = undefined;
    fixture.bucket.lock.put(lock_of(&buffer, 'b', 1));
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    var vtable = testing.io.vtable.*;
    vtable.sleep = sleep_not;
    state.io = .{ .userdata = testing.io.userdata, .vtable = &vtable };

    // The first credentials expire during the wait, and the other run frees its lock.
    const Expiry = struct {
        fixture: *Fixture,

        pub fn run(expiry: @This()) void {
            const sessions = &expiry.fixture.client.sessions;
            sessions.options.source = .{ .environment = .{ .access_key_id = "ASIASECOND", .secret_access_key = "example-secret", .session_token = "example-token" } };
            sessions.first.renew_at = 0;
            expiry.fixture.bucket.expired_access_key_id = "ASIAFIRST";
            var text: [state_lock.text_bytes_max]u8 = undefined;
            expiry.fixture.bucket.lock.put((state_lock.Lock{ .run = @splat('b'), .renewal = 1, .is_free = true }).write(&text));
        }
    };
    try state.open(Expiry{ .fixture = &fixture });
    try testing.expectEqualStrings("ASIASECOND", state.client.credentials.access_key_id);
    try testing.expect(state.held.is_own(try fixture.lock()));
}

test "castor tries again after another run was faster" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var buffer: [state_lock.text_bytes_max]u8 = undefined;
    fixture.bucket.other_lock = (state_lock.Lock{ .run = @splat('b'), .is_free = true }).write(&buffer);
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    // The other run has freed the lock again, so castor takes it in the next attempt.
    try fixture.open(&state);
    try testing.expect(!state.is_lost);
    try testing.expect(state.held.is_own(try fixture.lock()));
}

test "castor keeps a create that the old run writes during the takeover" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.bucket.late_creates = creates_of("b");
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try fixture.open(&state);
    try testing.expect(std.mem.find(u8, state.creates_text, "aws.vpc web") != null);
    try testing.expectEqualStrings(state.creates_text, fixture.bucket.creates.text());
}

test "a run without its lock does not take the creates of the next run" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try fixture.open(&state);
    var buffer: [state_lock.text_bytes_max]u8 = undefined;
    fixture.bucket.lock.put(lock_of(&buffer, 'b', 1));
    fixture.bucket.creates.put(creates_of("b"));
    state.held.renewed_ms = 0;
    try testing.expectError(error.Locked, state.claim_creates());
    try testing.expectEqualStrings(creates_of("b"), fixture.bucket.creates.text());
}

test "castor refuses a bucket of another account" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    fixture.bucket.owner = "333333333333";
    var state: BucketState = undefined;
    try fixture.start(&state, 'a');
    defer state.deinit();
    try testing.expectError(error.Refused, fixture.open(&state));
    try testing.expectEqual(403, state.client.refusal.status);
    try testing.expectEqualStrings("AccessDenied", state.client.refusal.code());
    try testing.expectEqual(0, fixture.bucket.puts);
}

test "castor frees the lock when it cannot read the creates" {
    var fixture: Fixture = undefined;
    try fixture.init();
    defer fixture.deinit();
    for ([_]struct { []const u8, anyerror }{ .{ "{\"format\":2}", error.NewerState }, .{ "a", error.InvalidState } }) |case| {
        fixture.bucket.creates.put(case[0]);
        var state: BucketState = undefined;
        try fixture.start(&state, 'a');
        defer state.deinit();
        try testing.expectError(case[1], fixture.open(&state));
        try testing.expect((try fixture.lock()).is_free);
        try testing.expectEqualStrings(case[0], fixture.bucket.creates.text());
    }
}
