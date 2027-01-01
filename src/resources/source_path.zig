//! The digest of the path of the file that castor runs. A resource has it in a tag, so that castor can refuse a second file with
//! the same project.
const std = @import("std");
const stdx = @import("stdx");

const sha256_len = stdx.crypto.hash.sha256_len;

pub const SourcePath = struct {
    digest: Digest,

    /// In hexadecimal.
    pub const Digest = [2 * sha256_len]u8;
    /// The value of a tag `castor:source`.
    pub const TagValue = [2 * @typeInfo(Digest).array.len + 1]u8;

    /// The path is from the root folder.
    pub fn init(crypto: stdx.crypto.Context, path: []const u8) SourcePath {
        var digest: [sha256_len]u8 = undefined;
        // A hash fails only for a CPU that chapulin does not know, and stdx detects the CPU.
        crypto.hash.sha256(&digest, path) catch unreachable;
        return .{ .digest = std.fmt.bytesToHex(digest, .lower) };
    }

    /// Whether the value of a tag `castor:source` has this digest. The value is the digest of the path, a slash, and
    /// the digest of the arguments.
    pub fn is_in(source_path: *const SourcePath, value: []const u8) bool {
        const found = std.mem.cutScalar(u8, value, '/') orelse return false;
        return std.mem.eql(u8, found[0], &source_path.digest);
    }

    pub fn tag_value(source_path: *const SourcePath, arguments: Digest) TagValue {
        return source_path.digest ++ "/".* ++ arguments;
    }
};
