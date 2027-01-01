//! Sends HTTP requests to one server, one at a time, and keeps the connection for the next one. It knows nothing of a provider.
//! Over TLS, it accepts only a server with the post-quantum key exchange X25519MLKEM768, except when `Server` allows another one.
const std = @import("std");
const castor = @import("castor");
const colibri = @import("colibri");
const stdx = @import("stdx");

const Io = std.Io;
const limits = castor.limits;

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

/// Its slices must live as long as the client.
pub const Server = struct {
    /// The client tries them in this order. It looks up no name.
    addresses: []const Address,
    port: u16,
    /// The host, and the port if the URL names one.
    authority: []const u8,
    /// Null for HTTP without TLS, which only a server on this computer may have.
    trust: ?Trust = null,
    /// Also takes the key exchanges X25519 and P-256 of TLS 1.3, which a quantum computer could break. Only the Redfish client
    /// sets it, for a BMC whose `redfish.service` has `allow_classical_key_exchange`.
    allow_classical_key_exchange: bool = false,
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
    /// No address of the server took the connection. Over TLS, also a handshake that stopped without an alert.
    NotConnected,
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
};

/// It must not move after `init`.
pub const HttpClient = struct {
    io: Io,
    server: Server,
    crypto: stdx.crypto.Context,
    /// It has a value only when `is_open`.
    client: Client,
    is_open: bool,
    watcher: Watcher,
    /// Why the last request gave `TlsRefused`.
    alert: ?AlertReport,
    header_memory: [limits.http_header_bytes_max]u8,

    const Client = colibri.Client(.{ .quic = false, .requests = 1, .connection_requests = 1 });

    pub fn init(http: *HttpClient, io: Io, server: Server, crypto: stdx.crypto.Context) void {
        std.debug.assert(server.addresses.len > 0);
        http.io = io;
        http.server = server;
        http.crypto = crypto;
        http.is_open = false;
        http.alert = null;
    }

    /// Closes the connection, and clears its buffers. The caller clears the body of the answer. The next request opens a new
    /// connection.
    pub fn close(http: *HttpClient) void {
        if (!http.is_open) return;
        http.client.deinit();
        std.crypto.secureZero(u8, std.mem.asBytes(&http.client));
        std.crypto.secureZero(u8, &http.header_memory);
        http.is_open = false;
    }

    /// Sends one request, and reads the answer into `memory`. After an error, the connection is closed.
    pub fn send(http: *HttpClient, request: Request, memory: []u8) Error!Answer {
        errdefer http.close();
        http.alert = null;
        for (0..http.server.addresses.len) |_| {
            return http.send_once(request, memory) catch |err| {
                // colibri uses the next address after an attempt that fails.
                if (err == error.NotConnected) continue;
                return err;
            };
        }
        return error.NotConnected;
    }

    fn send_once(http: *HttpClient, request: Request, memory: []u8) Error!Answer {
        try http.open();
        const started = http.now();
        const fetched = http.client.fetch(&.{
            .method = request.method,
            .path = request.path,
            .never_indexed = .{ .headers = request.headers },
            .request_body = request.body,
            .response_body = memory,
            .response_headers = &http.header_memory,
        }) catch |err| return switch (err) {
            error.RequestUnsupported, error.FieldReserved => error.InvalidRequest,
            else => error.NoResources,
        };
        switch (fetched.result) {
            .response => {},
            .refused, .reset, .closed => return http.explain(fetched, started),
            .too_large => return error.AnswerTooLong,
            .malformed => return error.InvalidHttp,
            .invalid => return error.InvalidRequest,
            .pending => unreachable,
        }
        if (fetched.headers.get("content-encoding")) |coding| {
            if (!std.ascii.eqlIgnoreCase(coding, "identity")) return error.CompressedAnswer;
        }
        return .{ .status = @intFromEnum(fetched.status), .headers = fetched.headers, .body = memory[0..fetched.body_len] };
    }

    /// Why no answer came.
    fn explain(http: *HttpClient, fetched: Client.FetchResult, started: Io.Timestamp) Error {
        http.alert = fetched.handshake_alert;
        if (http.alert != null) return error.TlsRefused;
        if (!http.watcher.was_connected) return error.NotConnected;
        const waited = started.durationTo(http.now());
        return if (waited.toSeconds() >= http.server.read_seconds_max) error.Timeout else error.ConnectionClosed;
    }

    fn now(http: *const HttpClient) Io.Timestamp {
        return Io.Clock.awake.now(http.io);
    }

    fn open(http: *HttpClient) Error!void {
        if (http.is_open) return;
        http.watcher = .{};
        http.client.init(&.{
            .destination = .{ .addresses = http.server.addresses, .port = http.server.port },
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
                    .handshake_ns = limits.http_handshake_seconds_max * std.time.ns_per_s,
                    .read_ns = http.server.read_seconds_max * std.time.ns_per_s,
                },
            },
            .unix_seconds = @intCast(Io.Clock.real.now(http.io).toSeconds()),
        }, &http.watcher) catch return error.NoResources;
        http.is_open = true;
    }

    /// Records whether colibri made a connection.
    const Watcher = struct {
        was_connected: bool = false,

        pub fn on_connected(watcher: *Watcher, _: *Client, _: colibri.client.Connected) void {
            watcher.was_connected = true;
        }

        /// colibri needs this function. `fetch` returns the result itself.
        pub fn on_finished(_: *Watcher, _: *Client, _: colibri.client.Finished) void {}
    };
};

test {
    _ = @import("http_client_test.zig");
}
