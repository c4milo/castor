//! The certificate that firmware compares a signature with. It has the public half of an RSA key. RFC 5280 has the format.
const std = @import("std");
const der = @import("der.zig");

const Certificate = @This();

/// All its bytes, in DER.
bytes: []const u8,
/// The issuer and the serial number, which name the certificate in a signature. Each one is a whole DER value.
issuer: []const u8,
serial_number: []const u8,
/// Of the RSA key. Its public exponent is 65537.
modulus: []const u8,

pub const modulus_bits_max = 4096;

pub const Error = error{ InvalidCertificate, UnsupportedKey };

pub const rsa_encryption = "\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01";

/// Reads the first certificate of a PEM file. The result refers to `memory`, which is as long as the text.
pub fn parse(text: []const u8, memory: []u8) Error!Certificate {
    const bytes = der.decode_pem(text, memory) catch return error.InvalidCertificate;
    return parse_der(bytes) catch |err| switch (err) {
        error.InvalidDer => error.InvalidCertificate,
        error.UnsupportedKey => error.UnsupportedKey,
    };
}

/// It checks the key as strictly as stdx, which compares it with the private key later.
fn parse_der(bytes: []const u8) (der.Error || error{UnsupportedKey})!Certificate {
    var file: der.Reader = .{ .rest = bytes };
    var certificate = try file.enter(.sequence);
    var fields = try certificate.enter(.sequence);
    var serial_number = try fields.next();
    // A certificate of version 1 has no version.
    if (serial_number.tag == .field_0) serial_number = try fields.next();
    if (serial_number.tag != .integer) return error.InvalidDer;
    _ = try fields.expect(.sequence); // the algorithm of the issuer
    const issuer = try fields.expect(.sequence);
    _ = try fields.expect(.sequence); // the times
    _ = try fields.expect(.sequence); // the subject
    const key = try fields.enter(.sequence);
    _ = try certificate.expect(.sequence); // the algorithm of the signature
    _ = try certificate.expect(.bit_string); // the signature
    if (certificate.rest.len + file.rest.len > 0) return error.InvalidDer;
    return .{ .bytes = bytes, .issuer = issuer.bytes, .serial_number = serial_number.bytes, .modulus = try parse_key(key) };
}

/// Returns the modulus.
fn parse_key(fields: der.Reader) (der.Error || error{UnsupportedKey})![]const u8 {
    var key = fields;
    var algorithm = try key.enter(.sequence);
    if (!std.mem.eql(u8, (try algorithm.expect(.object_identifier)).content, rsa_encryption)) return error.UnsupportedKey;
    // RSA has no parameters, and DER writes that as null.
    if (!std.mem.eql(u8, algorithm.rest, "\x05\x00")) return error.InvalidDer;
    // A bit string starts with the number of bits that its last byte does not use.
    const bits = (try key.expect(.bit_string)).content;
    if (bits.len == 0 or bits[0] != 0) return error.InvalidDer;
    var key_file: der.Reader = .{ .rest = bits[1..] };
    var numbers = try key_file.enter(.sequence);
    const modulus = try numbers.unsigned();
    const public_exponent = try numbers.unsigned();
    if (key.rest.len + key_file.rest.len + numbers.rest.len > 0) return error.InvalidDer;
    if (!has_supported_size(modulus) or !std.mem.eql(u8, public_exponent, &.{ 1, 0, 1 })) return error.UnsupportedKey;
    return modulus;
}

fn has_supported_size(modulus: []const u8) bool {
    return switch (modulus.len * 8) {
        2048, 3072, modulus_bits_max => modulus[0] >= 0x80 and modulus[modulus.len - 1] & 1 == 1,
        else => false,
    };
}

const testing = std.testing;
/// Only for tests, because its private key is public.
pub const test_certificate = @embedFile("test_certificate.pem");

test "a certificate" {
    const text = test_certificate;
    var memory: [text.len]u8 = undefined;
    const certificate = try parse(text, &memory);
    try testing.expectEqual(256, certificate.modulus.len);
    // Each cut of the certificate is an error, and never a read outside the memory.
    for (0..certificate.bytes.len) |length| try testing.expect(std.meta.isError(parse_der(certificate.bytes[0..length])));
    try testing.expectError(error.InvalidCertificate, parse("castor", &memory));

    // Only the fields, without the signature after them.
    var file: der.Reader = .{ .rest = certificate.bytes };
    var parts = try file.enter(.sequence);
    var unsigned_memory: [text.len]u8 = undefined;
    var writer: der.Writer = .init(&unsigned_memory);
    writer.element(.sequence, (try parts.next()).bytes);
    try testing.expectError(error.InvalidDer, parse_der(writer.written()));
    // One more byte after the certificate.
    memory[certificate.bytes.len] = 0;
    try testing.expectError(error.InvalidDer, parse_der(memory[0 .. certificate.bytes.len + 1]));
}
