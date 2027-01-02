//! The limits of the library.
const std = @import("std");
const xml = @import("stdx").encoding.xml;

/// The digits of the longest number in a request, and its sign.
pub const digits_max: usize = std.fmt.count("{d}", .{std.math.minInt(i64)});
/// The bytes of a region's name, such as `us-east-1`.
pub const region_bytes_max: usize = 64;
/// The bytes of a service's name in a host, such as `elasticloadbalancing`.
pub const endpoint_prefix_bytes_max: usize = 32;
/// The bytes of a host's name.
pub const host_bytes_max: usize = endpoint_prefix_bytes_max + ".".len + region_bytes_max + ".amazonaws.com.cn".len;
/// The bytes of a file with credentials. It can have several profiles, and a session token has no fixed length. Read a file into
/// a buffer with one byte more, so that `Credentials.parse` can refuse a longer file.
pub const credentials_file_bytes_max: usize = 16 * 1024;
/// The characters of a token of an identity provider (STS API Reference, "AssumeRoleWithWebIdentity").
pub const web_identity_token_bytes_max: usize = 20_000;
/// The bytes of an authentication token for Amazon RDS. Most of it is the session token.
pub const rds_token_bytes_max: usize = 8 * 1024;
/// The bytes of the path and the query that such a token starts with. Percent-encoding writes each byte of the user's name in
/// up to three, so any name of up to 160 bytes fits.
pub const rds_path_bytes_max: usize = 512;
/// The bytes that AWS KMS takes to encrypt and to decrypt (AWS KMS API Reference, "Encrypt" and "Decrypt").
pub const kms_plaintext_bytes_max: usize = 4096;
pub const kms_ciphertext_bytes_max: usize = 6144;
/// The least bytes of a ciphertext, a bound of this library: AWS does not document one. The ciphertext of one byte is longer,
/// because KMS adds metadata to it.
pub const kms_ciphertext_bytes_min: usize = 64;
/// The bytes of a key's ID, ARN or alias (AWS KMS API Reference, "Decrypt").
pub const kms_key_id_bytes_max: usize = 2048;
/// The bytes of a block of an EBS snapshot (EBS direct APIs Reference, "PutSnapshotBlock").
pub const ebs_block_bytes: usize = 512 * 1024;
/// What a request for a new EBS snapshot can have (EBS direct APIs Reference, "StartSnapshot").
pub const ebs_volume_gib_max: u32 = 65_536;
pub const ebs_description_bytes_max: usize = 255;
pub const ebs_client_token_bytes_max: usize = 255;
pub const ebs_tags_max: usize = 50;
/// The bytes of the ID of a snapshot (EBS direct APIs Reference, "PutSnapshotBlock").
pub const ebs_snapshot_id_bytes_max: usize = 64;
/// The bytes of the path to an element that the program does not know, such as `blockPublicAccessStates.internetGatewayBlockMode`.
pub const unknown_path_bytes_max: usize = 256;
/// The bytes that the search keeps of the value of such an element. A longer value is cut.
pub const unknown_value_bytes_max: usize = 256;
/// What the XML of an answer may have. AWS's own answers use no attribute but `xmlns`, and no document type.
pub const response_xml: xml.Limits = .{
    .token_len = 0,
    .depth = 32,
    .attributes = 8,
    .namespaces = 8,
    .names_len = 1024,
    .decoded_text_len = 1024,
    .declarations = 0,
    .declarations_len = 0,
};
