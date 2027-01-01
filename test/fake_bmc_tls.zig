//! Serves the BMC of fake_bmc.zig over HTTPS with the server of colibri, which has the post-quantum key exchange.
const std = @import("std");
const colibri = @import("colibri");
const fake_bmc_server = @import("fake_bmc_server.zig");
const FakeBmc = @import("fake_bmc.zig").FakeBmc;
const local_server = @import("local_server.zig");
const redfish = @import("redfish");
const stdx = @import("stdx");

const Io = std.Io;

const App = struct { io: Io, arena: std.mem.Allocator, bmc: *FakeBmc };
const Engine = colibri.Server(.{ .tcp_connections = 4, .quic_connections = 1 });
const Router = colibri.server.Router(App, .{
    .error_handler = on_error,
    .routes = .{
        // The wildcard takes no path with a slash at its end.
        .{ .get, "/redfish/v1/", answer },
        .{ .get, "/*", answer },
        .{ .post, "/*", answer },
        .{ "PATCH", "/*", answer },
        .{ .delete, "/*", answer },
    },
}, .{ .requests = 4, .response_buffer_bytes = 4096, .request_body_bytes = 4096, .request_header_bytes = 4096 });

var engine: Engine align(@alignOf(Engine)) = undefined;
var router: Router align(@alignOf(Router)) = undefined;
var tls_memory: [colibri.server.Config.tls_buffer_len(4)]u8 = undefined;

pub fn serve(io: Io, arena: std.mem.Allocator, bmc: *FakeBmc, port_file: []const u8) !void {
    const random: std.Random.IoSource = .{ .io = io };
    const crypto = stdx.crypto.init(.detect(), random.interface());
    var app: App = .{ .io = io, .arena = arena, .bmc = bmc };
    router.init();
    try engine.init(&.{
        .host = "127.0.0.1",
        .port = 0,
        .identity = .{ .chain = @embedFile("server.pem"), .key = @embedFile("key.pem") },
        .crypto = crypto,
        .unix_seconds = @intCast(Io.Clock.real.now(io).toSeconds()),
        .engine = .{ .tls_buffer = &tls_memory, .cpu_features = crypto.features },
    }, &router, &app);
    defer engine.deinit();
    try local_server.write_port(io, arena, port_file, engine.port());
    try engine.run();
}

fn answer(app: *App, _: *colibri.server.RequestContext, request: *const colibri.server.Request, response: *colibri.server.Response) !void {
    var received: redfish.message.Request = .{
        .method = std.meta.stringToEnum(redfish.message.Method, request.method) orelse return error.OtherMethod,
        .path = request.target,
        .body = try request.body.allocRemaining(app.arena, .unlimited),
        .if_match = value_of(request, "if-match"),
    };
    if (value_of(request, "x-auth-token")) |token| received.authentication = .{ .token = token };
    if (value_of(request, "authorization")) |value| received.authentication = try fake_bmc_server.read_basic(app.arena, value);
    const given = try fake_bmc_server.ask(app.io, app.bmc, &received);
    response.status = @enumFromInt(given.status);
    if (given.location) |value| try response.header("location", value);
    if (given.token) |value| try response.header("x-auth-token", value);
    if (given.etag) |value| try response.header("etag", value);
    try response.body().writeAll(given.body);
    try response.end();
}

fn value_of(request: *const colibri.server.Request, name: []const u8) ?[]const u8 {
    const header = request.headers.find(name) orelse return null;
    return header.value;
}

fn on_error(_: *App, _: *colibri.server.RequestContext, _: *const colibri.server.Request, err: anyerror, response: *colibri.server.Response) void {
    std.debug.print("fake_bmc: {t}\n", .{err});
    response.status = .internal_server_error;
}
