//! Sends HTTP requests to one server, one at a time, and keeps the connection for the next one. It knows nothing of a provider.
//! Over TLS, it accepts only a server with the post-quantum key exchange X25519MLKEM768, except when `Server` allows another one.
const std = @import("std");
const castor = @import("castor");
const colibri = @import("colibri");
const network_module = @import("network.zig");
const stdx = @import("stdx");

const Io = std.Io;
const limits = castor.limits;
const Network = network_module.Network;

pub const Address = colibri.client.Address;
pub const AlertReport = colibri.tls_provider.AlertReport;
pub const Header = colibri.http.Field;
/// The SHA-256 of the public key of a server.
pub const Pin = colibri.tls.Pin;

/// The addresses of this computer.
pub const loopback_ipv4: Address = .init(&.{ 127, 0, 0, 1 }, 0);
pub const loopback_ipv6: Address = .init(&(@as([15]u8, @splat(0)) ++ .{1}), 0);

/// Who the server must be. colibri compares a name with the certificate, and no IP address. So a server with an IP address needs
/// `pins`, which name its own key.
pub const Trust = colibri.tls.Trust;

pub const Host = union(enum) {
    /// The client tries them in order.
    addresses: []const Address,
    /// The client resolves it before the first request, and again after an error or `close`. It requires `trust`, because a DNS
    /// answer can be forged.
    name: []const u8,
};

/// Its slices must live as long as the client.
pub const Server = struct {
    host: Host,
    port: u16,
    /// The host, and the port if the URL names one.
    authority: []const u8,
    /// Null for HTTP without TLS, which only a server on this computer may have.
    trust: ?Trust = null,
    /// Also takes the key exchanges X25519 and P-256 of TLS 1.3, which a quantum computer could break. Only the Redfish client
    /// sets it, for a BMC whose `redfish.service` has `allow_classical_key_exchange`.
    allow_classical_key_exchange: bool = false,
    /// The time limit for a TLS handshake.
    handshake_seconds_max: u64 = limits.http_handshake_seconds_max,
    /// How long the client waits for the next byte of an answer.
    read_seconds_max: u64 = limits.http_read_seconds_max,
};

pub const Request = struct {
    /// colibri can send a GET or a DELETE again when the connection closes before the answer. It sends a POST or a PATCH once.
    method: []const u8 = "POST",
    /// The path, and the query if there is one.
    path: []const u8 = "/",
    /// One of them can be a secret. Over HTTP/2, no proxy may keep them in a compression table.
    headers: []const Header,
    /// Empty for none.
    body: []const u8,
};

pub const Answer = struct {
    status: u16,
    /// They stay valid until the next request or `HttpClient.close`.
    headers: colibri.client.Headers,
    /// It is in the memory that the caller gave.
    body: []const u8,
};

pub const Error = error{
    /// No address of the server accepted the connection.
    NotConnected,
    /// The server accepted the connection, and closed it during the TLS handshake without an alert. An open connection that
    /// closes before the client writes the next request gives this error too. The server did not receive the request.
    HandshakeClosed,
    /// The server accepted the connection, but the TLS handshake did not complete in `Server.handshake_seconds_max`. The server
    /// did not receive the request. The time includes the TCP connection, so a server that accepts late and then closes the
    /// connection can give this error too.
    HandshakeTimeout,
    /// The connection ended before the whole answer arrived. The server may have done what the request asks.
    ConnectionClosed,
    /// No whole answer came, and the request took `Server.read_seconds_max` or longer.
    Timeout,
    /// `HttpClient.alert` says why.
    TlsRefused,
    AnswerTooLong,
    /// The request has a header that HTTP does not allow, or one that is too long.
    InvalidRequest,
    /// The answer is not one that HTTP allows.
    InvalidHttp,
    /// The answer is compressed, and castor asked for no compression.
    CompressedAnswer,
    /// The operating system gave no memory, or no way to wait for a connection.
    NoResources,
} || network_module.LookupError;

