//! Finds the key that each BMC must have, and says why a BMC failed in TLS.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");
const stdx = @import("stdx");

const AlertReport = io_module.http_client.AlertReport;
const Allocator = std.mem.Allocator;
const RedfishService = castor.ResourceType("redfish.service");
const ServerCertificates = io_module.ServerCertificates;
const VisibleText = castor.VisibleText;

pub const BmcTrust = struct {
    files: *const io_module.source_files.SourceFiles,
    crypto: *const stdx.crypto.Context,
    arena: Allocator,
    /// By their paths. castor reads each file once, so that it does not change between two requests.
    certificates: std.StringArrayHashMapUnmanaged(*const ServerCertificates) = .empty,
    /// Why castor cannot use the service, after `error.Refused`.
    reason: []const u8 = "",

    /// Returns no key for a BMC without TLS. The URL of such a BMC is on this computer.
    pub fn pins_of(trust: *BmcTrust, service: RedfishService) error{ Refused, OutOfMemory }![]const io_module.http_client.Pin {
        const url = castor.parse_redfish_url(service.url) catch unreachable; // The check of the service passed.
        _ = io_module.redfish_client.addresses_of(url.host) catch return trust.refuse("url has the name {f}, and castor cannot look up the name of a BMC yet. Write the IP address of the BMC", .{VisibleText{ .text = url.host }});
        if (url.scheme == .http) return &.{};
        const path = service.certificate orelse return trust.refuse("it has no certificate. castor needs the certificate of a BMC, because it cannot check an IP address with the authorities of your computer yet. Save the certificate in a PEM file, and give its path as certificate", .{});
        if (trust.certificates.get(path)) |certificates| return certificates.slice();
        const certificates = try trust.arena.create(ServerCertificates);
        certificates.* = ServerCertificates.read(trust.files, path, trust.crypto) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            return trust.refuse("castor cannot use {f}: {s}", .{ VisibleText{ .text = trust.files.shown_path(path) }, file_reason(err) });
        };
        try trust.certificates.put(trust.arena, path, certificates);
        return certificates.slice();
    }

    fn refuse(trust: *BmcTrust, comptime format: []const u8, arguments: anytype) error{ Refused, OutOfMemory } {
        trust.reason = try std.fmt.allocPrint(trust.arena, format, arguments);
        return error.Refused;
    }

    /// Why the TLS handshake failed.
    pub fn tls_reason(trust: *const BmcTrust, report: AlertReport, service: RedfishService) Allocator.Error![]const u8 {
        // castor makes no TLS connection without a certificate.
        return reason_of_alert(trust.arena, report, service.allow_classical_key_exchange, trust.files.shown_path(service.certificate.?));
    }
};

fn file_reason(err: anyerror) []const u8 {
    return switch (err) {
        error.NotCertificates => std.fmt.comptimePrint("it must have 1 to {d} certificates in the PEM format, and nothing else, such as a private key", .{castor.limits.redfish_certificates_max}),
        error.StreamTooLong => std.fmt.comptimePrint("it has more than {d} bytes", .{castor.limits.redfish_certificate_file_bytes_max}),
        else => io_module.source_files.reason(err),
    };
}

/// castor sent no password, because the handshake comes before the first request.
fn reason_of_alert(arena: Allocator, report: AlertReport, allows_classical: bool, certificate: []const u8) Allocator.Error![]const u8 {
    if (report.origin == .local) switch (report.description) {
        .bad_certificate => return std.fmt.allocPrint(arena, "it has another certificate than {f}, so castor sent no password. Compare the file with the certificate that the web interface of the BMC shows. It must be the certificate of the BMC itself, and not the one of the authority that signed it. If they are the same, the certificate breaks a rule of X.509, for example with the version 1 or the serial number 0. Make a new one in the BMC", .{VisibleText{ .text = certificate }}),
        .unsupported_certificate => return unsupported_certificate,
        else => {},
    };
    if (report.origin == .peer) switch (report.description) {
        .protocol_version => return "it has no TLS 1.3, and castor accepts no older version. Update the firmware of the BMC",
        // A server that shares no key exchange with castor sends one of them. So do some servers that have only TLS 1.2, such
        // as sushy-tools.
        .handshake_failure, .insufficient_security => return if (allows_classical) no_common_parameters else no_post_quantum,
        else => {},
    };
    const side = if (report.origin == .local) "castor" else "the BMC";
    const name = std.enums.tagName(@TypeOf(report.description), report.description) orelse
        return std.fmt.allocPrint(arena, tls_failed, .{ side, try std.fmt.allocPrint(arena, "{d}", .{@intFromEnum(report.description)}) });
    return std.fmt.allocPrint(arena, tls_failed, .{ side, name });
}

