//! The digest of the arguments of a resource, for the tag `castor:source`. It is the same as long as the files declare the same.
const std = @import("std");
const json_show = @import("json_show.zig");
const ResourceList = @import("resources/resource_list.zig").ResourceList;
const SourcePath = @import("resources/source_path.zig").SourcePath;
const stdx = @import("stdx");

const Sha256 = stdx.crypto.hash.Sha256;

/// `index` is the position of the resource in the `ResourceList`. A masked text has no effect on the digest.
pub fn of(crypto: stdx.crypto.Context, resources: *const ResourceList, index: usize) SourcePath.Digest {
    // A hash fails only for a CPU that chapulin does not know, and stdx detects the CPU.
    var hash: std.Io.Writer.Hashing(Sha256) = .initHasher(Sha256.init(crypto) catch unreachable, &.{});
    // A writer that only hashes cannot fail.
    json_show.write_arguments_alone(&hash.writer, resources, index) catch unreachable;
    var digest: [Sha256.digest_len]u8 = undefined;
    hash.hasher.final(&digest);
    return std.fmt.bytesToHex(digest, .lower);
}
