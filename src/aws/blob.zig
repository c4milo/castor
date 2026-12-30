/// Bytes that a request carries in base64. The caller gives them as they are: a text in base64 already would be encoded twice.
pub const Blob = struct { bytes: []const u8 };
