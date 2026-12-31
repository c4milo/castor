//! Signs an EFI program for Secure Boot. The signature is a PKCS #7 message with the digest of the program, as Microsoft's
//! document "Windows Authenticode Portable Executable Signature Format" describes it. Section 32.2 of the UEFI
//! specification says how a program holds it.
const std = @import("std");
const der = @import("der.zig");
const oci = @import("oci");
const PrivateKey = @import("PrivateKey.zig");
const stdx = @import("stdx");

const Certificate = @import("Certificate.zig");

// Each one is a whole DER value.
const sha256_algorithm = "\x30\x0d\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x01\x05\x00";
const rsa_algorithm = "\x30\x0d\x06\x09" ++ Certificate.rsa_encryption ++ "\x05\x00";
const signed_data = "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x07\x02";
const content_type = "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x09\x03";
const message_digest = "\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x09\x04";
const indirect_data = "\x06\x0a\x2b\x06\x01\x04\x01\x82\x37\x02\x01\x04";
const version_1 = "\x02\x01\x01";
/// `SpcPeImageData`, which says that the digest is that of a program. It names no file.
const program_data = "\x30\x17\x06\x0a\x2b\x06\x01\x04\x01\x82\x37\x02\x01\x0f\x30\x09\x03\x01\x00\xa0\x04\xa2\x02\x80\x00";

/// The bytes of a signature besides the certificate, the name of its issuer and the result of RSA.
const other_bytes_max = 512;

pub const Signer = struct {
    crypto: stdx.crypto.Context,
    key: *const PrivateKey,
    certificate: Certificate,
    /// For one signature, of `memory_bytes`.
    memory: []u8,

    pub fn memory_bytes(certificate: Certificate) usize {
        return 2 * certificate.bytes.len + PrivateKey.signature_bytes_max + other_bytes_max;
    }

    /// The bytes of each signature. They depend only on the certificate.
    pub fn signature_bytes(signer: Signer) usize {
        const zeros: [PrivateKey.signature_bytes_max]u8 = @splat(0);
        return signer.write(&@splat(0), zeros[0..signer.certificate.modulus.len]).len;
    }

    /// Signs the digest of a program. The result is in `memory`.
    pub fn sign(signer: Signer, digest: *const [32]u8) error{SigningFailed}![]const u8 {
        var memory: [other_bytes_max]u8 = undefined;
        var writer: der.Writer = .init(&memory);
        signer.prepend_attributes(&writer, digest);
        // The signature covers the attributes as a set, and the message has them as a field.
        writer.wrap(.set, memory.len);
        var signature: [PrivateKey.signature_bytes_max]u8 = undefined;
        return signer.write(digest, try signer.key.sign(signer.crypto, writer.written(), &signature));
    }

    fn hash(signer: Signer, bytes: []const u8) [32]u8 {
        return oci.Descriptor.of(signer.crypto, bytes).digest.bytes;
    }

    fn write(signer: Signer, digest: *const [32]u8, signature: []const u8) []const u8 {
        const certificate = signer.certificate;
        const all = signer.memory.len;
        var writer: der.Writer = .init(signer.memory);
        writer.element(.octet_string, signature);
        writer.prepend(rsa_algorithm);
        var end = writer.start;
        signer.prepend_attributes(&writer, digest);
        writer.wrap(.field_0, end);
        writer.prepend(sha256_algorithm);
        end = writer.start;
        writer.prepend(certificate.serial_number);
        writer.prepend(certificate.issuer);
        writer.wrap(.sequence, end);
        writer.prepend(version_1);
        writer.wrap(.sequence, all);
        writer.wrap(.set, all); // the signers
        writer.element(.field_0, certificate.bytes);
        end = writer.start;
        prepend_content(&writer, digest);
        writer.wrap(.sequence, end);
        writer.wrap(.field_0, end);
        writer.prepend(indirect_data);
        writer.wrap(.sequence, end);
        writer.element(.set, sha256_algorithm);
        writer.prepend(version_1);
        writer.wrap(.sequence, all);
        writer.wrap(.field_0, all);
        writer.prepend(signed_data);
        writer.wrap(.sequence, all);
        return writer.written();
    }

    /// Writes what the key signs: the type of the content and its digest.
    fn prepend_attributes(signer: Signer, writer: *der.Writer, digest: *const [32]u8) void {
        var memory: [other_bytes_max]u8 = undefined;
        var content: der.Writer = .init(&memory);
        prepend_content(&content, digest);
        var end = writer.start;
        writer.element(.octet_string, &signer.hash(content.written()));
        writer.wrap(.set, end);
        writer.prepend(message_digest);
        writer.wrap(.sequence, end);
        end = writer.start;
        writer.element(.set, indirect_data);
        writer.prepend(content_type);
        writer.wrap(.sequence, end);
    }
};

/// Writes `SpcIndirectDataContent` without its tag and its length, because its digest covers neither.
fn prepend_content(writer: *der.Writer, digest: *const [32]u8) void {
    const end = writer.start;
    writer.element(.octet_string, digest);
    writer.prepend(sha256_algorithm);
    writer.wrap(.sequence, end);
    writer.prepend(program_data);
}
