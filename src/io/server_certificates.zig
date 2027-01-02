//! Reads the file with the certificates of a server, and gives the SHA-256 of each public key. A server that proves that it has
//! one of these keys is the right one. So its certificate can have another address, or an end date in the past.
const std = @import("std");
const castor = @import("castor");
const colibri = @import("colibri");
const SourceFiles = @import("source_files.zig").SourceFiles;
const stdx = @import("stdx");

const limits = castor.limits;
const Pin = @import("http_client.zig").Pin;

pub const ServerCertificates = struct {
    pins: [limits.redfish_certificates_max]Pin,
    len: usize,

    pub fn slice(certificates: *const ServerCertificates) []const Pin {
        return certificates.pins[0..certificates.len];
    }

    /// `path` starts at the folder of the first Starlark file.
    pub fn read(files: *const SourceFiles, path: []const u8, crypto: *const stdx.crypto.Context) !ServerCertificates {
        try files.check_path(path);
        const text = try files.folder.readFileAlloc(files.io, path, files.arena, .limited(limits.redfish_certificate_file_bytes_max + 1));
        return parse(text, crypto);
    }

    fn parse(text: []const u8, crypto: *const stdx.crypto.Context) error{NotCertificates}!ServerCertificates {
        var der: [limits.redfish_certificate_file_bytes_max]u8 = undefined;
        var space: [limits.redfish_certificates_max]colibri.tls.Anchor = undefined;
        const found = colibri.tls.pem.anchors(text, &der, &space) catch return error.NotCertificates;
        var certificates: ServerCertificates = .{ .pins = undefined, .len = found.len };
        // The input has a length that SHA-256 takes.
        for (found, certificates.pins[0..found.len]) |one, *pin| crypto.hash.sha256(pin, one.spki) catch unreachable;
        return certificates;
    }
};

const testing = std.testing;
const random: std.Random.IoSource = .{ .io = testing.io };
const certificate = @embedFile("test_tls/server.pem");

test "the SHA-256 of each public key" {
    const crypto = stdx.crypto.init(.detect(), random.interface());
    const one = try ServerCertificates.parse(certificate, &crypto);
    // openssl x509 -in server.pem -noout -pubkey | openssl pkey -pubin -outform der | openssl sha256
    try testing.expectEqualStrings("707900dd88b04fbfd286890ceb6368399cb271eb227f9ed1e3967a775d9b8189", &std.fmt.bytesToHex(one.slice()[0], .lower));
    const two = try ServerCertificates.parse("web-1\n" ++ certificate ++ @embedFile("test_tls/root.pem"), &crypto);
    try testing.expectEqual(2, two.slice().len);
    try testing.expectEqual(one.pins[0], two.pins[0]);
}

test "a file that castor refuses" {
    const crypto = stdx.crypto.init(.detect(), random.interface());
    for ([_][]const u8{ "", "web-1", @embedFile("test_tls/key.pem"), certificate ++ @embedFile("test_tls/key.pem"), certificate ** (limits.redfish_certificates_max + 1), certificate[0 .. certificate.len / 2] }) |text| {
        try testing.expectError(error.NotCertificates, ServerCertificates.parse(text, &crypto));
    }
}
