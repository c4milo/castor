//! Serves the BMC of fake_bmc.zig on this computer, for redfish_test.sh. It uses HTTP, or HTTPS with `over_tls`.
//! Usage: fake_bmc <file for the port> <power state> <image in the drive, or nothing> [over_tls] [the fields of `Quirks` that are true]...
//! It writes each request that is no GET, and each refused login, to the standard output.
const std = @import("std");
const local_server = @import("local_server.zig");
const redfish = @import("redfish");
const FakeBmc = @import("fake_bmc.zig").FakeBmc;
const fake_bmc_tls = @import("fake_bmc_tls.zig");

const Io = std.Io;

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const arguments = try init.minimal.args.toSlice(arena);
    var bmc: FakeBmc = .{ .arena = arena, .power = arguments[2] };
    const quirks = arguments[4..];
    const is_over_tls = quirks.len > 0 and std.mem.eql(u8, quirks[0], "over_tls");
    for (quirks[@intFromBool(is_over_tls)..]) |name| try set_quirk(&bmc, name);
    if (arguments[3].len > 0) {
        bmc.image = arguments[3];
        bmc.next_image = arguments[3];
    }
    if (is_over_tls) return fake_bmc_tls.serve(io, arena, &bmc, arguments[1]);
    var server = try local_server.listen(io, arena, arguments[1]);
    defer server.deinit(io);
    while (true) {
        var stream = try server.accept(io);
        defer stream.close(io);
        if (bmc.quirks.closes_connections) continue;
        answer(io, arena, &bmc, &stream) catch |err| {
            // `loses_reset_answer` gives it on purpose.
            if (err != error.ReadFailed) std.debug.print("fake_bmc: {t}\n", .{err});
        };
    }
}

/// `no_sessions` is the one that is false.
fn set_quirk(bmc: *FakeBmc, name: []const u8) !void {
    if (std.mem.eql(u8, name, "no_sessions")) {
        bmc.quirks.has_sessions = false;
        return;
    }
    inline for (@typeInfo(@TypeOf(bmc.quirks)).@"struct".fields) |field| {
        if (field.type == bool and std.mem.eql(u8, field.name, name)) {
            @field(bmc.quirks, field.name) = true;
            return;
        }
    }
    return error.UnknownQuirk;
}

pub fn read_basic(arena: std.mem.Allocator, value: []const u8) !redfish.message.Authentication {
    const encoded = std.mem.cutPrefix(u8, value, "Basic ") orelse return error.OtherLogin;
    const decoder = std.base64.standard.Decoder;
    const plain = try arena.alloc(u8, try decoder.calcSizeForSlice(encoded));
    try decoder.decode(plain, encoded);
    const username, const password = std.mem.cutScalar(u8, plain, ':') orelse return error.OtherLogin;
    return .{ .basic = .{ .username = username, .password = password } };
}

fn read_head(arena: std.mem.Allocator, request: *std.http.Server.Request) !redfish.message.Request {
    var received: redfish.message.Request = .{
        .method = std.meta.stringToEnum(redfish.message.Method, @tagName(request.head.method)) orelse return error.OtherMethod,
        .path = try arena.dupe(u8, request.head.target),
    };
    var fields = request.iterateHeaders();
    while (fields.next()) |field| {
        if (std.ascii.eqlIgnoreCase(field.name, "X-Auth-Token")) received.authentication = .{ .token = try arena.dupe(u8, field.value) };
        if (std.ascii.eqlIgnoreCase(field.name, "Authorization")) received.authentication = try read_basic(arena, field.value);
        if (std.ascii.eqlIgnoreCase(field.name, "If-Match")) received.if_match = try arena.dupe(u8, field.value);
    }
    return received;
}

fn answer(io: Io, arena: std.mem.Allocator, bmc: *FakeBmc, stream: *Io.net.Stream) !void {
    var read_buffer: [8192]u8 = undefined;
    var write_buffer: [4096]u8 = undefined;
    var reader = stream.reader(io, &read_buffer);
    var writer = stream.writer(io, &write_buffer);
    var http: std.http.Server = .init(&reader.interface, &writer.interface);
    var request = try http.receiveHead();
    var received = try read_head(arena, &request);
    var body_buffer: [1024]u8 = undefined;
    if (request.head.content_length) |length| received.body = try (try request.readerExpectContinue(&body_buffer)).readAlloc(arena, @intCast(length));
    const given = try ask(io, bmc, &received);
    var headers: [3]std.http.Header = undefined;
    var headers_len: usize = 0;
    inline for (.{ .{ "Location", given.location }, .{ "X-Auth-Token", given.token }, .{ "ETag", given.etag } }) |pair| {
        if (pair[1]) |value| {
            headers[headers_len] = .{ .name = pair[0], .value = value };
            headers_len += 1;
        }
    }
    try request.respond(given.body, .{ .status = @enumFromInt(given.status), .keep_alive = false, .extra_headers = headers[0..headers_len] });
}

/// Gives the request to the BMC, and writes it to the standard output when it is no GET.
pub fn ask(io: Io, bmc: *FakeBmc, received: *const redfish.message.Request) !redfish.message.Response {
    if (received.method != .GET) {
        var line: [4096]u8 = undefined;
        // A login has a password, also here.
        const shown = if (std.mem.endsWith(u8, received.path, "/Sessions")) "" else received.body;
        try Io.File.stdout().writeStreamingAll(io, try std.fmt.bufPrint(&line, "{t} {s} {s}\n", .{ received.method, received.path, shown }));
    }
    const client = bmc.client();
    const given = try client.send(client.context, received);
    if (given.status == 401) try Io.File.stdout().writeStreamingAll(io, "a refused login\n");
    return given;
}
