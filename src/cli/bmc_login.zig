//! The connection of a command to one BMC, and what the command must say about it after a failure.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");
const redfish = @import("redfish");
const RedfishClient = io_module.RedfishClient;
const Reporter = @import("reporter.zig").Reporter;
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const OldImage = castor.OldImage;
const RedfishService = castor.ResourceType("redfish.service");
const Session = redfish.Session;

/// What castor needs before it connects to a BMC.
pub const Access = struct {
    service: RedfishService,
    password: []const u8,
    /// Empty for a BMC without TLS.
    pins: []const io_module.http_client.Pin,
};

/// The connection to the BMC of a service. It must not move after `init`.
pub const Login = struct {
    service: RedfishService,
    client: RedfishClient,
    session: Session,
    fixed: std.heap.FixedBufferAllocator,
    /// The end of the message about a step that failed: what castor had already changed at the host.
    after_failure: [2][]const u8 = .{ "", "" },
    /// The other host of the file, after `error.SameHost`.
    same_host: []const u8 = "",

    pub fn init(login: *Login, reporter: Reporter, access: Access, crypto: *const stdx.crypto.Context) !void {
        const gpa = reporter.gpa;
        const memory = try gpa.alloc(u8, castor.limits.redfish_session_bytes);
        errdefer gpa.free(memory);
        const service = access.service;
        login.* = .{ .service = service, .client = undefined, .session = undefined, .fixed = .init(memory) };
        try login.client.init(gpa, reporter.io, .{ .url = service.url, .pins = access.pins, .allow_classical_key_exchange = service.allow_classical_key_exchange }, crypto.*);
        login.session = .init(login.client.interface(), .{ .username = service.username, .password = access.password }, login.fixed.allocator());
    }

    /// Logs out, and forgets the token and what the BMC said. `SecretValues` keeps the password.
    pub fn deinit(login: *Login, reporter: Reporter) void {
        login.session.close();
        login.client.deinit(reporter.gpa);
        std.crypto.secureZero(u8, login.fixed.buffer[0..login.fixed.end_index]);
        reporter.gpa.free(login.fixed.buffer);
    }

    /// The refusal and the alert of the first failure stay, because they say what went wrong.
    pub fn restore_boot(login: *Login, plan: redfish.session.BootPlan) void {
        const refusal = login.session.refusal;
        defer login.session.refusal = refusal;
        const alert = login.client.http.alert;
        defer login.client.http.alert = alert;
        login.after_failure[1] = if (login.session.restore_boot(plan)) ". castor restored the old boot device" else |_| ". The next restart of the host can start from the image, because castor could not restore the old boot device. Before anybody restarts the host, turn off the one-time boot in the web interface of the BMC";
    }

    /// The image that castor can show. A URL that castor did not write can have a login or a token.
    pub fn shown_image(login: *const Login, arena: Allocator, url: ?[]const u8) !OldImage {
        const image = url orelse return .none;
        if (has_secret_place(image) or login.session.without_secrets(image) == null) return .hidden;
        // The memory of the session ends before the output.
        return .{ .url = try arena.dupe(u8, image) };
    }
};

fn has_secret_place(url: []const u8) bool {
    return std.mem.findAny(u8, url, "@?#") != null;
}

const Fixture = struct {
    server: std.Io.net.Server,
    url: [32]u8,
    crypto: stdx.crypto.Context,
    login: Login,

    const io = std.testing.io;
    const random: std.Random.IoSource = .{ .io = io };
    const reporter: Reporter = .{ .io = io, .gpa = std.testing.allocator, .output = undefined, .output_columns = null, .stderr_mode = .no_color, .stderr_columns = 80, .json = null };

    fn init(fixture: *Fixture, allow_classical_key_exchange: bool) !void {
        var address: std.Io.net.IpAddress = try .parse("127.0.0.1", 0);
        fixture.server = try address.listen(io, .{});
        errdefer fixture.server.deinit(io);
        fixture.crypto = stdx.crypto.init(.detect(), random.interface());
        const url = try std.fmt.bufPrint(&fixture.url, "https://127.0.0.1:{d}", .{fixture.server.socket.address.getPort()});
        const service: RedfishService = .{ .name = "bmc-1", .url = url, .username = "castor", .password = undefined, .certificate = "bmc.pem", .allow_classical_key_exchange = allow_classical_key_exchange };
        try fixture.login.init(reporter, .{ .service = service, .password = "hunter2", .pins = &.{@splat(0)} }, &fixture.crypto);
    }

    /// Returns the ClientHello of the next connection, and closes the connection.
    fn read_hello(server: *std.Io.net.Server, buffer: []u8) ![]const u8 {
        var stream = try server.accept(io);
        defer stream.close(io);
        var reader = stream.reader(io, buffer);
        const header = try reader.interface.peek(5);
        return reader.interface.peek(5 + std.mem.readInt(u16, header[3..5], .big));
    }
};

test "only the argument of the service gives its BMC the older key exchanges" {
    // The extension supported_groups (10) with X25519MLKEM768, and then with X25519 and P-256 too.
    const only_post_quantum = "\x00\x0a\x00\x04\x00\x02\x11\xec";
    const with_classical = "\x00\x0a\x00\x08\x00\x06\x11\xec\x00\x1d\x00\x17";
    for ([_]bool{ false, true }) |allows| {
        var fixture: Fixture = undefined;
        try fixture.init(allows);
        defer fixture.server.deinit(Fixture.io);
        defer fixture.login.deinit(Fixture.reporter);
        var buffer: [8192]u8 = undefined;
        var served = try Fixture.io.concurrent(Fixture.read_hello, .{ &fixture.server, &buffer });
        defer _ = served.cancel(Fixture.io) catch {};
        try std.testing.expectError(error.HandshakeClosed, fixture.login.session.open());
        const hello = try served.await(Fixture.io);
        try std.testing.expectEqual(!allows, std.mem.find(u8, hello, only_post_quantum) != null);
        try std.testing.expectEqual(allows, std.mem.find(u8, hello, with_classical) != null);
    }
}

test "the alert of the first failure stays after castor restores the boot device" {
    var fixture: Fixture = undefined;
    try fixture.init(false);
    // The request that restores the boot device fails without an alert.
    fixture.server.deinit(Fixture.io);
    defer fixture.login.deinit(Fixture.reporter);
    fixture.login.client.http.alert = .{ .description = .bad_certificate, .origin = .local };
    fixture.login.restore_boot(.{ .path = "/redfish/v1/Systems/1", .target = "Cd", .previous = .{} });
    try std.testing.expectEqual(.bad_certificate, fixture.login.client.http.alert.?.description);
    try std.testing.expect(std.mem.find(u8, fixture.login.after_failure[1], "could not restore the old boot device") != null);
}