/// It must not move after `init`.
pub const HttpClient = struct {
    io: Io,
    network: *Network,
    server: Server,
    /// The addresses of `server`, while the client is open.
    addresses: []const Address,
    /// The result of the last name lookup.
    resolved_addresses: [Network.addresses_max]Address,
    crypto: stdx.crypto.Context,
    /// It has a value only when `is_open`.
    client: Client,
    is_open: bool,
    watcher: Watcher,
    /// Why the last request gave `TlsRefused`.
    alert: ?AlertReport,
    header_memory: [limits.http_header_bytes_max]u8,

    const Client = Network.ColibriClient;

    /// `network` must outlive the client.
    pub fn init(http: *HttpClient, io: Io, network: *Network, server: Server, crypto: stdx.crypto.Context) void {
        switch (server.host) {
            .addresses => |addresses| std.debug.assert(addresses.len > 0),
            .name => std.debug.assert(server.trust != null),
        }
        http.io = io;
        http.network = network;
        http.server = server;
        http.crypto = crypto;
        http.is_open = false;
        http.alert = null;
    }

    /// Closes the connection, and clears its buffers. The caller clears the body of the answer. The next request opens a new
    /// connection.
    pub fn close(http: *HttpClient) void {
        if (!http.is_open) return;
        http.client.shutdown();
        http.network.run_until_stopped(&http.client);
        http.client.deinit();
        http.network.remove_client();
        std.crypto.secureZero(u8, std.mem.asBytes(&http.client));
        std.crypto.secureZero(u8, &http.header_memory);
        http.is_open = false;
    }

    /// Sends one request, and reads the answer into `memory`. After an error, the connection is closed.
    pub fn send(http: *HttpClient, request: Request, memory: []u8) Error!Answer {
        errdefer http.close();
        http.alert = null;
        try http.open();
        var failure: Error = error.NotConnected;
        for (http.addresses) |_| {
            return http.send_to_one_address(request, memory) catch |err| switch (err) {
                // The server did not receive the request, so castor can send it to the next address.
                error.NotConnected, error.HandshakeClosed, error.HandshakeTimeout => {
                    // A failed handshake is a more useful error than a refused connection.
                    if (failure == error.NotConnected) failure = err;
                    continue;
                },
                else => return err,
            };
        }
        return failure;
    }

    /// Sends the request to one address of the server. colibri chooses the address: after a failed connection, it uses the next one.
    fn send_to_one_address(http: *HttpClient, request: Request, memory: []u8) Error!Answer {
        const started = http.now();
        var response: colibri.client.Response = .{ .headers = .{ .buffer = &http.header_memory }, .body = memory };
        try http.exchange(&.{
            .method = request.method,
            .path = request.path,
            .never_indexed = .{ .headers = request.headers },
            .body = request.body,
        }, &response);
        switch (response.result) {
            .response => {},
            .refused, .reset, .closed => return http.explain(&response, started),
            .too_large => return error.AnswerTooLong,
            .malformed => return error.InvalidHttp,
            .invalid => return error.InvalidRequest,
            .pending => unreachable,
        }
        if (response.headers.get("content-encoding")) |coding| {
            if (!std.ascii.eqlIgnoreCase(coding, "identity")) return error.CompressedAnswer;
        }
        return .{ .status = @intFromEnum(response.status), .headers = response.headers, .body = response.body_received() };
    }

    /// Runs the network until the request has ended. `response` then has the result.
    fn exchange(http: *HttpClient, request: *const colibri.client.Request, response: *colibri.client.Response) Error!void {
        http.watcher.is_finished = false;
        const id = http.client.request(request, response) catch |err| return switch (err) {
            error.RequestUnsupported, error.FieldReserved => error.InvalidRequest,
            else => error.NoResources,
        };
        // colibri keeps both pointers until the request ends.
        errdefer http.client.cancel(id);
        while (!http.watcher.is_finished) try http.network.tick(std.time.ns_per_s);
    }

    /// Why no answer came.
    fn explain(http: *HttpClient, response: *const colibri.client.Response, started: Io.Timestamp) Error {
        // After `closed`, an earlier connection carried the request, so a server can have processed it.
        if (response.result == .refused) http.alert = response.handshake_alert;
        if (http.alert != null) return error.TlsRefused;
        const waited_seconds = started.durationTo(http.now()).toSeconds();
        // After `refused`, the server did not process the request.
        if (response.result == .refused) {
            if (!response.tcp_connected) return error.NotConnected;
            if (http.server.trust != null) return if (waited_seconds >= http.server.handshake_seconds_max) error.HandshakeTimeout else error.HandshakeClosed;
        }
        return if (waited_seconds >= http.server.read_seconds_max) error.Timeout else error.ConnectionClosed;
    }

    fn now(http: *const HttpClient) Io.Timestamp {
        return Io.Clock.awake.now(http.io);
    }

    fn open(http: *HttpClient) Error!void {
        if (http.is_open) return;
        http.addresses = switch (http.server.host) {
            .addresses => |addresses| addresses,
            .name => |name| try http.network.resolve(name, &http.resolved_addresses),
        };
        const loop = try http.network.add_client();
        errdefer http.network.remove_client();
        http.watcher = .{};
        http.client.init(&.{
            .loop = loop,
            .group = .default,
            .destination = .{ .addresses = http.addresses, .port = http.server.port },
            .pool = .{
                .tls = if (http.server.trust) |trust| .{
                    .trust = trust,
                    .crypto = http.crypto,
                    .require_pq = !http.server.allow_classical_key_exchange,
                } else null,
                .protocols = .{ .h3 = false },
                .authority = http.server.authority,
                .cpu_features = http.crypto.features,
                .timeouts = .{
                    .connect_ns = limits.http_connect_seconds_max * std.time.ns_per_s,
                    .handshake_ns = http.server.handshake_seconds_max * std.time.ns_per_s,
                    .read_ns = http.server.read_seconds_max * std.time.ns_per_s,
                },
            },
            .unix_seconds = @intCast(Io.Clock.real.now(http.io).toSeconds()),
        }, &http.watcher) catch return error.NoResources;
        http.is_open = true;
    }

    /// Records the events of colibri.
    const Watcher = struct {
        /// The last request has ended.
        is_finished: bool = false,

        pub fn on_finished(watcher: *Watcher, _: *Client, _: colibri.client.Finished) void {
            watcher.is_finished = true;
        }
    };
};

test {
    _ = @import("http_client_test.zig");
}

test "a refused handshake after a connection that carried the request does not say that no server has it" {
    var network: Network = undefined;
    for ([_]struct { @FieldType(colibri.client.Response, "result"), Error }{
        .{ .refused, error.TlsRefused },
        .{ .closed, error.ConnectionClosed },
    }) |case| {
        var http: HttpClient = undefined;
        // `explain` uses neither the network nor the cryptography.
        http.init(std.testing.io, &network, .{ .host = .{ .addresses = &.{loopback_ipv4} }, .port = 1, .authority = "localhost:1" }, undefined);
        const response: colibri.client.Response = .{ .result = case[0], .tcp_connected = true, .handshake_alert = .{ .description = .unknown_ca, .origin = .local } };
        try std.testing.expectEqual(case[1], http.explain(&response, http.now()));
        try std.testing.expectEqual(case[1] == error.TlsRefused, http.alert != null);
    }
}
