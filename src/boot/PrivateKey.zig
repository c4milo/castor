//! The RSA private key that signs the programs of an ISO image. stdx reads the key and signs with it.
const std = @import("std");
const oci = @import("oci");
const stdx = @import("stdx");
const Certificate = @import("Certificate.zig");

const PrivateKey = @This();

rsa: stdx.crypto.tls.RsaKey,

pub const Error = error{
    /// Not a key in PKCS #8 and PEM.
    InvalidKey,
    /// A password protects the key.
    EncryptedKey,
    /// The key is not the one of the certificate.
    OtherKey,
};

/// The bytes of a signature with the largest key.
pub const signature_bytes_max = Certificate.modulus_bits_max / 8;

/// Reads the first private key of a PEM file, which can have other parts, such as the certificate. The caller must clear the
/// text, and the key with `wipe`.
pub fn init(key: *PrivateKey, crypto: stdx.crypto.Context, text: []const u8, certificate: Certificate) Error!void {
    const block = find_block(text) orelse return if (std.mem.find(u8, text, "ENCRYPTED") != null) error.EncryptedKey else error.InvalidKey;
    stdx.crypto.tls.init_from_pem(crypto, &key.rsa, block, certificate.bytes) catch return error.OtherKey;
}

fn find_block(text: []const u8) ?[]const u8 {
    const end = "-----END PRIVATE KEY-----";
    const block = text[std.mem.find(u8, text, "-----BEGIN PRIVATE KEY-----") orelse return null ..];
    return block[0 .. (std.mem.find(u8, block, end) orelse return null) + end.len];
}

pub fn wipe(key: *PrivateKey) void {
    key.rsa.wipe();
}

/// Signs a message with RSASSA-PKCS1-v1_5 and SHA-256, which JSON Web Signatures call RS256. The same message gives the same
/// signature each time. stdx checks the signature before it returns it. The result is in `memory`.
pub fn sign(key: *const PrivateKey, crypto: stdx.crypto.Context, message: []const u8, memory: *[signature_bytes_max]u8) error{SigningFailed}![]const u8 {
    return crypto.jws.sign(memory, .{ .rs256 = key.rsa.c_key() }, message) catch error.SigningFailed;
}

const testing = std.testing;
const test_certificate = Certificate.test_certificate;
/// The key of `Certificate.test_certificate`.
pub const test_key = @embedFile("test_key.pem");

test "a key and the certificates" {
    const crypto = oci.test_crypto();
    var memory: [test_certificate.len]u8 = undefined;
    const certificate: Certificate = try .parse(test_certificate, &memory);
    var key: PrivateKey = undefined;
    try key.init(crypto, test_key, certificate);
    var signatures: [2][signature_bytes_max]u8 = undefined;
    const signature = try key.sign(crypto, "a message", &signatures[0]);
    try testing.expectEqualSlices(u8, signature, try key.sign(crypto, "a message", &signatures[1]));
    for ([_][]const u8{ test_key ++ test_certificate, test_certificate ++ test_key }) |text| try key.init(crypto, text, certificate);
    const public_key = "\x03\x01\x00\x01".* ++ certificate.modulus[0..256].*;
    try crypto.jws.verify(&.{ .algorithm = .rs256, .key = &public_key, .input = "a message", .signature = signature });

    try testing.expectError(error.InvalidKey, key.init(crypto, test_certificate, certificate));
    try testing.expectError(error.InvalidKey, key.init(crypto, "-----BEGIN RSA PRIVATE KEY-----", certificate));
    try testing.expectError(error.EncryptedKey, key.init(crypto, "-----BEGIN ENCRYPTED PRIVATE KEY-----", certificate));
    const modulus_start = std.mem.find(u8, certificate.bytes, certificate.modulus).?;
    memory[modulus_start + 100] ^= 1;
    try testing.expectError(error.OtherKey, key.init(crypto, test_key, certificate));
}