const tls_failed = "the TLS connection failed: {s} ended it with the alert {s}. Check that the port in url is the one for HTTPS";
const unsupported_certificate = "castor cannot use its certificate, so castor sent no password. The certificate needs an RSA key of 2048 to 4096 bits, or a P-256 or P-384 key, and a signature with SHA-256 or SHA-384. Make a new one in the BMC";
const no_post_quantum = "it refused the TLS connection. Probably it has only TLS 1.2, or TLS 1.3 without the post-quantum key exchange X25519MLKEM768. Update its firmware." ++ classical_option;
const classical_option = " If the BMC has TLS 1.3, allow_classical_key_exchange = True lets it use an older key exchange. Somebody who records the connection could then read the password with a future quantum computer";
const handshake_closed = "it accepted the connection, but closed it during the TLS handshake. Check that the port in the url of the redfish.service is the one for HTTPS. If it is, the BMC probably has no TLS 1.3, or no key exchange that castor accepts. Update its firmware";
const no_common_parameters = "it refused the TLS connection, also with allow_classical_key_exchange. Probably it has only TLS 1.2. castor needs TLS 1.3 with the key exchange X25519MLKEM768, X25519 or P-256, and a certificate with an RSA, P-256 or P-384 key. Update the firmware of the BMC";

/// The words for a BMC that closed the connection during the handshake, without an alert.
pub fn handshake_closed_reason(service: RedfishService) []const u8 {
    return if (service.allow_classical_key_exchange) handshake_closed else handshake_closed ++ "." ++ classical_option;
}

test "the reason of a closed handshake names the exception only when the file does not have it" {
    var service: RedfishService = undefined;
    service.allow_classical_key_exchange = true;
    try std.testing.expectEqualStrings(handshake_closed, handshake_closed_reason(service));
    service.allow_classical_key_exchange = false;
    try std.testing.expect(std.mem.endsWith(u8, handshake_closed_reason(service), classical_option));
}

test "the reason of each TLS failure" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const Alert = @FieldType(AlertReport, "description");
    for ([_]struct { Alert, @FieldType(AlertReport, "origin"), bool, []const u8 }{
        .{ .bad_certificate, .local, false, "another certificate than bmc.pem" },
        .{ .bad_certificate, .local, false, "the version 1 or the serial number 0" },
        .{ .unsupported_certificate, .local, false, "castor cannot use its certificate" },
        .{ .protocol_version, .peer, false, "no TLS 1.3" },
        // The exception does not allow TLS 1.2.
        .{ .protocol_version, .peer, true, "no TLS 1.3" },
        .{ .handshake_failure, .peer, false, "Probably it has only TLS 1.2, or TLS 1.3 without the post-quantum key exchange X25519MLKEM768" },
        .{ .insufficient_security, .peer, false, "allow_classical_key_exchange = True" },
        .{ .handshake_failure, .peer, true, "also with allow_classical_key_exchange" },
        .{ .bad_certificate, .peer, false, "the BMC ended it with the alert bad_certificate" },
        .{ .record_overflow, .local, false, "castor ended it with the alert record_overflow" },
        .{ @enumFromInt(200), .peer, false, "the BMC ended it with the alert 200" },
    }) |case| {
        const reason = try reason_of_alert(arena.allocator(), .{ .description = case[0], .origin = case[1] }, case[2], "bmc.pem");
        try std.testing.expect(std.mem.find(u8, reason, case[3]) != null);
    }
}
